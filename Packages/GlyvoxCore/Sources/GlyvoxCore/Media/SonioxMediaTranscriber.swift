import Foundation

/// The long-file API keeps remote IDs in the document before proceeding to the next request.
public struct SonioxMediaTranscriber: Sendable {
    let key: String
    let session: URLSession
    let copies: CloudCopies?
    var clock = CloudSpeechClock.live
    private static let base = URL(string: "https://api.soniox.com/v1")!
    public init(key: String, session: URLSession? = nil, copies: CloudCopies? = nil) {
        self.key = key; self.session = session ?? ProviderTransport.shared; self.copies = copies
    }
    private func request(_ path: String, method: String) -> URLRequest {
        var request = URLRequest(url: Self.base.appendingPathComponent(path))
        request.httpMethod = method; request.timeoutInterval = 120
        request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        return request
    }
    static func isRemoteID(_ id: String) -> Bool { UUID(uuidString: id) != nil }
    private func checkedID(_ id: String) throws -> String {
        guard Self.isRemoteID(id) else { throw TranscriberError.invalidResponse }
        return id
    }
    public func transcribe(url: URL, stagingDirectory: URL, document: TranscriptDocument,
                           checkpoint: @escaping @Sendable (String?, String?) async throws -> Void) async throws -> [TranscriptWord] {
        let http = TranscriptionHTTP(session: session)
        var fileID = try document.remoteFileID.map(checkedID)
        if let jobID = try document.remoteJobID.map(checkedID) {
            // Made on an earlier try, and never free again.
            SpeechUploads.current?.order()
            do { return try await words(of: jobID, http) } catch let ended as EndedJob {
                // An earlier try left it, and Soniox would only give the same answer again (AD-412).
                // A try that nobody asked for ends here, and the next one by a person makes another job.
                guard await letGo(of: jobID, file: fileID, ended, checkpoint),
                      SpeechUploads.current?.mayOrderAgain != false else { throw ended.reason }
                if ended.needsNewUpload { fileID = nil }
            }
        }
        var submitted: String?
        if let uploaded = fileID {
            do { submitted = try await submit(document, file: uploaded, http) } catch let error as TranscriberError {
                // No job was made. Without the recording at Soniox it is uploaded again.
                guard case .http(let status, _) = error, status == 400 || status == 404, try await !isStored(uploaded, http) else { throw error }
                fileID = nil
            }
        }
        if fileID == nil {
            try FileManager.default.createDirectory(at: stagingDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let multipart = stagingDirectory.appendingPathComponent(UUID().uuidString + ".upload")
            let boundary = UUID().uuidString
            defer { try? FileManager.default.removeItem(at: multipart) }
            FileManager.default.createFile(atPath: multipart.path, contents: nil, attributes: [.posixPermissions: 0o600])
            let out = try FileHandle(forWritingTo: multipart)
            do {
                try out.write(contentsOf: Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"recording.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
                let input = try FileHandle(forReadingFrom: url)
                defer { try? input.close() }
                while let data = try input.read(upToCount: 1_048_576), !data.isEmpty {
                    try Task.checkCancellation(); try out.write(contentsOf: data)
                }
                try out.write(contentsOf: Data("\r\n--\(boundary)--\r\n".utf8)); try out.close()
            } catch { try? out.close(); throw error }
            var upload = request("files", method: "POST")
            upload.timeoutInterval = 1800
            upload.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            struct File: Decodable { var id: String }
            fileID = try checkedID(await http.store(File.self, upload, file: multipart, storage: .freeOnceAnswered).id)
            try await save(file: fileID, job: nil, checkpoint)
        }
        guard let fileID else { throw TranscriberError.invalidResponse }
        let jobID: String
        if let submitted { jobID = submitted } else { jobID = try await submit(document, file: fileID, http) }
        try await save(file: fileID, job: jobID, checkpoint)
        do { return try await words(of: jobID, http) } catch let ended as EndedJob {
            // Resume then sends the recording again instead of reading this job.
            _ = await letGo(of: jobID, file: fileID, ended, checkpoint)
            throw ended.reason
        }
    }

    private func submit(_ document: TranscriptDocument, file fileID: String, _ http: TranscriptionHTTP) async throws -> String {
        var create = request("transcriptions", method: "POST")
        create.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = ["model": document.configuration.asr.speechModelID, "file_id": fileID,
            "enable_speaker_diarization": document.configuration.identifySpeakers,
            "enable_language_identification": true]
        if let language = try SpeechLanguagePolicy.resolve(document.configuration.asr).language { body["language_hints"] = [language] }
        create.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try checkedID(await http.order(Job.self, create).id)
    }

    private struct Job: Decodable { var id: String; var status: String; var error_type: String?; var error_message: String? }

    /// Soniox said that this job will never give the text. A timeout, a lost connection or a refused
    /// key says nothing about the job, so those keep it for Resume.
    private struct EndedJob: Error {
        let reason: any Error
        /// The uploaded file cannot be read or is gone, so another job on it would fail as well.
        var needsNewUpload = false
    }

    private func words(of jobID: String, _ http: TranscriptionHTTP) async throws -> [TranscriptWord] {
        let reader = CloudSpeechReader(http: http, key: key, deadline: clock.now().addingTimeInterval(2 * 60 * 60),
                                       attemptTimeout: 120, clock: clock)
        let jobURL = Self.base.appendingPathComponent("transcriptions/\(jobID)")
        do {
            _ = try await reader.poll(Job.self, jobURL) { job in
                guard job.id == jobID else { throw TranscriberError.invalidResponse }
                if job.status == "error" {
                    throw EndedJob(reason: TranscriberError.jobFailed("Soniox", job.error_message),
                                   needsNewUpload: ["invalid_audio_file", "file_not_found"].contains(job.error_type))
                }
                guard ["queued", "processing", "completed"].contains(job.status) else { throw TranscriberError.invalidResponse }
                return job.status == "completed"
            }
        } catch let error as TranscriberError {
            // Deleted, or made with the key of another project.
            if case .http(404, _) = error { throw EndedJob(reason: error) }
            throw error
        }
        struct Reply: Decodable {
            struct Token: Decodable { var text: String; var start_ms: Double?; var end_ms: Double?; var speaker: String? }
            var tokens: [Token]
        }
        let reply: Reply
        do { reply = try await reader.decode(Reply.self, jobURL.appendingPathComponent("transcript")) } catch let error as TranscriberError {
            // Soniox removes the text of a completed job after a while, and then answers 409.
            if case .http(let status, _) = error, status == 404 || status == 409 { throw EndedJob(reason: error) }
            throw error
        }
        return reply.tokens.compactMap { token in
            guard let start = token.start_ms, let end = token.end_ms, start.isFinite, end.isFinite,
                  start >= 0, end >= start, !token.text.hasPrefix("<|") else { return nil }
            return TranscriptWord(start: start / 1000, end: end / 1000, text: token.text, speaker: token.speaker)
        }
    }
    private func isStored(_ fileID: String, _ http: TranscriptionHTTP) async throws -> Bool {
        let reader = CloudSpeechReader(http: http, key: key, deadline: clock.now().addingTimeInterval(120), clock: clock)
        do { _ = try await reader.data(Self.base.appendingPathComponent("files/\(fileID)")); return true }
        catch TranscriberError.http(404, _) { return false }
    }

    /// Takes an ended job, and an upload no other job can use, out of the document. Its IDs go only
    /// once the list on disk names them or Soniox deleted the copies. False when the document keeps them:
    /// the next Resume then finds the same ended job and tries this again.
    private func letGo(of jobID: String, file fileID: String?, _ ended: EndedJob,
                       _ checkpoint: @Sendable (String?, String?) async throws -> Void) async -> Bool {
        let droppedFile = ended.needsNewUpload ? fileID : nil
        let list = [CloudCopy(.sonioxJob, jobID)] + [droppedFile.map { CloudCopy(.sonioxFile, $0) }].compactMap(\.self)
        do {
            if await copies?.takeOver(list) != true {
                try await OperationDeadline.run(seconds: 10) { try await cleanup(fileID: droppedFile, jobID: jobID) }
            }
            try await checkpoint(droppedFile == nil ? fileID : nil, nil)
            return true
        } catch { return false }
    }

    /// Deletes what was just created when the document cannot save its ID. `copies` tries again
    /// later: Soniox refuses to delete a job that still runs. A file whose job was not saved is
    /// still named by the document.
    private func save(file: String?, job: String?, _ checkpoint: @Sendable (String?, String?) async throws -> Void) async throws {
        do { try await checkpoint(file, job) } catch {
            if let copy = job.map({ CloudCopy(.sonioxJob, $0) }) ?? file.map({ CloudCopy(.sonioxFile, $0) }) {
                await copies?.add(copy)
                await CloudSpeechResources.delete([copy], key: key, http: TranscriptionHTTP(session: session), copies: copies)
            }
            throw error
        }
    }
    public func cleanup(fileID: String?, jobID: String?) async throws {
        let http = TranscriptionHTTP(session: session)
        var paths: [String] = []
        if let jobID { paths.append("transcriptions/\(try checkedID(jobID))") }
        if let fileID { paths.append("files/\(try checkedID(fileID))") }
        for path in paths {
            do { _ = try await http.send(request(path, method: "DELETE")) }
            catch TranscriberError.http(let status, _) where status == 404 { continue }
        }
    }
}
