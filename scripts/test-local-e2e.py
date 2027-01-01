#!/usr/bin/env python3
"""Run the explicitly credential-free native regression selection.

The allowlist is intentional: running all GlyvoxCoreTests also runs credential
and cloud-provider tests. Every Core test class is named here, either to run or
with the reason it does not; test-release.py fails for one that is not (AD-333).
GlyvoxControlTests (the command line's protocol, parser
and installers) and GlyvoxAppTests run whole: its logic tests use
injected boundaries and disposable data, never credentials, the microphone or
the user's preferences. Live app actions are documented in docs/local-e2e.md.

--provider-keys runs the provider tests instead, from the products this script or
CI already built. Their keys are made up and their transport answers in process, so
they need no Keychain, account or network.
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
TestModelFolderTests AudioRecorderTests AudioChunkerTests MicrophoneTests SpeechPreviewTests ModelSpeechPreviewTests LiveSegmentsTests ModelPreviewLeaseTests
AppleSpeechTranscriberTests
SpeechLanguagePolicyTests SpeechAdapterLanguageTests SherpaLanguageTests PipelineLanguageTests LocalASROutputGuardTests LocalASRRecoveryTests SpokenTextNormalizerTests
PipelinePreviewTests PipelineModelPreviewTests PipelineAutomationTests PipelinePreparationTests PipelineSequenceTests HistoryRetranscriptionTests
PipelineConfigurationTests ProviderTransportTests RefinerCompatibilityTests BrowserContextURLTests ModelArchiveIntegrityTests
AudioHistoryTests HistoryMaintenanceBenchmarkTests RecordingPlaybackTests DataCleanupTests PreferenceResetTests MeetingCaptureTests MeetingWorkflowTests MediaDocumentTests RecordingTitleTests FinishedTranscriptTests MediaAudioDecoderThreadTests StatedLengthTests TranscriptGapTests TranscriptNoticeTests TranscriptionProgressTests MeetingSpeakerSummaryTests ScriptDeliveryTests HistoryStoreTests ProfileStoreTests
DictionaryPostProcessorTests ChineseTextOutputTests MisheardFormsTests AppProfileRuleTests LocalModelShortlistTests SpeechVocabularyTests SpeechVocabularyPipelineTests CLIProcessTests CLIModelCatalogTests
CLIEffortAndIsolationTests ModelOwnershipTests AppleIntelligenceTests VocabularyImportTests
HotkeyPressStateTests HotkeyRehearsalTests HotkeyBehaviorTests ControlOptionHotkeyTests HotkeyTriggerStateTests SettingsSearchIndexTests
SystemPermissionsTests MicrophonePermissionTests PipelineSafetyTests
LocalRecordingPrerequisitesTests SpeechModelRetirementTests RefinementModelRetirementTests OpenRouterDatesTests CLIWarmPoolTests LMStudioControlTests
GGUFModelTests CoreMLSpeechModelTests ModelDisplayNameTests LocalModelCompletenessTests ModelDownloadProgressTests ModelFileUpdateTests ParakeetTests AppSettingsTests LocalPersistenceTests
PinnedHubModelTests LocalSpeechRecommendationTests SenseVoiceArtifactTests SenseVoicePreparationTests SherpaPrewarmAndHotwordFallbackTests
TextInsertionTests TextDeliveryRegressionTests ClipboardReaderTests AppContextTests PromptBuilderTests PromptVocabularyTests
HighRiskFlagsTests SendDecisionTests SpeedPipelineTests
SilentRecordingTests PressToCaptureTests RefinementFidelityTests RefinementPaceTests LocalizationCatalogTests
EngineFactoryLeaseTests MemoryPressureTests OnboardingProgressTests
RefinementModelChoiceTests CLIDefaultModelTests SpeechModelChoiceTests OwnServerKeyTests EngineFactoryTests EngineSetupTests LocalModelStateTests AppRuleReadinessTests BundledModelCatalogTests
UpgradePathTests PersistenceRecoveryTests HardeningTests TestScratchTests InternationalDefaultsTests InterfaceLanguageTests
TranscriptionQueueTests TranscriptRecordingsTests MediaDictationTests MicrophoneRecordingTests SubtitleCueTests TranscriptJoinTests
CaptureStallTests OutputMutingTests MicrophoneSequenceTests MeetingMicrophoneSequenceTests RecordingLimitStopTests MobileDictationTests MobileDictationFailureTests OwnServerConnectionTests OnlineServiceTests InternationalPipelineTextTests
CLIRefinerIsolationTests CLIRefinerOutputTests RefinementReasoningTests RefinementTrialTests PromptLanguageNotesTests ReviewMarksTests SpokenNumbersTests SpokenCorrectionsTests SpokenDaysTests RefinementNumbersTests NumberNamesTests
HistoryAppTests HistoryFilterTests TextSearchTests ProfileOutputTests FileAppendDeliveryTests SpeedMetricsStoreTests
FailureTextTests LogTextTests NumberTextTests LiveTextOptionsTests LiveTextRevealTimelineTests
""".split()
# Single tests of a class that also holds excluded ones.
CASES = """
AppIdentityTests/testDefaultsMigrationPreservesNewValuesAndRunsOnlyOnce
CLIRefinerTests/testClaudeCodeAndCodexArgumentsKeepCallsCheapAndSideEffectFree
WordConfidenceTests/testQwenScoresOnlyMeasuredModelsWhenAsked
WordConfidenceTests/testQwenTranscriptSplitsLikeQwenAndJoinsByteTokens
WordConfidenceTests/testTokensGroupIntoWordsAtTheirLowestProbability
WordConfidenceTests/testWhisperKitKeepsAKnownSubtitlePhraseWhole
WordConfidenceTests/testOnlyAMeasuredThresholdMarksWords
WordConfidenceTests/testThresholdsMatchTheMeasurement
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
# Releases with the full test scope run all of them.
# --provider-keys runs those with the first reason, and nothing else here.
PROVIDER_KEYS = "Sends a provider's API key, with a stand-in key and transport"
SAVED_KEYS = "Saves, reads or removes keys"
EXCLUDED_SUITES = {name: reason for reason, names in {
    PROVIDER_KEYS: """
        AdditionalCloudSpeechTests CloudPollingTests SonioxMediaTests RefinerWireTests TranscriberWireTests
        SpeechCloudLanguageTests CloudOutputCapTests RefinementProviderTests CompletionResponseTests OpenRouterTests
        NewCloudSpeechModelTests SpeechPresetTests FastModeTests ReasoningSupportTests CloudCopiesTests CloudLiveTranscriptTests
        StreamingAdaptersAssemblySpeechmaticsElevenLabsTests StreamingAdaptersDeepgramXAICartesiaTests
        StreamingAdaptersOpenAIMistralGeminiTests""",
    SAVED_KEYS: """
        CredentialRemovalTests KeychainAccessTests CredentialEditorTests RecordingPrerequisitesTests""",
    "Runs the person's own Claude Code and Codex, on their plan": "CLIRefinerLiveLeakTests",
    "Measures an installed speech model with a recording": "QueueYieldLatencyTests",
}.items() for name in names.split()}
EXCLUDED_CASES = {
    "AppIdentityTests/testLegacyCredentialImportsOnlyAfterApprovalAndDeletionDoesNotResurrectIt": SAVED_KEYS,
    "CLIRefinerTests/testEffortReachesEachProviderAndCLIsReceiveOnlyTheTranscript": PROVIDER_KEYS,
    "WordConfidenceTests/testCloudRepliesReportWordConfidence": PROVIDER_KEYS,
    "WordConfidenceTests/testDumpCuesForEvaluation": "Measures installed speech models with recordings",
}
CORE_TESTS = Path("Packages/GlyvoxCore/Tests/GlyvoxCoreTests")
CONTROL_TESTS = Path("Packages/GlyvoxControl/Tests/GlyvoxControlTests")
APP_TESTS = Path("Tests/GlyvoxAppTests")


def mac_lines(text):
    """The lines a Mac build compiles: without those only for iOS."""
    blocks = []  # For each open #if: its condition, and whether this part of it is only for iOS.
    for line in text.splitlines():
        code = line.strip()
        if code.startswith("#if "):
            blocks.append((code[4:], code[4:] in ("os(iOS)", "!os(macOS)")))
        elif code == "#else":
            blocks[-1] = (blocks[-1][0], blocks[-1][0] == "os(macOS)")
        elif code == "#endif":
            blocks.pop()
        elif not any(only_ios for _, only_ios in blocks):
            yield line


def core_tests(root):
    """Every test in the Core test sources, as {class: {test, ...}}."""
    return declared_tests(root / CORE_TESTS)


def declared_tests(folder):
    """Every test the sources in `folder` declare, as {class: {test, ...}}. One written inside another
    function by mistake counts too: XCTest never finds it, so it has to be missed here."""
    classes, extended = {}, []
    for path in sorted(folder.rglob("*.swift")):
        current = None
        for line in mac_lines(path.read_text()):
            if match := re.match(r"(?:@\w+ )*(?:(?:public|final|open) )*class (\w+): (?:XC|\w+)TestCase\b", line):
                current = classes.setdefault(match[1], set())
            elif match := re.match(r"(?:@\w+ )*extension (\w+)", line):
                current = set()
                extended.append((match[1], current))
            elif re.match(r"[A-Za-z]", line):
                current = None
            elif current is not None and (match := re.match(r"\s+(?:@\w+ )*func (test\w*)\(\)", line)):
                current.add(match[1])
    for name, tests in extended:
        if name in classes:
            classes[name] |= tests
    return classes


def coverage_problems(tests, suites=None, cases=None, excluded_suites=None, excluded_cases=None):
    """What the lists above leave unsaid about `tests`, and what they name that no longer exists."""
    suites = SUITES if suites is None else suites
    cases = CASES if cases is None else cases
    excluded_suites = EXCLUDED_SUITES if excluded_suites is None else excluded_suites
    excluded_cases = EXCLUDED_CASES if excluded_cases is None else excluded_cases
    whole, single = {*suites, *excluded_suites}, {*cases, *excluded_cases}
    problems = []
    for name, names in sorted(tests.items()):
        if name in whole:
            continue
        listed = {test for test in names if f"{name}/{test}" in single}
        if not listed:
            problems.append(f"{name} neither runs nor is excluded with a reason")
        else:
            problems += [f"{name}/{test} neither runs nor is excluded with a reason" for test in sorted(names - listed)]
    problems += [f"{name} is listed but no longer exists" for name in sorted(whole - set(tests))]
    problems += [f"{name} is listed but no longer exists" for name in sorted(single)
                 if name.split("/")[1] not in tests.get(name.split("/")[0], ())]
    return problems


def credential_free_selection(suites=None, cases=None):
    suites = SUITES if suites is None else suites
    cases = CASES if cases is None else cases
    names = list(suites) + list(cases)
    if not names or len(set(names)) != len(names):
        raise RuntimeError("Credential-free selection must be nonempty and unique")
    for name in names:
        if not re.fullmatch(r"[A-Za-z0-9_]+(?:/[A-Za-z0-9_]+)?", name):
            raise RuntimeError(f"Invalid credential-free test selector: {name}")
        if (name.split("/")[0] in EXCLUDED_SUITES or name in EXCLUDED_CASES
                or any(case.startswith(name + "/") for case in EXCLUDED_CASES)):
            raise RuntimeError(f"Credential test is outside the selected scope: {name}")
    return [f"-only-testing:GlyvoxCoreTests/{name}" for name in names] + [
        f"-only-testing:{CONTROL_TEST_TARGET}", f"-only-testing:{APP_TEST_TARGET}"]


def provider_key_names():
    """The suites and single tests whose keys and transport are both stand-ins."""
    return [name for name, reason in {**EXCLUDED_SUITES, **EXCLUDED_CASES}.items() if reason == PROVIDER_KEYS]


def length_dependent_suites(root):
    """Test classes that do more with GLYVOX_LONG_TESTS=1, as target/class. Every day and on GitHub they run short."""
    found = set()
    for path in sorted([*root.glob("Packages/*/Tests/**/*.swift"), *root.glob("Tests/**/*.swift")]):
        if path.name == "LongTests.swift":  # Only names the switch.
            continue
        parts = path.relative_to(root).parts
        target, current = parts[parts.index("Tests") + 1], None
        for number, line in enumerate(path.read_text().splitlines(), 1):
            if match := re.match(r"(?:@\w+ )*(?:(?:public|final|open) )*class (\w+): XCTestCase\b", line):
                current = match[1]
            elif re.match(r"[A-Za-z@]", line):
                current = None
            code = line.split("//")[0]
            if "LongTests.enabled" in code or "GLYVOX_LONG_TESTS" in code:
                if current is None:
                    raise RuntimeError(f"{path.relative_to(root)}:{number} reads the long-test switch outside a test class")
                found.add(f"{target}/{current}")
    if not found:
        raise RuntimeError("Found no test class that runs longer with GLYVOX_LONG_TESTS")
    return sorted(found)


def short_test_selection(root, credential_free):
    """Xcode's selection of those classes. The credential-free scope never gets more than its own list allows."""
    names = length_dependent_suites(root)
    if credential_free:
        allowed = credential_free_selection()
        names = [test for name in names for test in
                 ([name] if {f"-only-testing:{name}", f"-only-testing:{name.split('/')[0]}"} & set(allowed) else
                  [entry.removeprefix("-only-testing:") for entry in allowed if entry.startswith(f"-only-testing:{name}/")])]
        if not names:
            raise RuntimeError("The credential-free scope allows none of the short tests")
    return [f"-only-testing:{name}" for name in names]


def verify_short_tests(short, long, selection):
    """Every selected test that passed in the long run also passed in the short one."""
    names = [entry.removeprefix("-only-testing:").split("/", 1)[1] for entry in selection]
    results, before = test_results(short), test_results(long)
    chosen = {test for test in {*results, *before} if any(test == name or test.startswith(name + "/") for name in names)}
    unrun = [name for name in names if not any(
        results.get(test) == "Passed" for test in chosen if test == name or test.startswith(name + "/"))]
    if unrun:
        raise RuntimeError(f"Short tests did not run: {', '.join(unrun)}")
    unsuccessful = sorted(f"{test} ({results.get(test, 'not run')})" for test in chosen if results.get(test) != "Passed"
                          and not (results.get(test) == "Skipped" and before.get(test) == "Skipped"))
    if unsuccessful:
        raise RuntimeError(f"Short tests did not pass: {', '.join(unsuccessful)}")
    counts = [results[test] for test in chosen]
    return {"suites": sorted({name.split("/")[0] for name in names}),
            "passed": counts.count("Passed"), "skipped": counts.count("Skipped")}


def test_results(tree):
    """Each executed test, as {class/test: result}."""
    results = {}

    def walk(node):
        if node.get('nodeType') == 'Test Case':
            results[(node.get('nodeIdentifier') or node.get('name')).removesuffix('()')] = node.get('result')
        for child in node.get('children', []):
            walk(child)

    for node in tree.get('testNodes', []):
        walk(node)
    return results


def executed_tests(tree, target):
    """The tests of `target` that ran, as {class/test}, whatever their result."""
    found = set()

    def walk(node):
        if node.get('nodeType') == 'Test Case' and f"/{target}/" in node.get('nodeIdentifierURL', ''):
            found.add(node['nodeIdentifier'].removesuffix('()'))
        for child in node.get('children', []):
            walk(child)

    for node in tree.get('testNodes', []):
        walk(node)
    return found


def unrun_tests(tree, root, provider_keys=False):
    """Declared tests that did not run and are not excluded, as target/class/test. A missing brace can put
    one inside the test before it, where it compiles and never runs."""
    missing = []
    for target, folder in (("GlyvoxCoreTests", CORE_TESTS), (CONTROL_TEST_TARGET, CONTROL_TESTS), (APP_TEST_TARGET, APP_TESTS)):
        core = target == "GlyvoxCoreTests"
        if provider_keys and not core:
            continue
        executed = executed_tests(tree, target)
        ran = {name.split("/")[0] for name in executed}
        for suite, tests in declared_tests(root / folder).items():
            for name in (f"{suite}/{test}" for test in tests):
                if provider_keys:
                    expected = {suite, name} & set(provider_key_names())
                else:
                    # A full run also runs the excluded classes; then all of such a class counts.
                    expected = not core or name not in EXCLUDED_CASES and (suite not in EXCLUDED_SUITES or suite in ran)
                if expected and name not in executed:
                    missing.append(f"{target}/{name}")
    return sorted(missing)


def verify_all_ran(tree, root, provider_keys=False):
    if missing := unrun_tests(tree, root, provider_keys):
        raise RuntimeError(f"Declared but never ran, perhaps inside another test: {', '.join(missing)}")


def verify_provider_tests(tree, names=None):
    """Require that every selected provider test ran and passed: a selector that matches nothing is no failure to Xcode."""
    names = provider_key_names() if names is None else names
    results = test_results(tree)
    missing = [name for name in names if not any(test == name or test.startswith(name + '/') for test in results)]
    if missing:
        raise RuntimeError(f"Provider tests did not run: {', '.join(missing)}")
    unsuccessful = sorted(name for name, result in results.items() if result != 'Passed')
    if unsuccessful:
        raise RuntimeError(f"Provider tests did not pass: {', '.join(unsuccessful)}")
    return len(results)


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


def report_built_tests(log, output=None):
    """Tell GitHub whether the tests compiled: Xcode exits with 65 for a failed build and a failed test alike.
    Only a run whose build succeeded says that testing started."""
    built = re.search(r"^Testing started", Path(log).read_text(errors="replace"), re.MULTILINE) is not None
    if output := output or os.environ.get("GITHUB_OUTPUT"):
        with open(output, "a") as file:
            file.write(f"tests-built={str(built).lower()}\n")
    return built


def test_tree(result):
    return json.loads(subprocess.run(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(result)],
                                     check=True, text=True, capture_output=True).stdout)


def verify_app_result(result, output):
    tree = test_tree(result)
    verify_all_ran(tree, Path(__file__).resolve().parents[1])
    report = verify_app_tests(tree)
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
    parser.add_argument("--provider-keys", action="store_true",
                        help="Run only the provider tests with stand-in keys, without building")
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
               "test-without-building" if args.provider_keys else "test", "-parallel-testing-enabled", "YES", "-resultBundlePath", str(result)]
    if args.unsigned:
        command += UNSIGNED_SETTINGS
    else:
        # A failing run otherwise archives the whole system log, about 0.6 GB.
        command += ["-collect-test-diagnostics", "never"]
    command += ([f"-only-testing:GlyvoxCoreTests/{name}" for name in provider_key_names()] if args.provider_keys
                else credential_free_selection())
    (output / "command.json").write_text(json.dumps(command, indent=2) + "\n")
    print(f"{'Provider' if args.provider_keys else 'Credential-free regression'} results: {output}", flush=True)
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
    report_built_tests(output / "tests.log")
    if args.provider_keys:
        if code == 0:
            try:
                tree = test_tree(result)
                verify_all_ran(tree, root, provider_keys=True)
                print(f"PASS: {verify_provider_tests(tree)} provider cases with stand-in keys", flush=True)
            except RuntimeError as error:
                print(f"Provider test gate failed: {error}", file=sys.stderr)
                return 1
        return code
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
