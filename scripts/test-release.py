#!/usr/bin/env python3
"""Release gates: push scope, source identity, and hostile/mismatched manifests."""
import contextlib
import importlib.util
import inspect
import io
import json
import os
import plistlib
import re
import runpy
import shutil
import struct
import subprocess
import sys
import tarfile
from pathlib import Path
import tempfile
import time
import unittest
import zlib
from unittest.mock import patch

import acknowledgements
import appcast_cache
import local_signing
import notarization
import release_signing
import reproducible

spec = importlib.util.spec_from_file_location('release', Path(__file__).with_name('release.py'))
release = importlib.util.module_from_spec(spec)
spec.loader.exec_module(release)
adhoc_spec = importlib.util.spec_from_file_location('adhoc', Path(__file__).with_name('verify-adhoc-launch.py'))
adhoc = importlib.util.module_from_spec(adhoc_spec)
adhoc_spec.loader.exec_module(adhoc)

# GitHub publishes on Linux and runs these tests there first. A test that starts a program Linux may lack, or
# whose options differ there, is marked `mac_only`; every other one may start only these.
PORTABLE_PROGRAMS = {'git', 'sh', 'ps', 'python3', Path(sys.executable).name}
started = []


def note_start(event, args):
    if event == 'subprocess.Popen':
        started.append(os.fsdecode(args[0] or args[1][0]))


sys.addaudithook(note_start)  # Sees what really starts, never a command that a test replaced.


def mac_only(test):
    test.is_mac_only = True
    return unittest.skipUnless(sys.platform == 'darwin', 'starts programs of macOS')(test)


def programs_only_a_mac_has(programs):
    """All but the portable ones and the scripts a test wrote for itself."""
    scratch = Path(tempfile.gettempdir()).resolve()
    return sorted({program for program in programs if Path(program).name not in PORTABLE_PROGRAMS
                   and not Path(program).resolve().is_relative_to(scratch)})


class PortableTestCase(unittest.TestCase):
    def run(self, result=None):
        started.clear()
        if not getattr(getattr(self, self._testMethodName), 'is_mac_only', False):
            self.addCleanup(self.check_programs)
        return super().run(result)

    def check_programs(self):
        self.assertEqual(programs_only_a_mac_has(started), [],
                         'GitHub runs this test on Linux: mark it mac_only, or replace the command')


class ReleaseTests(PortableTestCase):
    def test_a_program_of_macos_is_noticed_on_a_mac(self):
        self.assertEqual(programs_only_a_mac_has(['git', '/bin/sh', sys.executable]), [])
        self.assertEqual(programs_only_a_mac_has(['/bin/cp', 'git', '/usr/bin/xcrun']), ['/bin/cp', '/usr/bin/xcrun'])
        subprocess.run(['git', '--version'], check=True, capture_output=True)
        with patch.object(subprocess, 'run'):
            subprocess.run(['/usr/bin/codesign', '--version'])
        self.assertEqual([Path(program).name for program in started], ['git'])

    def test_export_uses_committed_native_verifier_before_linking_vendor(self):
        for code in (0, 9):
            with self.subTest(verifier_exit=code), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                vendor = root / 'Packages/SherpaOnnxKit/Vendor'
                vendor.mkdir(parents=True)
                sentinel = vendor / 'fixture-library'
                sentinel.write_text('preserve original vendor')
                archive = io.BytesIO()
                with tarfile.open(fileobj=archive, mode='w') as bundle:
                    script = f'import sys\nsys.exit({code})\n'.encode()
                    info = tarfile.TarInfo('scripts/native_inputs.py')
                    info.size = len(script)
                    bundle.addfile(info, io.BytesIO(script))
                    directory = tarfile.TarInfo('Packages/SherpaOnnxKit')
                    directory.type = tarfile.DIRTYPE
                    bundle.addfile(directory)
                with patch.object(release, 'ROOT', root), \
                     patch.object(release.subprocess, 'check_output', return_value=archive.getvalue()):
                    if code:
                        with self.assertRaises(subprocess.CalledProcessError):
                            release.export_snapshot('a' * 40)
                        self.assertFalse((root / 'dist/release-source/Packages/SherpaOnnxKit/Vendor').exists())
                    else:
                        source = release.export_snapshot('a' * 40)
                        self.assertEqual((source / 'Packages/SherpaOnnxKit/Vendor').resolve(), vendor.resolve())
                self.assertEqual(sentinel.read_text(), 'preserve original vendor')

    def test_release_app_is_unregistered_and_never_left_behind(self):
        for failure in (None, RuntimeError('packaging failed')):
            with self.subTest(failure=failure), tempfile.TemporaryDirectory() as temporary, \
                    patch.object(release.subprocess, 'run') as run:
                app = Path(temporary) / 'Build/Products/Release/glyvox.app'
                (app / 'Contents').mkdir(parents=True)
                (app / 'Contents/leftover').touch()
                framework = app.parent / 'GlyvoxCore.framework'
                framework.mkdir()
                try:
                    with release.temporary_release_app(app) as unregister:
                        self.assertFalse(app.exists(), 'an earlier copy must not be overwritten in place')
                        app.mkdir()
                        unregister()
                        self.assertTrue(app.exists())
                        if failure:
                            raise failure
                except RuntimeError as error:
                    self.assertIs(error, failure)
                self.assertFalse(app.exists())
                self.assertTrue(framework.exists())
                self.assertEqual([call.args[0] for call in run.call_args_list],
                                 [[release.LSREGISTER, '-u', app.resolve()]] * 3)

    def test_prepare_builds_and_packages_inside_the_temporary_app_scope(self):
        source = Path(release.__file__).read_text()
        body = source[source.index('def prepare('):source.index('def publish(')]
        scope = body.index('with temporary_release_app(app)')
        self.assertLess(scope, body.index('logged(release_build'))
        for step in ('logged(release_build', 'sign_app(app', 'scripts/package-update.py'):
            line = next(line for line in body.splitlines() if step in line)
            self.assertGreaterEqual(len(line) - len(line.lstrip()), 8, step)

    def test_only_main_pushes_prepare_releases(self):
        sha = 'a' * 40
        self.assertIsNone(release.pushed_commit(f'refs/heads/feature {sha} refs/heads/feature {release.ZERO}\n'))
        self.assertIsNone(release.pushed_commit(f'refs/tags/v1 {sha} refs/tags/v1 {release.ZERO}\n'))
        self.assertEqual(release.pushed_commit(f'refs/heads/main {sha} refs/heads/main {release.ZERO}\n'), (sha, release.ZERO))

    def test_only_website_ios_and_markdown_guidance_are_outside_the_app(self):
        for path in ('apps/marketing/src/pages/index.astro', 'apps/marketing/package.json',
                     'apps/ios/project.yml', 'apps/ios/Glyvox/GlyvoxApp.swift',
                     'CLAUDE.md', 'AGENTS.md', 'README.md', 'docs/updates.md', 'docs/installer/DESIGN.md'):
            self.assertFalse(release.is_app_path(path), path)
        for path in ('Sources/App/Views/HomePage.swift', 'Packages/GlyvoxCore/README.md',
                     'Sources/App/Resources/Acknowledgements.txt', 'project.yml', 'scripts/release.py',
                     'scripts/README.md', '.github/workflows/release.yml', 'Package.resolved',
                     'apps/marketing-other/x.ts', 'apps/iosx/x.swift', 'docs/diagram.png',
                     'eval/results/summary.json', 'Packages/GlyvoxCore/Sources/GlyvoxCore/Audio/AudioRecorder+iOS.swift'):
            self.assertTrue(release.is_app_path(path), path)

    def test_app_changes_compare_against_the_released_commit(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            git = lambda *args: subprocess.run(['git', '-C', root, *args], check=True,
                                               capture_output=True, text=True).stdout.strip()
            git('init', '-q', '-b', 'main')
            git('config', 'user.email', 'test@example.com')
            git('config', 'user.name', 'Test')
            def commit(path, text):
                (root / path).parent.mkdir(parents=True, exist_ok=True)
                (root / path).write_text(text)
                git('add', '-A')
                git('commit', '-q', '-m', path)
                return git('rev-parse', 'HEAD')
            released = commit('Sources/App/App.swift', 'one')
            website = commit('apps/marketing/src/index.astro', 'site')
            guidance = commit('CLAUDE.md', 'rules')
            with patch.object(release, 'ROOT', root):
                self.assertEqual(release.app_changes(website, released), [])
                self.assertEqual(release.app_changes(guidance, released), [])
                app = commit('Sources/App/App.swift', 'two')
                self.assertEqual(release.app_changes(app, released), ['Sources/App/App.swift'])
                # A website change after an app change still releases the app change.
                later = commit('apps/marketing/src/index.astro', 'site 2')
                self.assertEqual(release.app_changes(later, released), ['Sources/App/App.swift'])
                # A lockfile change that leaves the root importer (moon) alone is the website's.
                lock = "lockfileVersion: '9.0'\n\nimporters:\n\n  .:\n    devDependencies:\n      moon: 1\n\n  apps/marketing:\n    dependencies:\n"
                base = commit('pnpm-lock.yaml', lock + '      gsap: 3\n')
                site = commit('pnpm-lock.yaml', lock + '      gsap: 3\n      three: 1\n')
                self.assertEqual(release.app_changes(site, base), [])
                tooling = commit('pnpm-lock.yaml', lock.replace('moon: 1', 'moon: 2') + '      gsap: 3\n')
                self.assertEqual(release.app_changes(tooling, site), ['pnpm-lock.yaml'])
                self.assertEqual(release.app_changes(base, released), ['Sources/App/App.swift', 'pnpm-lock.yaml'])
                git('checkout', '-q', '--orphan', 'other')
                unrelated = commit('apps/marketing/x.md', 'x')
                self.assertTrue(release.app_changes(unrelated, released))

    def test_website_only_pushes_skip_preparation_and_publication(self):
        sha = 'b' * 40
        with patch.object(release, 'latest_release_commit', return_value=('v1.0.0-build.1', 'a' * 40)), \
                patch.object(release, 'app_changes', return_value=[]), patch.dict('os.environ', {}, clear=False):
            import os
            os.environ.pop('GLYVOX_RELEASE_FORCE', None)
            self.assertFalse(release.needs_app_release(sha))
            os.environ['GLYVOX_RELEASE_FORCE'] = '1'
            self.assertTrue(release.needs_app_release(sha))
            os.environ.pop('GLYVOX_RELEASE_FORCE')
        with patch.object(release, 'latest_release_commit', return_value=('v1.0.0-build.1', 'a' * 40)), \
                patch.object(release, 'app_changes', return_value=['Sources/App/App.swift']):
            self.assertTrue(release.needs_app_release(sha))
        # The first release has nothing to compare with or continue.
        for listed in ([], [{'tag_name': 'v1.0.0-build.1', 'draft': True, 'prerelease': False}]):
            with patch.object(release, 'releases', return_value=listed), \
                    patch.object(release, 'gh', side_effect=AssertionError('no release to read')):
                self.assertTrue(release.needs_app_release(sha))
                release.check_previous_release()
        with patch.object(release, 'releases', side_effect=RuntimeError('offline')):
            with self.assertRaisesRegex(RuntimeError, 'offline'):
                release.check_previous_release()
        # Publication: no draft and nothing for the app is a skip, not a failure.
        main_ref = lambda *args, capture=False: sha
        with patch.object(release, 'gh', side_effect=main_ref), \
                patch.object(release, 'run', side_effect=lambda *a, **k: '5' if 'rev-list' in a
                             else 'CFBundleShortVersionString: "1.0.0"'), \
                patch.object(release, 'release_for', return_value=None):
            with patch.object(release, 'needs_app_release', return_value=False):
                self.assertIsNone(release.publish(sha))
            with patch.object(release, 'needs_app_release', return_value=True):
                with self.assertRaisesRegex(RuntimeError, 'No locally built draft'):
                    release.publish(sha)

    def test_github_calls_use_the_repository_owner_login(self):
        saved = subprocess.CompletedProcess([], 0, stdout='owner-fixture\n', stderr='')
        missing = subprocess.CompletedProcess([], 1, stdout='', stderr='no account')
        for existing, result, expected in (({}, saved, 'owner-fixture'), ({}, missing, None),
                                           ({'GH_TOKEN': 'ci-fixture'}, saved, None)):
            release.owner_environment.cache_clear()
            with self.subTest(existing=existing, code=result.returncode), \
                    patch.dict('os.environ', existing, clear=True), \
                    patch.object(release.subprocess, 'run', return_value=result) as called:
                environment = release.owner_environment()
                self.assertEqual(environment and environment['GH_TOKEN'], expected)
                self.assertEqual(called.call_count, 0 if existing else 1)
                if called.call_count:
                    self.assertEqual(called.call_args.args[0],
                                     ['gh', 'auth', 'token', '--user', release.REPO.split('/')[0]])
        release.owner_environment.cache_clear()

    def test_release_runs_full_length_tests_in_parallel_clones(self):
        source = Path(release.__file__).read_text()
        self.assertIn('test_env["TEST_RUNNER_GLYVOX_LONG_TESTS"] = "1"', source)
        self.assertIn('"test", "-parallel-testing-enabled", "YES"', source)
        self.assertNotIn('"-parallel-testing-enabled", "NO"', source)

    def test_release_repeats_length_dependent_tests_as_github_runs_them(self):
        root = Path(__file__).resolve().parents[1]
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        suites = runner['length_dependent_suites'](root)
        self.assertIn('GlyvoxCoreTests/PipelineSequenceTests', suites)
        self.assertIn('GlyvoxAppTests/CleanupSequenceTests', suites)
        self.assertNotIn('GlyvoxCoreTests/TextDeliveryRegressionTests', suites)
        for credential_free in (False, True):
            self.assertEqual(runner['short_test_selection'](root, credential_free), [f'-only-testing:{name}' for name in suites])

        def tree(**results):
            return {'testNodes': [{'nodeType': 'Test Case', 'nodeIdentifier': name.replace('_', '/') + '()', 'result': result}
                                  for name, result in results.items()]}
        verify, chosen = runner['verify_short_tests'], ['-only-testing:Core/A', '-only-testing:App/B/testOne']
        long = tree(A_testOne='Passed', A_testModel='Skipped', B_testOne='Passed', B_testTwo='Passed', C_testOne='Passed')
        self.assertEqual(verify(tree(A_testOne='Passed', A_testModel='Skipped', B_testOne='Passed'), long, chosen),
                         {'suites': ['A', 'B'], 'passed': 2, 'skipped': 1})
        for short, message in [
            (tree(A_testOne='Passed', A_testModel='Skipped'), 'did not run: B/testOne'),
            (tree(A_testOne='Failed', A_testTwo='Passed', B_testOne='Passed'), r'did not pass: A/testModel \(not run\), A/testOne \(Failed\)'),
            (tree(A_testOne='Skipped', A_testTwo='Passed', A_testModel='Skipped', B_testOne='Passed'), r'did not pass: A/testOne \(Skipped\)'),
        ]:
            with self.subTest(message=message), self.assertRaisesRegex(RuntimeError, message):
                verify(short, long, chosen)

        # The switch of the long run must not reach the short one, whoever set it.
        with tempfile.TemporaryDirectory() as scratch:
            output, calls = Path(scratch), []
            tools = {'short_test_selection': lambda source, credential_free: [f'free {credential_free}'],
                     'test_tree': lambda path: path.name, 'verify_short_tests': lambda *found: {'suites': ['A'], 'passed': 1, 'found': found}}
            with patch.object(release, 'logged', side_effect=lambda *args, **options: calls.append((args, options))):
                report = release.run_short_tests(['xcodebuild'], output, output, output / 'tests.xcresult', 'credential-free',
                                                 {'HOME': '/fixture', 'TEST_RUNNER_GLYVOX_LONG_TESTS': '1', 'GLYVOX_LONG_TESTS': '1'}, tools)
            (command, *_), options = calls[0]
            self.assertIn('test-without-building', command)
            self.assertEqual(command[-1], 'free True')
            self.assertEqual(options, {'env': {'HOME': '/fixture'}, 'timeout': release.SHORT_TEST_SECONDS})
            self.assertEqual(report['found'], ('short-tests.xcresult', 'tests.xcresult', ['free True']))

    def test_github_checks_the_rest_after_a_failed_test_but_not_after_a_failed_build(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        with tempfile.TemporaryDirectory() as scratch:
            log, output = Path(scratch) / 'tests.log', Path(scratch) / 'output'
            for text, built in [('Testing started\n** TEST FAILED **\n', 'true'), ('** TEST SUCCEEDED **\n\nTesting started\n', 'true'),
                                ('Testing failed:\n\tTesting cancelled because the build failed.\n\n** TEST FAILED **\n', 'false'), ('', 'false')]:
                log.write_text(text)
                output.write_text('')
                runner['report_built_tests'](log, output)
                self.assertEqual(output.read_text(), f'tests-built={built}\n', text)
        workflow = (Path(release.__file__).resolve().parents[1] / '.github/workflows/ci.yml').read_text()
        steps = {step.split('\n')[0]: step for step in workflow.split('      - name: ')[1:]}
        self.assertIn('\n        id: core\n', steps['Run the credential-free Core suite'])
        for name in ('Run the provider tests with stand-in keys', 'Verify the release and vault script contracts'):
            self.assertIn("\n        if: ${{ !cancelled() && steps.core.outputs.tests-built == 'true' }}\n", steps[name])

    def test_length_dependent_tests_are_found_in_the_sources(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            folder = root / 'Packages/Core/Tests/CoreTests'
            folder.mkdir(parents=True)
            source = folder / 'A.swift'
            source.write_text('/// `GLYVOX_LONG_TESTS=1` runs more.\nfinal class ATests: XCTestCase {\n    // LongTests.enabled\n}\n')
            with self.assertRaisesRegex(RuntimeError, 'Found no test class'):
                runner['length_dependent_suites'](root)
            source.write_text('final class ATests: XCTestCase {\n    let long = LongTests.enabled\n}\n')
            self.assertEqual(runner['length_dependent_suites'](root), ['CoreTests/ATests'])
            with self.assertRaisesRegex(RuntimeError, 'allows none'):
                runner['short_test_selection'](root, True)
            source.write_text('enum World {\n    static let long = LongTests.enabled\n}\n')
            with self.assertRaisesRegex(RuntimeError, 'A.swift:2 reads the long-test switch outside'):
                runner['length_dependent_suites'](root)

    def test_a_command_with_a_deadline_ends_with_what_it_started(self):
        with tempfile.TemporaryDirectory() as scratch:
            log = Path(scratch) / 'log'
            release.logged(['/bin/sh', '-c', 'echo done'], scratch, log, timeout=30)
            self.assertIn('done', log.read_text())
            with self.assertRaisesRegex(RuntimeError, 'Local validation failed'), patch('sys.stderr', io.StringIO()):
                release.logged(['/bin/sh', '-c', 'exit 3'], scratch, log, timeout=30)
            in_a_group_of_its_own = ('import subprocess; child = subprocess.Popen(["sleep", "60"], start_new_session=True); '
                                     'print(child.pid, flush=True); child.wait()')
            for command in [['/bin/sh', '-c', 'sleep 60 & echo $! >&2; wait'],
                            ['/bin/sh', '-c', '(sleep 60 & echo $! >&2); exec sleep 60'],  # Its parent has ended.
                            [sys.executable, '-c', in_a_group_of_its_own]]:
                with self.subTest(command=command[-1]):
                    with self.assertRaisesRegex(RuntimeError, 'exceeded 2 seconds'):
                        release.logged(command, scratch, log, timeout=2)
                    child = int(log.read_text().split()[-1])
                    for _ in range(100):
                        if subprocess.run(['ps', '-p', str(child)], capture_output=True).returncode:
                            break
                        time.sleep(0.05)
                    else:
                        self.fail('A child outlived the deadline')

    def test_release_runs_every_native_check(self):
        checks = runpy.run_path(str(Path(__file__).with_name('verify-native-checks.py')))
        names = [*checks['FIXTURES'], *checks['APP_SCRIPTS'], *checks['PAGES']]
        source = Path(__file__).resolve().parents[1]
        prepare = inspect.getsource(release.prepare)
        self.assertLess(prepare.index('run_short_tests('), prepare.index('run_native_checks('), 'Not beside tests with deadlines')
        self.assertLess(prepare.index('run_native_checks('), prepare.index('live_insertion_evidence('))
        self.assertIn('"nativeChecks": native_checks', prepare)

        def report(failed=(), unrun=(), stopped=None):
            def run(command, folder, log, *, env, timeout):
                self.assertNotIn('--only', command)
                self.assertEqual(command[command.index('--app') + 1], Path('/Debug.app'))
                self.assertEqual((env['GLYVOX_RENDER_OFFSCREEN'], timeout), ('1', release.NATIVE_CHECK_SECONDS))
                self.assertNotIn('ANTHROPIC_API_KEY', env)
                root = command[command.index('--output') + 1]
                done = [name for name in names if name not in unrun]
                for name in [*done, *unrun[:1]]:
                    (root / name).mkdir()
                    (root / name / 'log.txt').write_text(f'log of {name}')
                checks['save']([{'check': name, 'passed': name not in failed, 'exit': 0, 'seconds': 1.0} for name in done], root)
                if stopped:
                    raise RuntimeError(stopped)
            return run
        with tempfile.TemporaryDirectory() as scratch, patch.dict(os.environ, {'ANTHROPIC_API_KEY': 'fixture'}):
            output = Path(scratch)
            with patch.object(release, 'logged', side_effect=report()):
                self.assertEqual(release.run_native_checks(source, output, Path('/Debug.app')),
                                 {'passed': len(names), 'seconds': len(names), 'checks': names})
            self.assertEqual(list(output.iterdir()), [])
            for options, message in [
                ({'failed': ['header'], 'stopped': 'Local validation failed'}, 'Native checks: header failed. Local validation failed'),
                ({'unrun': ['menu', 'native-ui'], 'stopped': 'exceeded'}, r'menu did not finish, 1 did not run \(native-ui\)\. exceeded'),
                ({'unrun': ['menu']}, 'menu did not finish'),  # A run that claims success without it.
            ]:
                with self.subTest(message=message), patch.object(release, 'logged', side_effect=report(**options)), \
                        self.assertRaisesRegex(RuntimeError, message):
                    release.run_native_checks(source, output, Path('/Debug.app'))
            self.assertEqual({path.name for path in output.iterdir()}, {'native-check-header.log', 'native-check-menu.log'})
            with patch.object(release, 'logged', side_effect=RuntimeError('No app')), self.assertRaisesRegex(RuntimeError, 'No app'):
                release.run_native_checks(source, output, Path('/Debug.app'))

    def test_a_native_check_that_hangs_is_stopped_with_its_app(self):
        checks = runpy.run_path(str(Path(__file__).with_name('verify-native-checks.py')))
        with tempfile.TemporaryDirectory() as scratch, contextlib.redirect_stdout(io.StringIO()):
            code = ('import subprocess; child = subprocess.Popen(["sleep", "60"], start_new_session=True); '
                    'print(child.pid, flush=True); child.wait()')
            result = checks['run']('fixture', [sys.executable, '-c', code], Path(scratch), {}, timeout=2)
            child = (Path(scratch) / 'log.txt').read_text().split()[0]
        self.assertFalse(result['passed'])
        self.assertTrue(subprocess.run(['ps', '-p', child, '-o', 'stat='], capture_output=True, text=True).stdout.strip()[:1] in ('', 'Z'))

    def test_deletion_is_rejected(self):
        with self.assertRaises(RuntimeError):
            release.pushed_commit(f'(delete) {release.ZERO} refs/heads/main {"a" * 40}')

    def test_version_has_unique_monotonic_build_tag(self):
        self.assertEqual(release.version_for('CFBundleShortVersionString: "0.1.1"', 3), ('0.1.1', 'v0.1.1-build.3'))
        self.assertNotEqual(release.version_for('CFBundleShortVersionString: "0.1.1"', 4)[1], 'v0.1.1-build.3')

    def test_credential_free_scope_uses_the_local_allowlist(self):
        source = Path(__file__).resolve().parents[1]
        selection = release.core_test_selection(source, 'credential-free')
        self.assertIn('-only-testing:GlyvoxCoreTests/OnboardingProgressTests', selection)
        self.assertIn('-only-testing:GlyvoxCoreTests/CLIProcessTests', selection)
        self.assertIn('-only-testing:GlyvoxCoreTests/TextDeliveryRegressionTests', selection)
        self.assertNotIn('-only-testing:GlyvoxCoreTests/AppIdentityTests', selection)
        # App logic tests are credential-free as a whole target.
        self.assertEqual(selection[-1], '-only-testing:GlyvoxAppTests')
        self.assertEqual(selection.count('-only-testing:GlyvoxAppTests'), 1)
        self.assertEqual(selection.count('-only-testing:GlyvoxControlTests'), 1)
        self.assertFalse(any('CredentialTests' in name or 'RefinerWireTests' in name for name in selection))
        self.assertFalse(any('SonioxMediaTests' in name or 'CredentialRemovalTests' in name for name in selection))
        self.assertEqual(release.core_test_selection(source, 'full'), [])
        # The CI-only unsigned route is a runner flag, never part of release selection.
        self.assertFalse(any('CODE_SIGN' in name for name in selection))

    def test_credential_free_selection_rejects_forbidden_suites_and_cases(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        select = runner['credential_free_selection']
        for suite in [*runner['EXCLUDED_SUITES'], 'AppIdentityTests']:
            with self.subTest(suite=suite), self.assertRaises(RuntimeError):
                select([suite], [])
        for suite in runner['EXCLUDED_SUITES']:
            with self.subTest(case=suite), self.assertRaises(RuntimeError):
                select([], [suite + '/testFixture'])
        for case in runner['EXCLUDED_CASES']:
            with self.subTest(case=case), self.assertRaises(RuntimeError):
                select([], [case])
        for names in ([], ['SafeTests', 'SafeTests'], ['*'], ['../SafeTests']):
            with self.subTest(names=names), self.assertRaises(RuntimeError):
                select(names, [])

    def test_every_core_test_runs_in_ci_or_says_why_not(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        tests = runner['core_tests'](Path(__file__).resolve().parents[1])
        self.assertGreater(sum(map(len, tests.values())), 800)
        self.assertEqual(runner['coverage_problems'](tests), [],
                         'Name it in SUITES or CASES of scripts/test-local-e2e.py, or exclude it there with a reason')
        excluded = runner['EXCLUDED_SUITES'] | runner['EXCLUDED_CASES']
        self.assertTrue(all(reason.strip() for reason in excluded.values()))
        self.assertFalse(set(runner['SUITES']) & set(runner['EXCLUDED_SUITES']))

        def problems(tests, suites=(), cases=(), excluded_suites=(), excluded_cases=()):
            return runner['coverage_problems'](tests, suites, cases, excluded_suites, excluded_cases)
        found = {'ATests': {'testOne', 'testTwo'}, 'BTests': {'testOne'}}
        self.assertEqual(problems(found, ['ATests'], [], ['BTests']), [])
        self.assertEqual(problems(found, ['ATests']), ['BTests neither runs nor is excluded with a reason'])
        self.assertEqual(problems(found, ['BTests'], ['ATests/testOne']),
                         ['ATests/testTwo neither runs nor is excluded with a reason'])
        self.assertEqual(problems(found, ['BTests'], ['ATests/testOne'], [], ['ATests/testTwo']), [])
        self.assertEqual(problems(found, ['ATests', 'BTests', 'OldTests'], ['ATests/testGone']),
                         ['OldTests is listed but no longer exists', 'ATests/testGone is listed but no longer exists'])

    def test_provider_tests_run_alone_and_must_all_run(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        names = runner['provider_key_names']()
        self.assertIn('TranscriberWireTests', names)
        self.assertIn('WordConfidenceTests/testCloudRepliesReportWordConfidence', names)
        # Nothing that reads saved keys, runs a person's own tools or needs an installed model.
        for name in ('KeychainAccessTests', 'CredentialEditorTests', 'CredentialRemovalTests', 'RecordingPrerequisitesTests',
                     'CLIRefinerLiveLeakTests', 'QueueYieldLatencyTests', 'WordConfidenceTests/testDumpCuesForEvaluation'):
            self.assertNotIn(name, names)

        def tree(**results):
            return {'testNodes': [{'nodeType': 'Test Plan', 'children': [
                {'nodeType': 'Test Case', 'nodeIdentifier': name.replace('_', '/') + '()', 'result': result}
                for name, result in results.items()]}]}
        verify = runner['verify_provider_tests']
        self.assertEqual(verify(tree(A_testOne='Passed', B_testOne='Passed'), ['A', 'B/testOne']), 2)
        with self.assertRaisesRegex(RuntimeError, 'did not run: B/testTwo'):
            verify(tree(A_testOne='Passed', B_testOne='Passed'), ['A', 'B/testTwo'])
        for result in ('Failed', 'Skipped'):
            with self.assertRaisesRegex(RuntimeError, 'did not pass: A/testOne'):
                verify(tree(A_testOne=result), ['A'])

    def test_core_tests_are_found_in_extensions_and_not_in_other_types(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        with tempfile.TemporaryDirectory() as scratch:
            folder = Path(scratch) / runner['CORE_TESTS']
            folder.mkdir(parents=True)
            (folder / 'A.swift').write_text('''@MainActor
final class ATests: XCTestCase {
    func testOne() async throws {}
    @MainActor func testTwo() {}
    private func testing(_ value: Int) {}
}
@MainActor final class BTests: XCTestCase {
    func testOne() {}
}
private struct Helper {
    func testNothing() {}
}
''')
            (folder / 'A+More.swift').write_text('extension ATests {\n    func testThree() {}\n}\n')
            self.assertEqual(runner['core_tests'](Path(scratch)),
                             {'ATests': {'testOne', 'testTwo', 'testThree'}, 'BTests': {'testOne'}})

    def test_a_test_that_is_declared_but_never_runs_is_named(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        with tempfile.TemporaryDirectory() as scratch:
            root = Path(scratch)
            for folder, text in (
                # testTwo follows a missing brace; the class only for iOS is never built here.
                ('CORE_TESTS', 'final class ATests: XCTestCase {\n    func testOne() {\n    func testTwo() {}\n    }\n}\n'
                               'final class KeychainAccessTests: XCTestCase {\n    func testKeys() {}\n}\n'
                               'final class FastModeTests: XCTestCase {\n    func testFast() {}\n}\n'
                               '#if os(iOS)\nfinal class PhoneTests: XCTestCase {\n    func testPhone() {}\n}\n#endif\n'),
                ('CONTROL_TESTS', 'final class BTests: XCTestCase {\n    func testOne() {}\n}\n'),
                ('APP_TESTS', 'final class CTests: ControlTestCase {\n    #if os(macOS)\n    func testOne() {}\n    #else\n'
                              '    func testPhone() {}\n    #endif\n}\n')):
                (root / runner[folder]).mkdir(parents=True)
                (root / runner[folder] / 'Tests.swift').write_text(text)

            def unrun(*names, **options):
                return runner['unrun_tests']({'testNodes': [{'nodeType': 'Test Plan', 'children': [
                    {'nodeType': 'Test Case', 'nodeIdentifier': name.split('/', 1)[1] + '()',
                     'nodeIdentifierURL': f'test://com.apple.xcode/glyvox/{name}'} for name in names]}]}, root, **options)
            app = ['GlyvoxControlTests/BTests/testOne', 'GlyvoxAppTests/CTests/testOne']
            self.assertEqual(unrun('GlyvoxCoreTests/ATests/testOne', *app), ['GlyvoxCoreTests/ATests/testTwo'])
            core = ['GlyvoxCoreTests/ATests/testOne', 'GlyvoxCoreTests/ATests/testTwo']
            self.assertEqual(unrun(*core, *app), [])
            self.assertEqual(unrun(*core), sorted(app))
            self.assertEqual(unrun(provider_keys=True), ['GlyvoxCoreTests/FastModeTests/testFast'])
            self.assertEqual(unrun('GlyvoxCoreTests/FastModeTests/testFast', provider_keys=True), [])

    def test_app_test_gate_requires_executed_passing_app_cases(self):
        runner = runpy.run_path(str(Path(__file__).with_name('test-local-e2e.py')))
        verify = runner['verify_app_tests']

        def tree(*cases, target='GlyvoxAppTests', control=(('testProtocol', 'Passed'),)):
            return {'testNodes': [{'nodeType': 'Unit test bundle', 'children': [
                {'nodeType': 'Test Case', 'nodeIdentifier': name, 'result': result,
                 'nodeIdentifierURL': f'test://com.apple.xcode/glyvox/{bundle}/Suite/{name}'}
                for name, result in group]} for bundle, group in ((target, cases), ('GlyvoxControlTests', control))]}

        required = [(f"ExperimentalFeatureTests/{name}()", "Passed") for name in runner["EXPERIMENT_TESTS"]]
        self.assertEqual(verify(tree(*required))['passed'], len(required))
        with self.assertRaisesRegex(RuntimeError, 'No GlyvoxControlTests'):
            verify(tree(*required, control=()))
        with self.assertRaisesRegex(RuntimeError, 'did not pass: testProtocol'):
            verify(tree(*required, control=(('testProtocol', 'Skipped'),)))
        for index in range(len(required)):
            with self.assertRaisesRegex(RuntimeError, 'Missing experimental feature coverage'):
                verify(tree(('testA', 'Passed'), *required[:index], *required[index + 1:]))
        for bad in [{'testNodes': []}, tree(('testA', 'Passed'), target='GlyvoxCoreTests')]:
            with self.subTest(tree=bad), self.assertRaisesRegex(RuntimeError, 'No GlyvoxAppTests'):
                verify(bad)
        for status in ['Failed', 'Skipped', 'Expected Failure', None]:
            with self.subTest(status=status), self.assertRaisesRegex(RuntimeError, 'did not pass'):
                verify(tree(('testA', 'Passed'), ('testB', status)))

    def test_unknown_scope_never_expands_to_full_tests(self):
        with self.assertRaisesRegex(RuntimeError, 'Unknown release test scope'):
            release.core_test_selection(Path('.'), 'typo')

    def test_local_test_environment_excludes_unrelated_settings(self):
        with patch.dict(release.os.environ, {'HOME': '/fixture', 'PATH': '/bin',
                                            'UNRELATED_SETTING': 'excluded'}, clear=True):
            self.assertEqual(release.local_test_environment(), {'HOME': '/fixture', 'PATH': '/bin'})

    def test_manifest_records_scope_and_exact_exclusions(self):
        for scope in release.TEST_SCOPES:
            manifest = self.manifest() | {'verification': release.verification_for(scope)}
            release.validate_manifest(manifest, 'a' * 40, manifest['tag'])
        for verification in [None, {}, {'testScope': 'typo'},
                             {'testScope': 'credential-free', 'excluded': []}]:
            manifest = self.manifest() | {'verification': verification}
            with self.assertRaises(RuntimeError):
                release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def manifest(self):
        return {'commit': 'a' * 40, 'tag': 'v0.1.1-build.3', 'version': '0.1.1', 'build': 3,
                'signing': dict(release_signing.POLICY),
                'sha256': {'Glyvox-0.1.1-3-arm64.dmg': 'b' * 64, 'appcast.xml': 'c' * 64}}

    def test_manifest_binds_archive_to_commit(self):
        self.assertEqual(release.validate_manifest(self.manifest(), 'a' * 40, 'v0.1.1-build.3'), 'Glyvox-0.1.1-3-arm64.dmg')
        with self.assertRaises(RuntimeError):
            release.validate_manifest(self.manifest(), 'd' * 40, 'v0.1.1-build.3')

    def test_new_releases_require_native_and_web_insertion_evidence(self):
        manifest = self.manifest() | {'version': '0.4.2', 'tag': 'v0.4.2-build.3',
            'sha256': {'Glyvox-0.4.2-3-arm64.dmg': 'b' * 64, 'appcast.xml': 'c' * 64}}
        evidence = {'status': 'passed', 'commit': 'a' * 40, 'cases': 4,
            'binarySHA256': {name: 'd' * 64 for name in ('Glyvox Debug', 'Glyvox Debug.debug.dylib', 'GlyvoxCore')},
            'verifiedTargets': [[app, method] for app in ('com.apple.TextEdit', 'com.google.Chrome')
                                for method in ('auto', 'paste')]}
        for invalid in ({}, evidence | {'commit': 'e' * 40}, evidence | {'status': 'failed'},
                        evidence | {'verifiedTargets': []}, evidence | {'binarySHA256': {}},
                        evidence | {'cases': True}):
            with self.assertRaisesRegex(RuntimeError, 'insertion evidence'):
                release.validate_manifest(manifest | {'liveInsertion': invalid}, 'a' * 40, manifest['tag'])
        release.validate_manifest(manifest | {'liveInsertion': evidence}, 'a' * 40, manifest['tag'])

    def test_manifest_version_and_build_must_match_tag(self):
        for version, build in [('0.9.9', 3), ('0.1.1', 4)]:
            with self.subTest(version=version, build=build):
                manifest = self.manifest()
                manifest.update(version=version, build=build)
                manifest['sha256'] = {f'Glyvox-{version}-{build}-arm64.dmg': 'b' * 64,
                                      'appcast.xml': 'c' * 64}
                with self.assertRaisesRegex(RuntimeError, 'version/build'):
                    release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def test_unverified_live_insertion_is_honest_and_commit_bound(self):
        manifest = self.manifest() | {'version': '0.4.2', 'tag': 'v0.4.2-build.3',
            'sha256': {'Glyvox-0.4.2-3-arm64.dmg': 'b' * 64, 'appcast.xml': 'c' * 64}}
        evidence = {'status': 'unverified', 'commit': 'a' * 40,
                    'reason': 'Debug Accessibility is unavailable.',
                    'releasePolicy': 'report-unverified-after-release'}
        release.validate_manifest(manifest | {'liveInsertion': evidence}, 'a' * 40, manifest['tag'])
        for invalid in (evidence | {'reason': ''}, evidence | {'reason': ' '},
                        evidence | {'commit': 'e' * 40}, evidence | {'releasePolicy': None},
                        evidence | {'cases': 4}, evidence | {'verifiedTargets': [['com.apple.TextEdit', 'auto']]}):
            with self.subTest(evidence=invalid), self.assertRaises(RuntimeError):
                release.validate_manifest(manifest | {'liveInsertion': invalid}, 'a' * 40, manifest['tag'])

    def test_live_insertion_policy_retains_failure_and_does_not_invent_success(self):
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory)
            report = output / 'insertion-e2e.json'
            failure = {'status': 'failed', 'reason': 'Missing live editor receipts'}
            report.write_text(json.dumps(failure))
            with patch.object(release, 'logged', side_effect=RuntimeError('Fixture incomplete')):
                with self.assertRaisesRegex(RuntimeError, 'Fixture incomplete'):
                    release.live_insertion_evidence(output, output, output / 'Debug.app', 'a' * 40)
                evidence = release.live_insertion_evidence(
                    output, output, output / 'Debug.app', 'a' * 40, 'Debug Accessibility unavailable')
            self.assertEqual(evidence['status'], 'unverified')
            self.assertNotIn('cases', evidence)
            self.assertEqual(json.loads(report.read_text()), failure)
            passed = {'status': 'passed', 'cases': 4}
            report.write_text(json.dumps(passed))
            with patch.object(release, 'logged'):
                self.assertEqual(release.live_insertion_evidence(
                    output, output, output / 'Debug.app', 'a' * 40, 'Unused reason'),
                    passed | {'commit': 'a' * 40})

    def test_manifest_rejects_boolean_build_numbers(self):
        manifest = self.manifest()
        manifest.update(build=True, tag='v0.1.1-build.True')
        manifest['sha256'] = {'Glyvox-0.1.1-True-arm64.dmg': 'b' * 64, 'appcast.xml': 'c' * 64}
        with self.assertRaisesRegex(RuntimeError, 'build'):
            release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def test_manifest_rejects_other_tags_paths_and_missing_assets(self):
        with self.assertRaises(RuntimeError):
            release.validate_manifest(self.manifest(), 'a' * 40, 'v0.1.1-build.4')
        for name in ['../../secret', 'other.dmg']:
            manifest = self.manifest()
            manifest['sha256'][name] = 'b' * 64
            with self.assertRaises(RuntimeError):
                release.validate_manifest(manifest, 'a' * 40, manifest['tag'])
        manifest = self.manifest()
        del manifest['sha256']['appcast.xml']
        with self.assertRaises(RuntimeError):
            release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def stable_manifest(self, version='0.26.0', stable_digest='b' * 64):
        archive = f'Glyvox-{version}-3-arm64.dmg'
        return self.manifest() | {'version': version, 'tag': f'v{version}-build.3',
            'liveInsertion': {'status': 'unverified', 'commit': 'a' * 40, 'reason': 'Fixture.',
                              'releasePolicy': 'report-unverified-after-release'},
            'sha256': {archive: 'b' * 64, 'appcast.xml': 'c' * 64, release.STABLE_DMG: stable_digest}}

    def test_stable_dmg_is_required_and_identical_from_0_26_0(self):
        self.assertEqual(release.STABLE_DMG, 'Glyvox.dmg')
        for version, expected in [('0.25.0', False), ('0.25.9', False), ('0.26', True), ('0.26.0', True),
                                  ('0.26.1', True), ('1.0.0', True)]:
            self.assertEqual(release.has_stable_dmg(version), expected, version)
        manifest = self.stable_manifest()
        self.assertEqual(release.validate_manifest(manifest, 'a' * 40, manifest['tag']), 'Glyvox-0.26.0-3-arm64.dmg')
        missing = self.stable_manifest()
        del missing['sha256'][release.STABLE_DMG]
        different = self.stable_manifest(stable_digest='d' * 64)
        for invalid in (missing, different, self.stable_manifest(stable_digest='invalid')):
            with self.subTest(sha256=invalid['sha256']), self.assertRaises(RuntimeError):
                release.validate_manifest(invalid, 'a' * 40, invalid['tag'])
        # Older manifests keep their exact two-asset set.
        older = self.stable_manifest('0.25.0')
        with self.assertRaises(RuntimeError):
            release.validate_manifest(older, 'a' * 40, older['tag'])
        del older['sha256'][release.STABLE_DMG]
        release.validate_manifest(older, 'a' * 40, older['tag'])

    def test_download_checksums_the_versioned_and_stable_dmg(self):
        dmg = b'signed dmg bytes'
        digest = __import__('hashlib').sha256(dmg).hexdigest()
        archive = 'Glyvox-0.26.0-3-arm64.dmg'
        url = f'https://github.com/{release.REPO}/releases/download/v0.26.0-build.3/{archive}'
        appcast = ('<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>'
                   f'<sparkle:version>3</sparkle:version><enclosure url="{url}" length="{len(dmg)}" '
                   'sparkle:edSignature="sig"/></item></channel></rss>').encode()
        manifest = self.stable_manifest(stable_digest=digest)
        manifest['sha256'] = {archive: digest, 'appcast.xml': __import__('hashlib').sha256(appcast).hexdigest(),
                              release.STABLE_DMG: digest}

        def run(stable):
            with tempfile.TemporaryDirectory() as directory:
                def download(*args, **kwargs):
                    folder = Path(args[args.index('--dir') + 1])
                    (folder / 'release.json').write_text(json.dumps(manifest))
                    (folder / 'appcast.xml').write_bytes(appcast)
                    (folder / archive).write_bytes(dmg)
                    if stable is not None:
                        (folder / release.STABLE_DMG).write_bytes(stable)
                with patch.object(release, 'gh', side_effect=download), \
                        patch.object(release, 'inspect_dmg', return_value=manifest['signing']):
                    return release.download_and_verify(manifest['tag'], 'a' * 40, Path(directory))

        self.assertEqual(run(dmg)['tag'], 'v0.26.0-build.3')
        with self.assertRaisesRegex(RuntimeError, 'checksum mismatch: Glyvox.dmg'):
            run(b'other bytes')
        with self.assertRaisesRegex(RuntimeError, 'Missing uploaded asset: Glyvox.dmg'):
            run(None)

    def test_release_uploads_the_stable_dmg_beside_the_versioned_one(self):
        source = (Path(__file__).with_name('release.py')).read_text()
        self.assertIn('clone(archive, stable)', source)
        self.assertIn('gh("release", "create", tag, *assets, output / "release.json"', source)
        # The appcast is generated before the copy and keeps the versioned download URL.
        self.assertLess(source.index('package-update.py'), source.index('clone(archive, stable)'))

    @mac_only
    def test_a_cloned_release_file_is_identical_and_independent(self):
        with tempfile.TemporaryDirectory() as directory:
            archive, stable = Path(directory) / 'Glyvox-1.dmg', Path(directory) / 'Glyvox.dmg'
            archive.write_bytes(b'signed and notarized')
            release.clone(archive, stable)
            self.assertEqual(stable.read_bytes(), b'signed and notarized')
            archive.write_bytes(b'the next build')
            self.assertEqual(stable.read_bytes(), b'signed and notarized')
            with self.assertRaises(subprocess.CalledProcessError):
                release.clone(Path(directory) / 'missing.dmg', stable)

    def test_release_builds_the_official_distribution_without_licensing(self):
        source = (Path(__file__).with_name('release.py')).read_text()
        self.assertIn('release_build + ["-configuration", "Release"', source)
        self.assertIn('verify_app_distribution(app)', source)
        self.assertEqual(release.OFFICIAL_DISTRIBUTION, 'GLYVOX_DISTRIBUTION=official')
        self.assertNotIn('licensing', source)
        project = (Path(__file__).resolve().parents[1] / 'project.yml').read_text()
        self.assertIn('GLYVOX_DISTRIBUTION: community', project)
        for removed in ('POLAR', 'TRIAL', 'CHECKOUT', 'CUSTOMER_PORTAL'):
            self.assertNotIn(f'GLYVOX_{removed}', project)
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory) / 'Fixture.app'
            (app / 'Contents').mkdir(parents=True)
            for info, valid in [({'GlyvoxDistribution': 'official'}, True),
                                ({'GlyvoxDistribution': 'community'}, False), ({}, False)]:
                (app / 'Contents/Info.plist').write_bytes(__import__('plistlib').dumps(info))
                with self.subTest(info=info):
                    if valid:
                        release.verify_app_distribution(app)
                    else:
                        with self.assertRaises(RuntimeError):
                            release.verify_app_distribution(app)

    def test_manifest_rejects_invalid_hashes(self):
        manifest = self.manifest()
        manifest['sha256']['appcast.xml'] = 'invalid'
        with self.assertRaises(RuntimeError):
            release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def test_manifest_rejects_unsigned_or_changed_identity(self):
        for field, value in [('bundleID', 'com.ixchen.glyvox.debug'),
                             ('teamID', 'OTHERTEAM'), ('certificateSHA1', '0' * 40),
                             ('designatedRequirement', 'identifier "com.ixchen.glyvox"'),
                             ('designatedRequirement', 'cdhash H"' + 'a' * 40 + '"')]:
            with self.subTest(field=field, value=value):
                manifest = self.manifest()
                manifest['signing'][field] = value
                with self.assertRaises(RuntimeError):
                    release.validate_manifest(manifest, 'a' * 40, manifest['tag'])
        manifest = self.manifest()
        del manifest['signing']
        with self.assertRaises(RuntimeError):
            release.validate_manifest(manifest, 'a' * 40, manifest['tag'])

    def test_missing_certificate_does_not_fall_back(self):
        with patch.object(release_signing, 'command') as command:
            command.return_value.stdout = b'0 valid identities found'
            with self.assertRaisesRegex(RuntimeError, 'never fall back'):
                release_signing.preflight()

    def test_previous_release_identity_cannot_silently_change(self):
        release.validate_continuity(self.manifest())
        for field in ('bundleID', 'teamID', 'designatedRequirement'):
            manifest = self.manifest()
            manifest['signing'][field] = 'changed'
            with self.assertRaises(RuntimeError):
                release.validate_continuity(manifest)

    def test_only_known_legacy_release_can_migrate_without_signing_metadata(self):
        legacy = {'tag': 'v0.1.4-build.6', 'commit': '5f4462bfa63d5e2042be022f4a881b2f326fc5bc'}
        release.validate_continuity(legacy)
        for replacement in ({'tag': 'v0.1.5-build.7'}, {'commit': 'a' * 40}):
            with self.assertRaises(RuntimeError):
                release.validate_continuity(legacy | replacement)

    def test_only_the_reviewed_releases_can_change_signer(self):
        for reviewed, version in ((release.DEVELOPER_ID_MIGRATION, '0.28.0'), (release.TEAM_MIGRATION, '0.28.1')):
            previous = json.loads(json.dumps(reviewed)) | {'version': version}
            release.validate_continuity(previous)
            for changed in ({'tag': f'v{version}-build.999'}, {'commit': 'a' * 40}, {'signing': None},
                            {'signing': previous['signing'] | {'teamID': 'OTHERTEAM'}}):
                with self.subTest(version=version, changed=changed), self.assertRaises(RuntimeError):
                    release.validate_continuity(previous | changed)

    def test_release_keychain_is_listed_only_during_the_run_and_never_exposes_its_password(self):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory).resolve()
            keychain, password, config = root / 'release.keychain-db', root / 'pass', root / 'signing.json'
            keychain.write_bytes(b'')
            password.write_text('SECRET\n')
            config.write_text(json.dumps({'keychain': str(keychain), 'passwordFile': str(password)}))
            environ, listed, refuse = {'GLYVOX_SIGNING_CONFIG': str(config)}, ['/login.keychain-db'], False

            def fake(*args):
                if args[1] == 'unlock-keychain' and refuse:
                    raise subprocess.CalledProcessError(1, args)
                if args[1] == 'list-keychains' and '-s' in args:
                    listed[:] = args[args.index('-s') + 1:]
                return subprocess.CompletedProcess(args, 0, stdout=''.join(f'    "{p}"\n' for p in listed).encode())
            with patch.object(release_signing, 'command', side_effect=fake):
                with self.assertRaisesRegex(ValueError, 'build failed'), release_signing.release_keychain(environ):
                    self.assertEqual(listed, ['/login.keychain-db', str(keychain)])
                    with release_signing.release_keychain(environ):
                        pass
                    self.assertIn(str(keychain), listed)
                    raise ValueError('build failed')
                self.assertEqual(listed, ['/login.keychain-db'])
                refuse = True
                with self.assertRaises(RuntimeError) as error, release_signing.release_keychain(environ):
                    self.fail('A locked keychain must stop the release')
                self.assertNotIn('SECRET', str(error.exception))
                self.assertTrue(error.exception.__suppress_context__)
            with patch.object(release_signing, 'command') as command, \
                 release_signing.release_keychain({'GLYVOX_SIGNING_CONFIG': str(root / 'missing.json')}):
                command.assert_not_called()

    def test_releases_are_signed_with_developer_id_and_debug_builds_are_not(self):
        policy, development = release_signing.POLICY, release_signing.DEVELOPMENT
        self.assertIn('field.1.2.840.113635.100.6.1.13', policy['designatedRequirement'])
        self.assertIn(f'certificate leaf[subject.OU] = "{policy["teamID"]}"', policy['designatedRequirement'])
        # Each build names its own certificate's team; they are different accounts.
        for identity in (policy, development):
            self.assertIn(f"DEVELOPMENT_TEAM={identity['teamID']}",
                          release_signing.build_settings(identity['certificateSHA1'], identity))
        self.assertNotEqual(policy['certificateSHA1'], development['certificateSHA1'])
        source = Path(release.__file__).read_text()
        self.assertIn('debug_build = [*common, *signing_settings(development, DEVELOPMENT)]', source)
        self.assertIn('debug_build + ["-configuration", "Debug", "test"', source)
        self.assertNotIn('not notarized', source)

    def test_manifest_requires_notarization_from_its_first_release(self):
        insertion = {'status': 'unverified', 'commit': 'a' * 40, 'reason': 'Fixture.',
                     'releasePolicy': 'report-unverified-after-release'}
        def manifest(version, **extra):
            digest = 'b' * 64
            return self.manifest() | {'version': version, 'tag': f'v{version}-build.3', 'liveInsertion': insertion,
                'sha256': {f'Glyvox-{version}-3-arm64.dmg': digest, 'Glyvox.dmg': digest,
                           'appcast.xml': 'c' * 64}} | extra
        submission = '12345678-1234-1234-1234-123456789abc'
        for value, valid in ((None, False), ({}, False), ({'app': submission}, False),
                             ({'app': submission, 'dmg': 'Accepted'}, False),
                             ({'app': submission, 'dmg': submission}, True)):
            with self.subTest(notarization=value):
                candidate = manifest('0.28.1', notarization=value)
                if valid:
                    release.validate_manifest(candidate, 'a' * 40, candidate['tag'])
                else:
                    with self.assertRaisesRegex(RuntimeError, 'notarization'):
                        release.validate_manifest(candidate, 'a' * 40, candidate['tag'])
        earlier = manifest('0.28.0')
        release.validate_manifest(earlier, 'a' * 40, earlier['tag'])

    def test_every_nested_program_is_signed_before_what_contains_it(self):
        plist = __import__('plistlib').dumps
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory).resolve() / 'Fixture.app'
            version = app / 'Contents/Frameworks/Sparkle.framework/Versions/B'
            service = version / 'XPCServices/Installer.xpc'
            tool = app / 'Contents/Helpers/glyvox'
            programs = {app / 'Contents/MacOS/fixture': app / 'Contents/Info.plist', tool: None,
                        version / 'Sparkle': version / 'Resources/Info.plist',
                        service / 'Contents/MacOS/Installer': service / 'Contents/Info.plist',
                        version / 'Autoupdate': None, app / 'Contents/Frameworks/libFixture.dylib': None}
            for program, info in programs.items():
                program.parent.mkdir(parents=True, exist_ok=True)
                program.write_bytes(bytes.fromhex('cffaedfe'))
                if info:
                    info.parent.mkdir(parents=True, exist_ok=True)
                    info.write_bytes(plist({'CFBundleExecutable': program.name}))
            (app / 'Contents/Resources').mkdir()
            (app / 'Contents/Resources/data.bin').write_bytes(b'not code')
            framework = app / 'Contents/Frameworks/Sparkle.framework'
            (framework / 'Versions/Current').symlink_to('B')
            for name in ('Sparkle', 'Autoupdate', 'Resources'):
                (framework / name).symlink_to(f'Versions/Current/{name}')
            with patch.object(notarization, 'command') as command:
                notarization.sign_app(app, 'IDENTITY')
            signed = [call.args[-1] for call in command.call_args_list]
            self.assertEqual(signed[-1], app)
            self.assertEqual(set(signed), {app, tool, framework, service, version / 'Autoupdate',
                                           app / 'Contents/Frameworks/libFixture.dylib'})
            for inner in (service, version / 'Autoupdate'):
                self.assertLess(signed.index(inner), signed.index(framework))
            for call in command.call_args_list:
                self.assertIn('--timestamp', call.args)
                self.assertIn('runtime', call.args)
                # Xcode's application identifier must not survive on the standalone command.
                keep = 'identifier' if call.args[-1] == tool else 'identifier,entitlements'
                self.assertIn(f'--preserve-metadata={keep}', call.args)

    def test_bundled_command_must_run_for_this_app_without_entitlements(self):
        dumps = __import__('plistlib').dumps
        info = {'CFBundleShortVersionString': '0.33.0', 'CFBundleVersion': '9', 'CFBundleIdentifier': 'com.ixchen.glyvox'}
        good = {'version': '0.33.0', 'build': '9', 'bundleID': 'com.ixchen.glyvox'}
        with tempfile.TemporaryDirectory() as directory:
            app = Path(directory).resolve() / 'Glyvox.app'
            tool, skill = app / 'Contents/Helpers/glyvox', app / 'Contents/Resources/skills/glyvox/SKILL.md'

            def check(reply=good, entitlements=b''):
                def command(*args):
                    if args[0] == 'codesign':
                        return subprocess.CompletedProcess(args, 0, stdout=entitlements)
                    self.assertEqual(args, (tool, 'version', '--json'))
                    return subprocess.CompletedProcess(args, 0, stdout=json.dumps({'data': reply}).encode())
                with patch.object(notarization, 'command', side_effect=command):
                    notarization.inspect_command(app)

            tool.parent.mkdir(parents=True)
            (app / 'Contents/Info.plist').write_bytes(dumps(info))
            with self.assertRaisesRegex(RuntimeError, 'no command-line tool'):
                check()
            tool.write_bytes(b'')
            tool.chmod(0o755)
            with self.assertRaisesRegex(RuntimeError, 'no agent skill'):
                check()
            skill.parent.mkdir(parents=True)
            skill.write_text('skill')
            check()
            check(entitlements=dumps({}))
            with self.assertRaisesRegex(RuntimeError, 'entitlements'):
                check(entitlements=dumps({'com.apple.security.device.audio-input': True}))
            with self.assertRaisesRegex(RuntimeError, 'another app'):
                check(reply=good | {'build': '8'})

    def test_code_without_developer_id_team_or_timestamp_is_refused(self):
        good = 'Authority=Developer ID Application: X (TEAM)\nTimestamp=Dec 19, 2026\nTeamIdentifier=TEAM\n'
        notarization.validate_code_signature(good, 'TEAM')
        for bad, reason in ((good.replace('Developer ID Application', 'Apple Development'), 'Developer ID'),
                            (good.replace('=TEAM', '=OTHER'), 'another team'),
                            (good.replace('Timestamp', 'Signed Time'), 'timestamp')):
            with self.subTest(reason=reason), self.assertRaisesRegex(RuntimeError, reason):
                notarization.validate_code_signature(bad, 'TEAM')

    def test_notarization_failures_never_expose_the_account(self):
        login = ['--key', '/secret/key.p8', '--key-id', 'KEYID', '--issuer', 'ISSUER']
        failed = subprocess.CompletedProcess([], 1, stdout='', stderr='bad ISSUER KEYID /secret/key.p8')
        with patch.object(notarization.subprocess, 'run', return_value=failed), \
             self.assertRaises(RuntimeError) as error:
            notarization.notarytool('history', login=login)
        for value in login[1::2]:
            self.assertNotIn(value, str(error.exception))
        with tempfile.TemporaryDirectory() as directory, self.assertRaisesRegex(RuntimeError, 'KEY_ID'):
            notarization.credentials({'GLYVOX_NOTARY_CONFIG': str(Path(directory) / 'missing.json')})

    def test_rejected_notarization_is_never_stapled(self):
        answers = iter(['{"id": "one"}', '{"id": "one", "status": "Invalid"}', 'why it failed'])
        with patch.object(notarization, 'credentials', return_value=[]), \
             patch.object(notarization, 'notarytool', side_effect=lambda *a, **k: next(answers)), \
             patch.object(notarization, 'command') as command, \
             self.assertRaisesRegex(RuntimeError, 'why it failed'):
            notarization.notarize(Path('Fixture.dmg'))
        command.assert_not_called()

    def test_waiting_survives_slow_answers_and_lost_connections(self):
        answers = ['{"status": "In Progress"}', RuntimeError('offline'), '{"status": "Accepted"}']
        with patch.object(notarization, 'notarytool', side_effect=answers):
            self.assertEqual(notarization.wait('one', [], sleep=lambda _: None)['status'], 'Accepted')
        with patch.object(notarization, 'notarytool', return_value='{"status": "In Progress"}'), \
             self.assertRaisesRegex(RuntimeError, 'has not answered'):
            notarization.wait('one', [], clock=iter([0, 1, 24 * 3600]).__next__, sleep=lambda _: None)

    def test_the_stapled_dmg_is_what_the_feed_signs(self):
        source = Path(__file__).with_name('package-update.py').read_text()
        steps = ['notarize(app)', 'build-dmg.py', '"--timestamp", archive', 'notarize(archive)',
                 'verify-public-distribution.py', 'generate_appcast", "--account']
        positions = [source.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))

    def test_hardened_runtime_is_required_even_with_certificate_signature(self):
        for flags in ["", "CodeDirectory flags=0x0(none)", "CodeDirectory flags=0x2(adhoc)"]:
            with self.assertRaisesRegex(RuntimeError, "Hardened Runtime"):
                release_signing.validate_runtime(flags)
        release_signing.validate_runtime("CodeDirectory flags=0x10000(runtime)")

    def test_ad_hoc_signature_is_rejected_before_packaging(self):
        with patch.object(release_signing, 'command') as command:
            command.return_value.stderr = b'Signature=adhoc\nTeamIdentifier=not set\n'
            with self.assertRaisesRegex(RuntimeError, 'ad-hoc release'):
                release_signing.inspect_app(Path('fixture.app'))

    def test_release_builds_pin_the_identity_over_local_signing(self):
        settings = release_signing.build_settings(release_signing.POLICY['certificateSHA1'])
        self.assertIn(f"DEVELOPMENT_TEAM={release_signing.POLICY['teamID']}", settings)
        self.assertIn(f"CODE_SIGN_IDENTITY={release_signing.POLICY['certificateSHA1']}", settings)
        self.assertIn('CODE_SIGN_STYLE=Manual', settings)
        self.assertIn('ENABLE_HARDENED_RUNTIME=YES', settings)
        self.assertNotIn('CODE_SIGN_IDENTITY=-', settings)
        source = Path(release.__file__).read_text()
        self.assertIn('release_build = [*common, *signing_settings(identity), OFFICIAL_DISTRIBUTION]', source)
        self.assertNotIn('Local.xcconfig', source)

    def test_committed_signing_config_defaults_to_ad_hoc_and_ignores_local_team(self):
        root = Path(release.__file__).resolve().parents[1]
        config = (root / 'Config/Signing.xcconfig').read_text()
        self.assertIn('CODE_SIGN_IDENTITY = -', config)
        self.assertRegex(config, r'(?m)^DEVELOPMENT_TEAM =\s*$')
        self.assertIn('#include? "Local.xcconfig"', config)
        self.assertIn('/Config/Local.xcconfig', (root / '.gitignore').read_text())
        project = (root / 'project.yml').read_text()
        self.assertNotIn('DEVELOPMENT_TEAM', project)
        # A project-level setting would override the xcconfig and turn Hardened
        # Runtime on for team-less ad-hoc builds, whose frameworks dyld then refuses.
        self.assertNotIn('ENABLE_HARDENED_RUNTIME', project)

    def test_hardened_runtime_follows_the_signing_team(self):
        root = Path(release.__file__).resolve().parents[1]
        config = (root / 'Config/Signing.xcconfig').read_text()
        self.assertIn('GLYVOX_HARDENED_RUNTIME_ADHOC = NO', config)
        self.assertIn('ENABLE_HARDENED_RUNTIME = $(GLYVOX_HARDENED_RUNTIME_$(DEVELOPMENT_TEAM:default=ADHOC)'
                      ':default=YES)', config)
        self.assertLess(config.index('ENABLE_HARDENED_RUNTIME ='), config.index('#include? "Local.xcconfig"'))
        for local in ((root / 'Config/Local.xcconfig.example').read_text(),
                      local_signing.local_config(release_signing.POLICY['teamID'])):
            self.assertRegex(local, r'(?m)^ENABLE_HARDENED_RUNTIME = YES$')
        self.assertIn('ENABLE_HARDENED_RUNTIME=YES', release_signing.build_settings('0' * 40))
        self.assertTrue((root / 'scripts/verify-adhoc-launch.py').is_file())

    def test_local_signing_uses_pinned_team_only_when_its_certificate_is_installed(self):
        policy = release_signing.DEVELOPMENT
        for listed, expected in ((policy['certificateSHA1'], 'pinned'), ('0' * 40, 'ad-hoc')):
            with self.subTest(expected=expected), tempfile.TemporaryDirectory() as temporary:
                root = Path(temporary)
                (root / 'scripts').mkdir()
                (root / 'scripts/development-signing.json').write_text(json.dumps(policy))
                result = subprocess.CompletedProcess([], 0, stdout=f'  1) {listed} "Apple Development: x"\n')
                state = local_signing.ensure_local_config(root, run=lambda *a, **k: result,
                                                          log=lambda _: None, environ={})
                self.assertEqual(state, expected)
                local = root / 'Config/Local.xcconfig'
                if expected == 'pinned':
                    self.assertIn(f"DEVELOPMENT_TEAM = {policy['teamID']}", local.read_text())
                    local.write_text('DEVELOPMENT_TEAM = OTHER\n')
                    self.assertEqual(local_signing.ensure_local_config(root, run=lambda *a, **k: result,
                                                                       log=lambda _: None, environ={}), 'existing')
                    self.assertEqual(local.read_text(), 'DEVELOPMENT_TEAM = OTHER\n')
                    local.unlink()
                    self.assertEqual(local_signing.ensure_local_config(
                        root, run=lambda *a, **k: result, log=lambda _: None,
                        environ={'GLYVOX_LOCAL_SIGNING': 'ad-hoc'}), 'ad-hoc')
                self.assertFalse(local.exists())

    def fake_xcodegen(self, root, version='2.46.0'):
        """A disposable XcodeGen tree whose binary prints the given version."""
        tree = root / 'xcodegen'
        (tree / 'bin').mkdir(parents=True)
        (tree / 'share/xcodegen/SettingPresets').mkdir(parents=True)
        (tree / 'share/xcodegen/SettingPresets/base.yml').write_text('fixture: true\n')
        binary = tree / 'bin/xcodegen'
        binary.write_text(f'#!/bin/sh\necho "Version: {version}"\n')
        binary.chmod(0o755)
        return binary

    def test_xcodegen_rejects_installed_copies_that_are_not_the_pinned_tree(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            pinned = self.fake_xcodegen(root / 'repo/dist/tools')
            other = self.fake_xcodegen(root / 'homebrew')
            (other.parents[1] / 'INSTALL_RECEIPT.json').write_text('{}')
            digest = release.xcodegen_tree_digest(pinned.parents[1])
            with patch.object(release, 'ROOT', root / 'repo'), \
                    patch.object(release, 'XCODEGEN_TREE_SHA256', digest), \
                    patch.object(release.shutil, 'which', return_value=str(other)), \
                    patch.object(release, 'run') as run:
                self.assertEqual(release.xcodegen(), pinned)
                run.assert_not_called()
            with patch.object(release, 'ROOT', root / 'repo'), \
                    patch.object(release, 'XCODEGEN_TREE_SHA256', digest), \
                    patch.object(release.shutil, 'which', return_value=str(pinned)):
                self.assertEqual(release.xcodegen(), pinned)
            # A pinned tree whose binary was swapped, or that reports another version, is refused.
            pinned.write_text('#!/bin/sh\necho "Version: 2.46.0"\n# tampered\n')
            with patch.object(release, 'ROOT', root / 'repo'), \
                    patch.object(release, 'XCODEGEN_TREE_SHA256', digest), \
                    patch.object(release.shutil, 'which', return_value=None):
                with self.assertRaisesRegex(RuntimeError, 'not the pinned XcodeGen'):
                    release.xcodegen()
            wrong = self.fake_xcodegen(root / 'wrong-version', version='2.45.0')
            with patch.object(release, 'XCODEGEN_TREE_SHA256', release.xcodegen_tree_digest(wrong.parents[1])):
                self.assertFalse(release.pinned_xcodegen(wrong))

    def test_xcodegen_download_requires_archive_checksum_and_tree_digest(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)

            def fake_run(*args, **kwargs):
                if args[0] == 'curl':
                    Path(args[args.index('--output') + 1]).write_bytes(b'not the release archive')
                elif args[0] == 'ditto':
                    self.fake_xcodegen(Path(args[-1]), version='9.9.9')

            with patch.object(release, 'ROOT', root), \
                    patch.object(release.shutil, 'which', return_value=None), \
                    patch.object(release, 'run', side_effect=fake_run) as run:
                with self.assertRaisesRegex(RuntimeError, 'checksum mismatch'):
                    release.xcodegen()
                curl = run.call_args_list[0].args
                self.assertIn('=https', curl)
                self.assertEqual(curl[-1], release.XCODEGEN_URL)
            archive = root / f'dist/tools/xcodegen-{release.XCODEGEN_VERSION}.zip'
            with patch.object(release, 'ROOT', root), \
                    patch.object(release, 'XCODEGEN_SHA256', release.sha256(archive)), \
                    patch.object(release.shutil, 'which', return_value=None), \
                    patch.object(release, 'run', side_effect=fake_run):
                with self.assertRaisesRegex(RuntimeError, 'tree digest or version'):
                    release.xcodegen()

    def test_xcodegen_pin_matches_ci(self):
        workflow = (Path(release.__file__).resolve().parents[1] / '.github/workflows/ci.yml').read_text()
        self.assertIn(release.XCODEGEN_URL, workflow)
        self.assertIn('release.pinned_xcodegen', workflow)
        self.assertIn(f'xcodegen-{release.XCODEGEN_VERSION}', workflow)

    def test_adhoc_negative_control_follows_measured_library_validation(self):
        self.assertEqual(adhoc.negative_control_decision('enforced', launched=False), 'refused')
        self.assertEqual(adhoc.negative_control_decision('not-enforced', launched=True), 'not-applicable')
        with self.assertRaisesRegex(RuntimeError, 'unexpectedly launched'):
            adhoc.negative_control_decision('enforced', launched=True)
        with self.assertRaisesRegex(RuntimeError, 'disagrees'):
            adhoc.negative_control_decision('not-enforced', launched=False)

    def test_library_validation_probe_classifies_dyld_outcomes(self):
        refusal = ("dyld[1]: Library not loaded: @rpath/libprobe.dylib ... mapping process and mapped "
                   "file (non-platform) have different Team IDs")
        cases = [((0, ''), (0, ''), 'not-enforced'), ((0, ''), (134, refusal), 'enforced'),
                 ((0, ''), (1, 'segmentation fault'), None), ((1, 'broken'), (0, ''), None)]
        for control, probe, expected in cases:
            def fake_run(command, **kwargs):
                name = Path(command[0]).name
                if name in ('control', 'probe'):
                    code, output = control if name == 'control' else probe
                    return subprocess.CompletedProcess(command, code, stdout='', stderr=output)
                return subprocess.CompletedProcess(command, 0, stdout='', stderr='')
            with self.subTest(control=control, probe=probe), tempfile.TemporaryDirectory() as temporary, \
                    patch.object(adhoc.subprocess, 'run', side_effect=fake_run):
                if expected is None:
                    with self.assertRaises(RuntimeError):
                        adhoc.library_validation_probe(Path(temporary) / 'probe')
                else:
                    self.assertEqual(adhoc.library_validation_probe(Path(temporary) / 'probe')[0], expected)

    @mac_only
    @unittest.skipUnless(shutil.which('xcrun') and shutil.which('codesign'), 'needs the Xcode toolchain')
    def test_library_validation_probe_runs_on_this_host(self):
        with tempfile.TemporaryDirectory() as temporary:
            status, outcomes = adhoc.library_validation_probe(Path(temporary) / 'probe')
        self.assertIn(status, ('enforced', 'not-enforced'))
        self.assertEqual(outcomes['control']['exit'], 0)

    def test_optional_insertion_matrix_feeds_the_gate_directory_and_records_a_summary(self):
        with tempfile.TemporaryDirectory() as temporary:
            output = Path(temporary)
            calls = []

            def fake_run(command, **kwargs):
                calls.append([str(part) for part in command])
                evidence = Path(command[command.index('--output') + 1])
                evidence.mkdir(parents=True)
                (evidence / 'matrix.json').write_text(json.dumps({'status': 'unverified', 'accessibilityTrusted': False,
                    'cases': [{'target': 'TextEdit', 'bundleID': 'com.apple.TextEdit', 'method': method,
                               'expectation': 'confirmed', 'status': 'unverified', 'reason': reason,
                               'token': 'not recorded'}
                              for method, reason in (('auto', 'no access'),
                                                     ('paste', 'cannot open ' + ReproducibleTests.HOME))]}))
                return subprocess.CompletedProcess(command, 2)

            with patch.object(release.subprocess, 'run', side_effect=fake_run):
                summary = release.insertion_matrix(Path('/source'), output, Path('/Debug.app'), 'a' * 40)
            self.assertEqual(calls[0][calls[0].index('--gate-reports') + 1], str(output / 'insertion-e2e'))
            self.assertEqual(calls[0][calls[0].index('--launch') + 1], 'direct')
            self.assertNotIn('Ghostty', calls[0][calls[0].index('--targets') + 1])
            self.assertEqual(summary['status'], 'unverified')
            self.assertEqual(summary['commit'], 'a' * 40)
            self.assertNotIn('token', summary['cases'][0])
            # The summary is published in release.json, so it names no folder on this Mac.
            self.assertFalse(Path(summary['evidence']).is_absolute())
            self.assertTrue((output / summary['evidence'] / 'matrix.json').is_file())
            self.assertEqual(reproducible.problems(json.dumps(summary).encode()), [])
            self.assertEqual(summary['cases'][0]['reason'], 'no access')
            self.assertIn('see the evidence', summary['cases'][1]['reason'])
            with patch.object(release.subprocess, 'run', return_value=subprocess.CompletedProcess([], 1)):
                self.assertEqual(release.insertion_matrix(Path('/source'), output, Path('/Debug.app'), 'a' * 40)['status'],
                                 'failed')

    def test_bundled_acknowledgements_match_resolved_inputs(self):
        self.assertTrue(acknowledgements.check_inputs(Path(release.__file__).resolve().parents[1]))


class AppcastCacheTests(PortableTestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.cache = Path(folder.name)
        self.count = 0

    def entry(self, identifier, build, age=7200, name=None, app='glyvox.app'):
        self.count += 1
        entry = self.cache / (name or f'{self.count:064x}')
        (entry / app / 'Contents').mkdir(parents=True)
        (entry / app / 'Contents/Info.plist').write_bytes(
            plistlib.dumps({'CFBundleIdentifier': identifier, 'CFBundleVersion': build}))
        os.utime(entry, (1_000_000 - age,) * 2)
        return entry

    def test_only_old_glyvox_builds_and_finished_tests_go(self):
        builds = [self.entry('com.ixchen.glyvox', str(build)) for build in (99, 1001, 1000, 1002)]
        rebuilt = self.entry('com.ixchen.glyvox', '1002')
        test = 'com.ixchen.glyvox.updater-test.' + 'a' * 32
        finished, running = self.entry(test, '2'), self.entry(test, '2', age=60)
        others = [self.entry('com.example.t', '1'), self.entry('com.ixchen.glyvoxother', '1'),
                  self.entry('com.ixchen.glyvox.future', '1'), self.entry('com.ixchen.glyvox', '1', name='notes'),
                  self.entry('com.ixchen.glyvox', 'unreadable')]
        two = self.entry('com.ixchen.glyvox', '1')
        (two / 'other.app').mkdir()
        outside = self.cache / 'outside'
        outside.mkdir()
        (self.cache / ('f' * 64)).symlink_to(outside)
        self.assertEqual(appcast_cache.prune(self.cache, now=1_000_000), 2)
        self.assertFalse(builds[0].exists() or finished.exists())
        for kept in [*builds[1:], rebuilt, running, *others, two, outside]:
            self.assertTrue(kept.exists(), kept)

    def test_a_missing_cache_or_a_failed_removal_never_stops_a_release(self):
        self.assertEqual(appcast_cache.prune(self.cache / 'missing'), 0)
        for build in range(1, 6):
            self.entry('com.ixchen.glyvox', str(build))
        with patch.object(appcast_cache.shutil, 'rmtree', side_effect=PermissionError(1, 'Not permitted')), \
             contextlib.redirect_stdout(io.StringIO()) as printed:
            self.assertEqual(appcast_cache.prune(self.cache), 0)
        self.assertIn('Not permitted', printed.getvalue())

    def test_packaging_clears_the_cache_only_after_the_feed_is_verified(self):
        source = Path(__file__).with_name('package-update.py').read_text()
        self.assertGreater(source.index('    prune()'), source.rindex('"--verify", feed_path'))


class NoTelemetryTests(PortableTestCase):
    ROOT = Path(__file__).resolve().parents[1]

    def test_no_build_embeds_or_links_usage_analytics(self):
        project = (self.ROOT / 'project.yml').read_text()
        for removed in ('TELEMETRY', 'Telemetry', 'PostHog', 'phc_'):
            self.assertNotIn(removed, project)
        self.assertNotIn('posthog', (self.ROOT / 'Package.resolved').read_text())
        self.assertNotIn('telemetry', (self.ROOT / 'scripts/release.py').read_text())


class ConnectionTests(PortableTestCase):
    ROOT = Path(__file__).resolve().parents[1]

    def test_no_connection_keeps_cookies(self):
        # AD-361: the shared session keeps cookies and a cache on disk between launches.
        users = [str(path.relative_to(self.ROOT)) for folder in ('Sources', 'Packages', 'apps/ios')
                 for path in (self.ROOT / folder).rglob('*.swift')
                 if not re.search(r'/(?:\.build|Tests)/', str(path.relative_to(self.ROOT)))
                 and re.search(r'URLSession(?:\?)?(?: = )?\.shared\b', path.read_text())]
        self.assertEqual(users, [], 'Use ProviderTransport, or a session of its own')


class PublicLogTests(PortableTestCase):
    """AD-361: people paste their log into public reports, so its public parts name nobody."""
    ROOT = Path(__file__).resolve().parents[1]
    # Debug self-tests are not in any release and need the name of the microphone under test.
    SKIPPED = ('Sources/App/Debug/', '/Tests/', '/.build/')
    # Text of an error, names of devices, apps, profiles and people, paths, keys and addresses.
    PRIVATE = re.compile(
        r'localizedDescription|FailureText|NSUserName|NSHomeDirectory|userInfo'
        r'|String\((?:describing|reflecting): *(?:\w+\.)?(?:error|reason|cause|failure|underlying)\b'
        r'|\.(?:name|displayName|localizedName|title|uid|path|host|absoluteString|engine|text|transcript)\b(?!\()'
        r'|(?i:executable|bundle_?id\w*|bundleURL|baseURL|endpoint|engineLabel|engineID|warmKey)|\b[kK]ey\b'
        r'|^\s*(?:error|url|file|folder|directory|path)\b(?!\.(?:domain|code)\b)', re.M)
    # These take such a value and give back what may be said about it.
    SAFE = re.compile(r'LogText\.(?:code|engine)\(|AppFamily\.classify\(|Self\.drawsOwnText\(|String\(describing: type\(of: ')

    @classmethod
    def public_values(cls, source):
        """Every value a log message marks as public, on one line or several."""
        for mark in re.finditer(r'privacy:\s*\.public\b', source):
            depth, start = 1, mark.start()
            while start > 0 and depth:
                start -= 1
                depth += {')': 1, '(': -1}.get(source[start], 0)
            yield source[start + 1:mark.start()].strip().rstrip(',')

    @classmethod
    def wrong(cls, source):
        return [value for value in cls.public_values(source) if not cls.SAFE.match(value) and cls.PRIVATE.search(value)]

    def test_public_log_values_name_no_device_file_or_person(self):
        found, checked = [], 0
        for folder in ('Sources', 'Packages', 'apps/ios'):
            for path in sorted((self.ROOT / folder).rglob('*.swift')):
                name = str(path.relative_to(self.ROOT))
                if any(part in f'/{name}' if part.startswith('/') else name.startswith(part) for part in self.SKIPPED):
                    continue
                source = path.read_text()
                checked += len(list(self.public_values(source)))
                found += [f'{name}: {value}' for value in self.wrong(source)]
                # These write everything in the open.
                found += [f'{name}: {call}' for call in re.findall(r'\b(?:NSLog|os_log)\(', source)]
        self.assertEqual(found, [], 'Use LogText, device.logText or privacy: .private')
        self.assertGreater(checked, 50, 'The check no longer finds the log messages')

    def test_the_check_refuses_what_the_log_once_said(self):
        for value in ('device.name', 'error.localizedDescription', 'reason.localizedDescription', 'String(describing: error)',
                      'key', 'self.session?.key ?? "none"', 'target.bundleID ?? "?"', 'executable', 'refiner.executable',
                      'snapshot.profile.name', 'folder.path', 'device.uid', 'llmConfig.engineLabel', 'snapshot.asr.engineID',
                      'result.engine', 'error', 'String(describing: failure.error)', 'url', 'config.baseURL'):
            self.assertEqual(self.wrong(f'log.error("x=\\({value}, privacy: .public) y=\\(count)")'), [value])
        self.assertEqual(self.wrong('log.notice("""\n  app=\\(target.bundleID ?? "?",\n  privacy: .public) \\\n  """)'), ['target.bundleID ?? "?"'])
        for value in ('LogText.code(error)', 'device.logText', 'pending.label', 'LogText.engine(result.engine)', 'level.description',
                      'String(describing: type(of: error))', 'hotkey.displayString', 'error.domain', 'copy.provider.rawValue',
                      'AppFamily.classify(bundleID: target.bundleID).rawValue', 'Self.reason(error)'):
            self.assertEqual(self.wrong(f'log.error("x=\\({value}, privacy: .public)")'), [])
        self.assertEqual(self.wrong('log.error("name=\\(device.name, privacy: .private) id=\\(device.id)")'), [])


class AccessibilityAccessTests(PortableTestCase):
    ROOT = Path(__file__).resolve().parents[1]

    def test_one_place_asks_macos_for_accessibility_access(self):
        # AXIsProcessTrusted() says yes when only some apps are allowed (macOS 27.3).
        callers = [str(path.relative_to(self.ROOT)) for folder in ('Sources', 'Packages')
                   for path in (self.ROOT / folder).rglob('*.swift')
                   if '/.build/' not in str(path) and 'AXIsProcessTrusted' in path.read_text()]
        self.assertEqual(callers, ['Packages/GlyvoxCore/Sources/GlyvoxCore/Settings/AccessibilityAccess.swift'])


class OutputMutingTests(PortableTestCase):
    """AD-457: only the app that a person uses may mute this Mac."""
    ROOT = Path(__file__).resolve().parents[1]
    HOME = 'Packages/GlyvoxCore/Sources/GlyvoxCore/Audio/OutputHardware.swift'
    APP = 'Sources/App/App/AppContainer.swift'

    def files(self, *texts):
        return {str(path.relative_to(self.ROOT)) for folder in ('Sources', 'Packages', 'Tests', 'apps/ios', 'scripts')
                for path in (self.ROOT / folder).rglob('*.swift')
                if '/.build/' not in str(path) and any(text in path.read_text() for text in texts)}

    def test_one_file_mutes_and_nothing_sets_a_volume(self):
        self.assertEqual(self.files('kAudioDevicePropertyMute'), {self.HOME})
        code = (self.ROOT / self.HOME).read_text()
        self.assertEqual(code.count('AudioObjectSetPropertyData('), 1)
        self.assertIn('var address = mute\n', code.split('static func setMuted')[1].split('AudioObjectSetPropertyData(')[0])

    def test_tests_and_isolated_data_never_reach_a_real_output(self):
        self.assertEqual(self.files('OutputSystem.live', 'OutputMuter(system: .live'), set())
        self.assertIn('OutputMuter(system: isolatedData ? fixtureOutputs : .live,', (self.ROOT / self.APP).read_text())
        makers = {name for name in self.files('OutputMuter(') if 'Tests/' not in name}
        self.assertEqual(makers, {self.APP})


class ChineseOutputTests(PortableTestCase):
    ROOT = Path(__file__).resolve().parents[1]
    # These compare two texts, which `convert` changes alike. Text for a person goes through `written` (AD-404).
    COMPARING = {'AppleIntelligenceRefiner.swift', 'ChineseTextOutput.swift', 'RefinementAnswers.swift', 'RefinementExamples.swift', 'RefinementOmission.swift',
                 'RefinementReasoning.swift', 'RefinementSpokenForms.swift', 'ReviewMarks.swift', 'SubtitleTimeline.swift'}

    def test_text_for_a_person_is_never_converted_a_second_time(self):
        callers = {path.name for folder in ('Sources', 'Packages', 'apps/ios') for path in (self.ROOT / folder).rglob('*.swift')
                   if '/.build/' not in str(path) and 'Tests/' not in str(path) and 'ChineseScriptConverter.convert(' in path.read_text()}
        self.assertEqual(callers, self.COMPARING)


class TypedServerTests(PortableTestCase):
    """AD-467: much of the app contacts the server in the settings as soon as they change."""
    ROOT = Path(__file__).resolve().parents[1]
    WRITES = re.compile(r'\b(?:TextField|SecureField|TextEditor)\((?:(?!\btext:).)*?\btext:\s*'
                        r'(?:\$(?:\w+\.)*settings\.|Binding\((?:(?!\)\)).)*?\bset:\s*\{\s*(?:\w+\.)*settings\.)', re.S)

    def test_no_field_changes_the_settings_letter_by_letter(self):
        for field in ('TextField("Base URL", text: $settings.llm.baseURL)',
                      'TextField("Base URL", text: Binding(get: { settings.asr.baseURL }, set: { settings.asr.changeServer(to: $0) }))'):
            self.assertRegex(field, self.WRITES)
        found = {path.name for path in (self.ROOT / 'Sources/App').rglob('*.swift') if self.WRITES.search(path.read_text())}
        self.assertEqual(found, set(), 'Use ServerTextField, or keep the text in Navigation.drafts until typing ends')


class DisposableSettingsTests(PortableTestCase):
    """AD-302: a named UserDefaults suite leaves a file in ~/Library/Preferences for good."""
    ROOT = Path(__file__).resolve().parents[1]
    # The only places that may open settings by name, with the argument each passes: an absolute path in
    # a folder that is deleted, or settings the app really shares. Tests use TestScratch.defaults, the
    # iPhone app's PhoneScratch.defaults and Debug tools DebugScratch.defaults.
    ALLOWED = {
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/TestScratch.swift': ('file.path',),
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/MemoryDefaults.swift': ('unwritten',),
        'Sources/App/Debug/DebugScratch.swift': ('file.path',),
        'Sources/App/Debug/LocalE2E.swift': ('ControlTarget.isolatedPreferences(directory.path)',),
        'Sources/App/Views/OnboardingSteps.swift': ('"com.apple.HIToolbox"',),
        'apps/ios/Shared/AppGroup.swift': ('identifier',),
        'scripts/verify-app-icons.swift': ('folder.appendingPathComponent("preferences").path',),
    }
    # What any test may pass: a path inside the scratch folder it removes.
    IN_TESTS = {'folder.appendingPathComponent("preferences").path', 'target.preferences'}
    # AD-356: macOS writes these settings again after every change. Only what is about the file itself,
    # or about how macOS clears settings, may use them; every other test keeps its settings in memory.
    ON_DISK = {
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/AppSettingsTests.swift',            # Reset clears the pinned models
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/DataCleanupTests.swift',            # what Reset leaves in the domain
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/PreferenceResetTests.swift',        # a file that cannot be written
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/RefinementModelChoiceTests.swift',  # the first launch after Reset
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/SpeechModelChoiceTests.swift',      # the first launch after Reset
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/TestScratch.swift',
        'Packages/GlyvoxCore/Tests/GlyvoxCoreTests/TestScratchTests.swift',            # the file and where it goes
        'Tests/GlyvoxAppTests/CleanupSequenceWorld.swift',                             # Reset looks at the file (AD-346)
    }

    def test_settings_opened_by_name_stay_out_of_the_preferences_folder(self):
        found = {}
        for folder in ('Sources', 'Packages', 'Tests', 'apps/ios', 'scripts', 'eval'):
            for path in (self.ROOT / folder).rglob('*.swift'):
                if '/.build/' in str(path) or '/Vendor/' in str(path):
                    continue
                text = path.read_text()
                for start in re.finditer(r'\(\s*suiteName:\s*', text):
                    depth, end = 1, start.end()
                    while depth:
                        depth += {'(': 1, ')': -1}.get(text[end], 0)
                        end += 1
                    name, argument = path.relative_to(self.ROOT), text[start.end():end - 1].strip()
                    if 'Tests' not in name.parts or argument not in self.IN_TESTS:
                        found.setdefault(str(name), set()).add(argument)
        self.assertEqual(found, {name: set(arguments) for name, arguments in self.ALLOWED.items()},
                         'Use TestScratch.defaults or DebugScratch.defaults')

    def test_only_tests_about_the_file_keep_settings_on_disk(self):
        users = {str(path.relative_to(self.ROOT)) for folder in ('Packages', 'Tests') for path in (self.ROOT / folder).rglob('*.swift')
                 if '/.build/' not in str(path) and 'defaultsOnDisk(' in path.read_text()}
        self.assertEqual(users, self.ON_DISK, 'Use TestScratch.defaults, or list the file with its reason')

    def test_only_phone_tests_about_sharing_open_a_settings_file(self):
        # AD-382: the rest use PhoneScratch.defaults. These look for the cause of a state that stayed old.
        tests = self.ROOT / 'apps/ios/Tests'
        self.assertEqual({path.name for path in tests.rglob('*.swift') if 'UserDefaults(suiteName:' in path.read_text()},
                         {'BackgroundTimeTests.swift', 'KeyboardBridgeTests.swift', 'SharedSettingsTests.swift'},
                         'Use PhoneScratch.defaults')

    def test_every_test_has_a_clipboard_of_its_own(self):
        # AD-447: macOS names such a clipboard after the time, and two test processes got the same one.
        found = [str(path.relative_to(self.ROOT)) for folder in ('Packages', 'Tests') for path in (self.ROOT / folder).rglob('*.swift')
                 if '/.build/' not in str(path) and path.name != 'TestScratch.swift' and 'withUniqueName' in path.read_text()]
        self.assertEqual(found, [], 'Use TestScratch.clipboard()')

    def test_debug_tools_keep_their_files_where_they_are_removed(self):
        # AD-343: renders left more than a thousand folders of sample data.
        folder = self.ROOT / 'Sources/App/Debug'
        wrong = [path.name for path in folder.rglob('*.swift') if path.name != 'DebugScratch.swift'
                 and re.search(r'temporaryDirectory|NSTemporaryDirectory|mkdtemp', path.read_text())]
        self.assertEqual(wrong, [], 'Use DebugScratch.directory')

    def test_tests_reset_and_read_settings_under_the_name_they_opened(self):
        # The short name is another domain, in ~/Library/Preferences: resetting it writes a file there.
        wrong = []
        for folder in ('Packages/GlyvoxCore/Tests', 'Packages/GlyvoxControl/Tests', 'Tests', 'Sources/App/Debug', 'apps/ios/Tests'):
            for path in (self.ROOT / folder).rglob('*.swift'):
                for argument in re.findall(r'(?:domains: *\[|ersistentDomain\([^\n]*?forName: *)([^\n]*)', path.read_text()):
                    if not re.match(r'(?:TestScratch\.|DebugScratch\.)?domain\(|target\.preferences', argument):
                        wrong.append(f'{path.relative_to(self.ROOT)}: {argument}')
        self.assertEqual(wrong, [], 'Use TestScratch.domain or DebugScratch.domain')

    def test_cleanup_lists_by_default_and_deletes_only_known_test_names(self):
        tool = runpy.run_path(str(self.ROOT / 'scripts/clean-test-settings.py'))
        random, digest = '0F9B1C2D-1111-4222-8333-ABCDEF012345', 'ab' * 32
        ours = [f'glyvox.speed.{random}', f'airdraft.latency.{random}', f'glyvox-settings-fixture-{random}',
                f'airdraft.telemetry.onboarding.{random}.existing', f'OnboardingTests.{random}', f'glyvox.local-e2e.{digest}']
        others = ['com.ixchen.glyvox', 'com.ixchen.glyvox.debug', 'com.lightiichen.transcribar', 'glyvox', 'glyvox.speed',
                  f'com.ixchen.glyvox.updater-test.{digest[:32]}', f'com.ixchen.glyvox.speed.{random}', f'glyvox.unknown.{random}',
                  f'AppearanceTests-{random}', f'glyvox.speed.{random}.copy', 'glyvox.local-e2e.ui', 'com.apple.finder']
        with tempfile.TemporaryDirectory() as temporary:
            folder = Path(temporary)
            for name in ours + others:
                (folder / f'{name}.plist').write_bytes(plistlib.dumps({'key': 'value'}))
                os.utime(folder / f'{name}.plist', (0, 0))
            recent = folder / f'glyvox.speed.{random.replace("0F9B", "1F9B")}.plist'
            recent.write_bytes(plistlib.dumps({}))
            link = folder / f'glyvox.speed.{random.replace("0F9B", "2F9B")}.plist'
            link.symlink_to(folder / 'com.apple.finder.plist')
            everything = sorted(p.name for p in folder.iterdir())
            with contextlib.redirect_stdout(io.StringIO()) as output:
                tool['main'](['--folder', temporary, '--samples', '1'])
            self.assertEqual(sorted(p.name for p in folder.iterdir()), everything)
            self.assertIn(f'would remove {len(ours)} files', output.getvalue())
            with contextlib.redirect_stdout(io.StringIO()):
                tool['main'](['--folder', temporary, '--delete'])
            self.assertEqual({p.name for p in folder.iterdir()}, {f'{name}.plist' for name in others} | {recent.name, link.name})


class NativeCheckTests(PortableTestCase):
    """No native check may depend on someone remembering it (AD-314)."""
    ROOT = Path(__file__).resolve().parents[1]

    def setUp(self):
        self.checks = runpy.run_path(str(self.ROOT / "scripts/verify-native-checks.py"))
        self.automatic = (self.ROOT / "scripts/release.py").read_text() + (self.ROOT / ".github/workflows/ci.yml").read_text()

    def test_every_check_has_a_place_that_runs_it(self):
        run = {command[0] for group in ("FIXTURES", "APP_SCRIPTS") for command in self.checks[group].values()}
        found = {path.name for pattern in ("verify-*.py", "verify-*.swift", "test-*.py")
                 for path in (self.ROOT / "scripts").glob(pattern)}
        for name in sorted(found - run - set(self.checks["MANUAL"])):
            script = Path(name).with_suffix(".py").name  # A Python check compiles the Swift file of its own name.
            self.assertTrue(script in self.automatic or script in run,
                            f"Add {name} to scripts/verify-native-checks.py, release.py or CI")
        self.assertLessEqual(run | set(self.checks["MANUAL"]), found, "A listed check no longer exists")

    def test_every_page_check_in_the_app_is_listed(self):
        render = (self.ROOT / "Sources/App/Debug/DebugRender.swift").read_text()
        pages = set(re.findall(r'if pageName == "([^"]+)" \{\n +\w+\.run\(', render))
        self.assertGreater(len(pages), 5)
        self.assertLessEqual(pages, {page for page, _ in self.checks["PAGES"].values()})

    def test_checks_that_compile_sources_can_be_typechecked(self):
        listed = {command[0] for group in ("FIXTURES", "COMPILE_ONLY", "COMPILE_WITH_APP")
                  for command in self.checks[group].values()}
        runner = {"standalone_sources.py", "verify-native-checks.py", Path(__file__).name}
        compiling = {path.name for path in (self.ROOT / "scripts").glob("*.py")
                     if re.search(r"""["']swiftc["']|compile_fixture\(""", path.read_text())} - runner
        self.assertLessEqual(compiling, listed, "Compile it in verify-native-checks.py --typecheck too")
        # These two do no more than compile there, or are safe to run whole.
        direct = {name for name in compiling if "compile_fixture(" not in (self.ROOT / "scripts" / name).read_text()}
        self.assertEqual(direct, {"generate-cli-reference.py", "verify-keychain.py"},
                         "Compile fixtures through standalone_sources.compile_fixture")
        for files in self.checks["SWIFT"].values():
            for file in files:
                self.assertTrue((self.ROOT / "Sources/App/Views" / file).is_file(), file)

    def test_a_page_that_prints_a_failure_does_not_pass(self):
        self.assertTrue(self.checks["said_pass"]("PASS: search"))
        self.assertFalse(self.checks["said_pass"]("SETTINGS_SEARCH_OFFSCREEN_FAIL light"))
        self.assertFalse(self.checks["said_pass"](""))


class ReproducibleTests(PortableTestCase):
    ROOT = Path(__file__).resolve().parents[1]
    # Assembled so this file never contains what the check looks for.
    HOME = '/' + 'Users/someone/Library/x.cpp'
    OFFSET = '+' + '0900'

    def problems(self, text, **options):
        return reproducible.problems(text if isinstance(text, bytes) else text.encode(), **options)

    def test_build_folders_are_found_in_every_encoding(self):
        for text in (self.HOME, 'file://' + self.HOME, self.HOME.encode('utf-16-le'), b'\1' + self.HOME.encode('utf-16-be')):
            self.assertEqual(self.problems(text), ["a user's home folder"], text)
        self.assertEqual(self.problems('/' + 'Volumes/Work Disk/build/x.o'), ['a folder on an external volume'])
        self.assertEqual(self.problems('/private' + '/var/folders/ab/c1d2_3/T/x'), ["a user's temporary folder"])
        for text in ('/' + 'Users/runner/work/onnxruntime/x.cc', '/' + 'Users/Shared/x', '/' + 'Users/', '/src/a.cpp',
                     '/' + 'Volumes/Glyvox 2/x', '/' + 'Users/%@/Library'):
            self.assertEqual(self.problems(text), ["a user's home folder"] if '%@' in text else [], text)
        self.assertEqual(self.problems('/' + 'Volumes/Work Disk/x.o', source=True), [])

    def test_only_utc_dates_pass(self):
        for stamp in (f'Tue, 22 Dec 2026 04:48:01 {self.OFFSET}', '2026-12-22T04:48:01' + '-05:00',
                      '2026-12-22 04:48:01.25 ' + self.OFFSET, '2026:12:22 04:48:01' + '+05:30'):
            self.assertEqual(self.problems(stamp), ['a date with a UTC offset'], stamp)
        for stamp in ('Tue, 22 Dec 2026 04:48:01 +0000', '2026-12-22T04:48:01Z', '2026-12-22T04:48:01+00:00', '2026-12-22',
                      '2026-12-22 17:00-19:00 (360 runs)', '2026-12-22 17:29-19:47'):
            self.assertEqual(self.problems(stamp), [], stamp)
        self.assertEqual(self.problems('run in Area/City', zone=b'Area/City'), ["this Mac's time zone"])

    def test_names_and_link_targets_are_checked(self):
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary) / 'glyvox.app'
            root.mkdir()
            (root / 'plain.txt').write_text('fine')
            self.assertEqual(reproducible.check(root), [])
            (root / 'folder').mkdir()
            (root / 'alias').symlink_to(root / 'folder')
            self.assertTrue(all(problem.startswith('alias: ') for problem in reproducible.check(root)))
            self.assertEqual(reproducible.check(root, source=True), [])
            (root / 'link').symlink_to(self.HOME)
            self.assertIn("link: a user's home folder", reproducible.check(root))
            with self.assertRaisesRegex(RuntimeError, 'Nothing to check'):
                reproducible.check(root / 'missing')

    def test_python_caches_in_exported_sources_are_not_published(self):
        with tempfile.TemporaryDirectory() as temporary:
            cache = Path(temporary) / 'scripts/__pycache__'
            cache.mkdir(parents=True)
            (cache / 'release.cpython-312.pyc').write_text(self.HOME)
            self.assertEqual(reproducible.check(temporary, source=True), [])
            # A build must not ship one, and nothing else in the sources is skipped.
            self.assertEqual(len(reproducible.check(temporary)), 1)
            (cache.parent / 'release.py').write_text(self.HOME)
            self.assertEqual(reproducible.check(temporary, source=True), ["scripts/release.py: a user's home folder"])

    def test_public_sources_name_no_mac(self):
        self.assertEqual(reproducible.check(self.ROOT, source=True), [])

    def test_disk_image_header_reveals_local_time(self):
        def image(path, offset):
            header = bytes(1024) + b'H+' + bytes(14) + struct.pack('>4I', 10**9 + offset, 10**9, 0, 10**9)
            packed = zlib.compress(header.ljust(4096, b'\0'))
            blocks = bytes(200) + struct.pack('>I', 1) + struct.pack('>IIQQQQ', 0x80000005, 0, 0, 8, 0, len(packed))
            xml = plistlib.dumps({'resource-fork': {'blkx': [{'Name': 'volume', 'Data': blocks}]}})
            trailer = bytearray(512)
            trailer[:4] = b'koly'
            struct.pack_into('>QQ', trailer, 24, 0, len(packed))
            struct.pack_into('>QQ', trailer, 216, len(packed), len(xml))
            path.write_bytes(packed + xml + trailer)

        with tempfile.TemporaryDirectory() as temporary, patch.object(reproducible, 'command') as command:
            archive = Path(temporary) / 'Glyvox.dmg'
            for offset, expected in ((0, []), (1, []), (8 * 3600, ['Glyvox.dmg: a volume date in local time']),
                                     (-1800, ['Glyvox.dmg: a volume date in local time'])):
                image(archive, offset)
                self.assertEqual(reproducible.check(archive), expected)
            self.assertEqual(command.call_args.args[:2], ('hdiutil', 'detach'))
            archive.write_bytes(bytes(1024))
            with self.assertRaisesRegex(RuntimeError, 'Not a disk image'):
                reproducible.check(archive)

    def test_only_macros_are_mapped_and_package_flags_stay(self):
        c, swift = reproducible.prefix_map_settings('/a b/source', '/derived')
        self.assertEqual(c, "OTHER_CFLAGS=$(inherited) '-fmacro-prefix-map=/a b/source=/src' -fmacro-prefix-map=/derived=/build")
        self.assertTrue(swift.startswith("OTHER_SWIFT_FLAGS=$(inherited) -Xcc '-fmacro-prefix-map=/a b/source=/src' -Xcc "))

    def test_debug_map_is_removed_only_with_a_matching_dsym(self):
        with patch.object(reproducible, 'uuids', return_value=['A']), patch.object(reproducible, 'command') as command:
            reproducible.strip_debug_map('/products/glyvox.app')
            self.assertEqual([call.args[:3] for call in command.call_args_list], [('xcrun', 'strip', '-S')] * 3)
        for found in ([[], []], [['A'], ['B']]):
            with patch.object(reproducible, 'uuids', side_effect=found), patch.object(reproducible, 'command') as command, \
                 self.assertRaisesRegex(RuntimeError, 'No dSYM matches'):
                reproducible.strip_debug_map('/products/glyvox.app')
            command.assert_not_called()

    def test_release_checks_the_source_the_app_and_every_published_file(self):
        source = Path(release.__file__).read_text()
        steps = ['"check", "--source", source', 'release_build += prefix_map_settings(source, derived)',
                 'strip_debug_map(app)', 'archive_symbols(app.parent', 'sign_app(app, identity)', '"check", app]',
                 'scripts/package-update.py"', '    validate_manifest(manifest, commit, tag)\n',
                 'output / "release.json", notes])', 'gh("release", "create"']
        positions = [source.index(step) for step in steps]
        self.assertEqual(positions, sorted(positions))
        # The dSYMs name this Mac's folders, so they never join the uploaded assets.
        self.assertNotIn('dSYMs', source[source.index('assets = ['):])

    def test_a_rehearsal_reaches_neither_apple_nor_github(self):
        source = Path(release.__file__).read_text()
        body = source[source.index('def prepare('):source.index('\ndef publish(')]
        stop = body.index('Rehearsed {tag}')
        for step in ('"release.json").write_text', 'gh("release", "create"', '"notarization.json"'):
            self.assertLess(stop, body.index(step))
        # It checks the record a release would publish, matrix included.
        for step in ('manifest = {"commit"', 'manifest["insertionMatrix"] = matrix',
                     '"rehearsal.json").write_text', 'output / "rehearsal.json", notes])'):
            self.assertLess(body.index(step), stop)
        self.assertIn('existing = None if rehearse else release_for(tag)', body)
        package = Path(release.__file__).with_name('package-update.py').read_text()
        self.assertEqual(package.count('notarize(app)') + package.count('notarize(archive)'), 2)
        self.assertIn('{} if args.rehearse else {"app": notarize(app)}', package)
        self.assertIn('if not args.rehearse:\n        submissions["dmg"] = notarize(archive)', package)
        with patch.object(release.sys, 'argv', ['release.py', 'rehearse', 'a' * 40]), \
             patch.object(release, 'prepare') as prepare, patch.object(release, 'release_keychain'), \
             tempfile.TemporaryDirectory() as temporary, patch.object(release, 'ROOT', Path(temporary)):
            release.main()
        self.assertEqual(prepare.call_args.kwargs, {'rehearse': True})

    def test_a_record_naming_this_mac_stops_the_release(self):
        with tempfile.TemporaryDirectory() as temporary, contextlib.redirect_stdout(io.StringIO()):
            output = Path(temporary)
            record = output / 'rehearsal.json'
            record.write_text(json.dumps({'evidence': 'insertion-matrix-ab/evidence'}))
            release.check_published(self.ROOT, output, [record])
            record.write_text(json.dumps({'evidence': self.HOME}))
            with contextlib.redirect_stderr(io.StringIO()) as shown, self.assertRaisesRegex(RuntimeError, 'validation failed'):
                release.check_published(self.ROOT, output, [record])
            self.assertIn("rehearsal.json: a user's home folder", shown.getvalue())

    def test_new_commits_are_dated_in_utc(self):
        def log(*rows):
            return '\n'.join('\t'.join(row) for row in rows)
        def check(*rows):
            def run(*args, **kwargs):
                return own if args == ('git', 'config', 'user.email') else log(*rows)
            with patch.object(release, 'run', side_effect=run):
                release.check_commit_dates('p', 'c')
        utc, local = '2026-12-22 04:48:01 +0000', '2026-12-22 04:48:01 ' + self.OFFSET
        own, outside = 'owner@example.org', 'contributor@example.org'
        check()
        check(('a1', own, own, utc, utc), ('b2', outside, own, local, utc))
        # Merged here as they committed it: nobody rewrites a contributor's commit for its dates.
        check(('c3', outside, outside, local, local), ('d4', own, own, utc, utc))
        for author, authored, committed in ((own, local, utc), (own, utc, local), (outside, utc, local)):
            with self.assertRaisesRegex(RuntimeError, 'outside UTC: a1[.]'):
                check(('a1', author, own, authored, committed), ('c3', outside, outside, local, local))

    def test_a_missing_update_key_stops_before_the_build(self):
        for code in (0, 44):
            with patch.object(release.subprocess, 'run', return_value=subprocess.CompletedProcess([], code)) as run:
                if code:
                    with self.assertRaisesRegex(RuntimeError, 'GLYVOX_SPARKLE_ACCOUNT'):
                        release.check_update_key()
                else:
                    release.check_update_key()
            self.assertFalse({'-w', '-g'} & set(run.call_args.args[0]))
        source = Path(release.__file__).read_text()
        self.assertLess(source.index('    check_update_key()\n'), source.index('release_build + ["-configuration", "Release", "-destination"'))

    def test_feed_and_installer_are_written_in_utc(self):
        scripts = Path(release.__file__).parent
        self.assertIn('env=os.environ | {"TZ": "UTC"}', (scripts / 'package-update.py').read_text())
        installer = (scripts / 'build-dmg.py').read_text()
        self.assertLess(installer.index('os.environ["TZ"] = "UTC"'), installer.index('dmgbuild.build_dmg('))


if __name__ == '__main__':
    unittest.main()
