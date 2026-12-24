#!/usr/bin/env python3
"""Run the explicitly credential-free native regression selection.

The allowlist is intentional: running all GlyvoxCoreTests also runs credential
and cloud-provider tests. GlyvoxControlTests (the command line's protocol, parser
and installers) and GlyvoxAppTests run whole: its logic tests use
injected boundaries and disposable data, never credentials, the microphone or
the user's preferences. Live app actions are documented in docs/local-e2e.md.
"""
import argparse
import json
import os
import re
import signal
from pathlib import Path
import subprocess
import sys
import tempfile

from swiftpm_lock import verify

SUITES = """
AudioRecorderTests AudioChunkerTests MicrophoneTests SpeechPreviewTests ModelSpeechPreviewTests ModelPreviewLeaseTests
AppleSpeechTranscriberTests
SpeechLanguagePolicyTests SpeechAdapterLanguageTests SherpaLanguageTests PipelineLanguageTests LocalASROutputGuardTests LocalASRRecoveryTests SpokenTextNormalizerTests
PipelinePreviewTests PipelineModelPreviewTests PipelineAutomationTests PipelinePreparationTests PipelineSequenceTests HistoryRetranscriptionTests
PipelineConfigurationTests ProviderTransportTests RefinerCompatibilityTests BrowserContextURLTests ModelArchiveIntegrityTests
AudioHistoryTests HistoryMaintenanceBenchmarkTests RecordingPlaybackTests DataCleanupTests MeetingCaptureTests MeetingWorkflowTests MediaDocumentTests MediaAudioDecoderThreadTests TranscriptGapTests TranscriptionProgressTests MeetingSpeakerSummaryTests ScriptDeliveryTests HistoryStoreTests ProfileStoreTests
DictionaryPostProcessorTests AppProfileRuleTests LocalModelShortlistTests SpeechVocabularyTests SpeechVocabularyPipelineTests CLIProcessTests CLIModelCatalogTests
CLIEffortAndIsolationTests ModelOwnershipTests AppleIntelligenceTests
HotkeyPressStateTests HotkeyRehearsalTests HotkeyBehaviorTests ControlOptionHotkeyTests HotkeyTriggerStateTests SettingsSearchIndexTests
SystemPermissionsTests MicrophonePermissionTests PipelineSafetyTests
LocalRecordingPrerequisitesTests SpeechModelRetirementTests CLIWarmPoolTests LMStudioControlTests
GGUFModelTests CoreMLSpeechModelTests ModelDisplayNameTests LocalModelCompletenessTests ModelDownloadProgressTests ParakeetTests AppSettingsTests LocalPersistenceTests
PinnedHubModelTests LocalSpeechRecommendationTests SenseVoiceArtifactTests SenseVoicePreparationTests SherpaPrewarmAndHotwordFallbackTests
TextInsertionTests TextDeliveryRegressionTests AppContextTests PromptBuilderTests
HighRiskFlagsTests SendDecisionTests SpeedPipelineTests
SilentRecordingTests PressToCaptureTests RefinementFidelityTests LocalizationCatalogTests
EngineFactoryLeaseTests MemoryPressureTests OnboardingProgressTests
RefinementModelChoiceTests CLIDefaultModelTests
""".split()
CASES = """
AppIdentityTests/testDefaultsMigrationPreservesNewValuesAndRunsOnlyOnce
PersistenceRecoveryTests/testUnsavedDictionaryDraftCanBeRetriedAfterStorageRecovery
PersistenceRecoveryTests/testUnsavedProfileDraftSurvivesAndRetries
PersistenceRecoveryTests/testAliasRemovalPreservesSiblingsAndCanBeUndone
PersistenceRecoveryTests/testHistoryPaginationHasNoGapsWithEqualTimestamps
PersistenceRecoveryTests/testCalendarTodayExcludesYesterdayAcrossDST
PersistenceRecoveryTests/testRecordingCeilingAppliesToEveryProviderWithoutLimitingImportedAudio
HardeningTests/testUnreadableDictionaryIsSetAsideNotOverwritten
HardeningTests/testModelRemovalStaysInsideModelsFolder
HardeningTests/testCLIProcessTimesOutAndStops
HardeningTests/testCLIProcessDrainsLargeOutput
EngineFactoryTests/testLocalEnginesAreCachedPerModel
MediaDictationTests/testFileAndRecordingShareDictationWithoutDeliveryOrSpeakerWork
MediaDictationTests/testCancelImportBeforeDocumentCreationDoesNotAdvertiseResume
MediaDictationTests/testMissingAudioLeavesCheckpointIntactAndRestoredFileResumesAtSavedOffset
MediaDictationTests/testResumeCannotSilentlyChangeModelOrUseTimedPath
MediaDictationTests/testPauseDuringSecondDictationResumesOnlyUnfinishedSamples
MediaDictationTests/testQuietTextOnlyImportRetainsRecordingForTimedRetry
""".split()

# App-only logic tests. The bundle compiles the App sources itself, so no test
# launches Glyvox as a host; the whole target is credential-free.
APP_TEST_TARGET = "GlyvoxAppTests"
CONTROL_TEST_TARGET = "GlyvoxControlTests"

# CI runners have no Apple Development identity. Unsigned builds are a CI-only
# test route; release builds keep the pinned identity and Hardened Runtime.
UNSIGNED_SETTINGS = ("CODE_SIGNING_ALLOWED=NO", "CODE_SIGNING_REQUIRED=NO")

# These suites exercise credentials or provider API-key contracts, even when
# their transport is mocked. Keep the same boundary in local and release runs.
EXCLUDED_SUITES = frozenset("""
AdditionalCloudSpeechTests CloudPollingTests SonioxMediaTests CredentialRemovalTests KeychainAccessTests CredentialEditorTests
RefinerWireTests TranscriberWireTests SpeechCloudLanguageTests CloudOutputCapTests
RecordingPrerequisitesTests RefinementProviderTests CompletionResponseTests
OpenRouterTests SpeechPresetTests
""".split())


def credential_free_selection(suites=None, cases=None):
    suites = SUITES if suites is None else suites
    cases = CASES if cases is None else cases
    names = list(suites) + list(cases)
    if not names or len(set(names)) != len(names):
        raise RuntimeError("Credential-free selection must be nonempty and unique")
    for name in names:
        if not re.fullmatch(r"[A-Za-z0-9_]+(?:/[A-Za-z0-9_]+)?", name):
            raise RuntimeError(f"Invalid credential-free test selector: {name}")
        if name.split("/")[0] in EXCLUDED_SUITES or name == "AppIdentityTests":
            raise RuntimeError(f"Credential test is outside the selected scope: {name}")
    return [f"-only-testing:GlyvoxCoreTests/{name}" for name in names] + [
        f"-only-testing:{CONTROL_TEST_TARGET}", f"-only-testing:{APP_TEST_TARGET}"]


# Match the executed XCTest identifiers, not source files or build success.
EXPERIMENT_TESTS = ("testLocalOptIn", "testSpeakerImport", "testSpeakerResume")


def verify_app_tests(tree):
    """Require that App and control tests ran and passed, so a scheme or selector change cannot drop them silently."""
    results, control = [], []

    def walk(node):
        if isinstance(node, list):
            for child in node:
                walk(child)
        elif isinstance(node, dict):
            if (node.get('nodeType') == 'Test Case'
                    and f"/{APP_TEST_TARGET}/" in node.get('nodeIdentifierURL', '')):
                results.append((node.get('nodeIdentifier') or node.get('name'), node.get('result')))
            if (node.get('nodeType') == 'Test Case'
                    and f"/{CONTROL_TEST_TARGET}/" in node.get('nodeIdentifierURL', '')):
                control.append((node.get('nodeIdentifier') or node.get('name'), node.get('result')))
            for child in node.get('children', []):
                walk(child)

    walk(tree.get('testNodes', []))
    if not results:
        raise RuntimeError(f"No {APP_TEST_TARGET} test cases ran")
    if not control:
        raise RuntimeError(f"No {CONTROL_TEST_TARGET} test cases ran")
    unsuccessful = sorted(name for name, result in results + control if result != 'Passed')
    if unsuccessful:
        raise RuntimeError(f"{APP_TEST_TARGET} or {CONTROL_TEST_TARGET} cases did not pass: {', '.join(unsuccessful)}")
    required = {f"ExperimentalFeatureTests/{name}" for name in EXPERIMENT_TESTS}
    executed = {name.removesuffix("()") for name, _ in results}
    missing = sorted(required - executed)
    if missing:
        raise RuntimeError(f"Missing experimental feature coverage: {', '.join(missing)}")
    return {'target': APP_TEST_TARGET, 'passed': len(results), 'controlPassed': len(control), 'experiments': sorted(required)}


def verify_app_result(result, output):
    tree = subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(result)],
                          check=True, text=True, capture_output=True).stdout
    report = verify_app_tests(json.loads(tree))
    (output / 'app-tests.json').write_text(json.dumps(report, indent=2) + "\n")
    print(f"PASS: {report['passed']} {APP_TEST_TARGET} and {report['controlPassed']} {CONTROL_TEST_TARGET} "
          "cases executed and passed", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--timeout", type=int, default=1800,
                        help="Overall Xcode deadline in seconds (default: 1800)")
    parser.add_argument("--unsigned", action="store_true",
                        help="CI only: build test products without code signing (never for releases)")
    parser.add_argument("--parakeet-model", type=Path,
                        help="Existing downloaded INT8 folder; enables native reload/long-audio test")
    args = parser.parse_args()
    if args.timeout <= 0:
        parser.error("--timeout must be positive")
    root = Path(__file__).resolve().parents[1]
    output = (args.output or Path(tempfile.mkdtemp(prefix="glyvox-local-e2e-"))).resolve()
    output.mkdir(parents=True, exist_ok=True)
    result = output / "tests.xcresult"
    if result.exists():
        parser.error(f"Refusing to overwrite {result}; choose a fresh output directory")
    env = {key: os.environ[key] for key in
           ("HOME", "PATH", "TMPDIR", "USER", "LOGNAME", "LANG", "DEVELOPER_DIR")
           if key in os.environ}
    if args.parakeet_model:
        path = args.parakeet_model.resolve(strict=True)
        env["GLYVOX_PARAKEET_TEST_MODEL_DIR"] = str(path)
        env["TEST_RUNNER_GLYVOX_PARAKEET_TEST_MODEL_DIR"] = str(path)
    command = ["xcodebuild", "-project", "glyvox.xcodeproj", "-scheme", "glyvox",
               "-configuration", "Debug", "-skipPackagePluginValidation", "-skipMacroValidation",
               "-packageAuthorizationProvider", "netrc", "-onlyUsePackageVersionsFromResolvedFile",
               "test", "-parallel-testing-enabled", "YES", "-resultBundlePath", str(result)]
    if args.unsigned:
        command += UNSIGNED_SETTINGS
    else:
        # A failing run otherwise archives the whole system log, about 0.6 GB.
        command += ["-collect-test-diagnostics", "never"]
    command += credential_free_selection()
    (output / "command.json").write_text(json.dumps(command, indent=2) + "\n")
    print(f"Credential-free regression results: {output}", flush=True)
    with (output / "tests.log").open("w") as log:
        process = subprocess.Popen(command, cwd=root, env=env, stdout=log,
                                   stderr=subprocess.STDOUT, start_new_session=True)
        try:
            code = process.wait(timeout=args.timeout)
        except subprocess.TimeoutExpired:
            print(f"Xcode exceeded {args.timeout} seconds; stopping this test process group", flush=True)
            os.killpg(process.pid, signal.SIGTERM)
            try:
                process.wait(timeout=5)
            except subprocess.TimeoutExpired:
                os.killpg(process.pid, signal.SIGKILL)
                process.wait(timeout=5)
            code = 124
    print(f"xcodebuild exit: {code}; see {output / 'tests.log'}", flush=True)
    if code == 0:
        verify(root)
        code = subprocess.run([sys.executable, str(root / 'scripts/verify-insertion-regressions.py'),
                               str(result), '--report', str(output / 'insertion-regressions.json')],
                              cwd=root, env=env).returncode
    if code == 0:
        try:
            verify_app_result(result, output)
        except RuntimeError as error:
            print(f"App test gate failed: {error}", file=sys.stderr)
            return 1
    return code


if __name__ == "__main__":
    raise SystemExit(main())
