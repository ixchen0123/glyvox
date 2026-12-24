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
        var fileID = document.remoteFileID
        var jobID = document.remoteJobID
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
            let (data, response) = try await session.upload(for: upload, fromFile: multipart)
            guard let response = response as? HTTPURLResponse, (200..<300).contains(response.statusCode) else { throw TranscriberError.invalidResponse }
            struct File: Decodable { var id: String }
            fileID = try checkedID(JSONDecoder().decode(File.self, from: data).id)
            try await save(file: fileID, job: nil, checkpoint)
        }
        guard let fileID else { throw TranscriberError.invalidResponse }
        _ = try checkedID(fileID)
        struct Job: Decodable { var id: String; var status: String; var error_message: String? }
        if jobID == nil {
            var create = request("transcriptions", method: "POST")
            create.setValue("application/json", forHTTPHeaderField: "Content-Type")
            var body: [String: Any] = ["model": document.configuration.asr.speechModelID, "file_id": fileID,
                "enable_speaker_diarization": document.configuration.identifySpeakers,
                "enable_language_identification": true]
            if let language = try SpeechLanguagePolicy.resolve(document.configuration.asr).language { body["language_hints"] = [language] }
            create.httpBody = try JSONSerialization.data(withJSONObject: body)
            jobID = try checkedID(await http.decode(Job.self, from: create).id)
            try await save(file: fileID, job: jobID, checkpoint)
        }
        guard let jobID else { throw TranscriberError.invalidResponse }
        _ = try checkedID(jobID)
        let reader = CloudSpeechReader(http: http, key: key, deadline: clock.now().addingTimeInterval(2 * 60 * 60),
                                       attemptTimeout: 120, clock: clock)
        let jobURL = Self.base.appendingPathComponent("transcriptions/\(jobID)")
        _ = try await reader.poll(Job.self, jobURL) { job in
            guard job.id == jobID else { throw TranscriberError.invalidResponse }
            if job.status == "error" { throw TranscriberError.jobFailed("Soniox", job.error_message) }
            guard ["queued", "processing", "completed"].contains(job.status) else { throw TranscriberError.invalidResponse }
            return job.status == "completed"
        }
        struct Reply: Decodable {
            struct Token: Decodable { var text: String; var start_ms: Double?; var end_ms: Double?; var speaker: String? }
            var tokens: [Token]
        }
        let reply = try await reader.decode(Reply.self, jobURL.appendingPathComponent("transcript"))
        return reply.tokens.compactMap { token in
            guard let start = token.start_ms, let end = token.end_ms, start.isFinite, end.isFinite,
                  start >= 0, end >= start, !token.text.hasPrefix("<|") else { return nil }
            return TranscriptWord(start: start / 1000, end: end / 1000, text: token.text, speaker: token.speaker)
        }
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
