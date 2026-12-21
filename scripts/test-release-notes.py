#!/usr/bin/env python3
"""Release notes come from the changelog entry, credit outside contributors and leak nothing internal."""
import importlib.util
from pathlib import Path
import shutil
import subprocess
import tempfile
import unittest

import release_notes as notes

ROOT = Path(__file__).resolve().parents[1]
package_spec = importlib.util.spec_from_file_location('package_update', Path(__file__).with_name('package-update.py'))
package_update = importlib.util.module_from_spec(package_spec)
package_spec.loader.exec_module(package_update)

ENTRY = {
    'id': '9-9-0', 'version': '9.9.0', 'date': '2027-01-01', 'title': 'A <tidy> release',
    'changes': [
        {'title': 'Fixed thing', 'description': 'It works again.', 'kind': 'fixed'},
        {'title': 'Brand new?', 'description': 'Something "new" & shiny.', 'kind': 'new'},
        {'title': 'Faster', 'description': 'Less waiting.', 'kind': 'new'},
    ],
    'thanks': [{'name': 'Ada Example', 'login': 'ada-x', 'for': 'adding <b>a model</b>'}],
}


def repository(directory):
    def git(*args, env=None):
        subprocess.run(['git', *args], cwd=directory, check=True, capture_output=True, env=env)
    git('init', '-q', '-b', 'main')
    git('config', 'user.name', 'ixchen0123')
    git('config', 'user.email', '77297401+ixchen0123@users.noreply.github.com')
    git('config', 'commit.gpgsign', 'false')

    def commit(message, author=None):
        (Path(directory) / 'file').write_text(message)
        git('add', 'file')
        git('commit', '-q', '-m', message, *(('--author', author) if author else ()))
        return subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=directory, check=True,
                              capture_output=True, text=True).stdout.strip()
    return commit


class ReleaseNotesTests(unittest.TestCase):
    def test_markdown_groups_by_kind_thanks_contributors_and_links_the_comparison(self):
        thanks = [dict(ENTRY['thanks'][0], pr=12)]
        text = notes.markdown(ENTRY, thanks, 'v9.8.0-build.1', 'v9.9.0-build.2')
        self.assertEqual(text, '\n'.join([
            '## A <tidy> release', '',
            '### New', '',
            '- **Brand new?** Something "new" & shiny.',
            '- **Faster.** Less waiting.', '',
            '### Fixed', '',
            '- **Fixed thing.** It works again.', '',
            '### Thanks', '',
            '- @ada-x for adding <b>a model</b> (#12)', '',
            '---',
            'Download Glyvox.dmg, open it, and drag Glyvox into Applications.',
            'Requires Apple Silicon and macOS 15 or later. Notarized by Apple.',
            'Full changelog: https://github.com/ixchen0123/glyvox/compare/v9.8.0-build.1...v9.9.0-build.2',
        ]) + '\n')
        self.assertNotIn('### Improved', text)
        self.assertNotIn('### Thanks', notes.markdown(ENTRY, (), None, None))
        self.assertNotIn('Full changelog', notes.markdown(ENTRY, (), None, None))

    def test_appcast_html_escapes_every_value_and_stays_a_fragment(self):
        fragment = notes.html_notes(ENTRY, [dict(ENTRY['thanks'][0], pr=12)], 'v1', 'v2')
        self.assertIn('<h2>A &lt;tidy&gt; release</h2>', fragment)
        self.assertIn('Something &quot;new&quot; &amp; shiny.', fragment)
        self.assertIn('for adding &lt;b&gt;a model&lt;/b&gt;', fragment)
        self.assertIn('<a href="https://github.com/ixchen0123/glyvox/pull/12">#12</a>', fragment)
        self.assertNotIn(']]>', fragment)
        with tempfile.TemporaryDirectory() as temporary:
            path = Path(temporary) / 'notes.html'
            path.write_text(fragment)
            self.assertEqual(package_update.release_notes_fragment(path), fragment)
            for bad in ('<!DOCTYPE html><p>x</p>', '<body>x</body>', '<script>x</script>', ' '):
                path.write_text(bad)
                with self.subTest(bad=bad), self.assertRaises(SystemExit):
                    package_update.release_notes_fragment(path)

    def test_a_release_needs_its_entry_and_a_kind_for_every_change(self):
        with self.assertRaisesRegex(notes.NotesError, 'no entry for 9.9.1'):
            notes.entry_for([ENTRY], '9.9.1')
        unkinded = dict(ENTRY, changes=[{'title': 'x', 'description': 'y'}])
        with self.assertRaisesRegex(notes.NotesError, 'kind'):
            notes.entry_for([unkinded], '9.9.0')
        with self.assertRaisesRegex(notes.NotesError, 'no changes'):
            notes.entry_for([dict(ENTRY, changes=[])], '9.9.0')
        with self.assertRaisesRegex(notes.NotesError, 'GitHub login'):
            notes.entry_for([dict(ENTRY, thanks=[{'name': 'A', 'login': 'bad login', 'for': 'x'}])], '9.9.0')
        self.assertIs(notes.entry_for([ENTRY], '9.9.0'), ENTRY)

    def test_outside_authors_and_trailers_are_found_and_must_be_thanked(self):
        with tempfile.TemporaryDirectory() as temporary:
            commit = repository(temporary)
            base = commit('chore: start')
            commit('feat: maintainer work\n\nCo-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>')
            outside = commit('feat: add a model (#7)', author='Ada Example <123+ada-x@users.noreply.github.com>')
            rewritten = commit('fix: tidy a contribution\n\nContributed-by: Bo Example <bo-y>')
            email = commit('docs: typo', author='Cy Example <cy@example.com>')
            resolved = []
            found = notes.contributors(f'{base}..HEAD', cwd=temporary,
                                       resolve_login=lambda sha: resolved.append(sha) or 'cy-z')
            self.assertEqual(resolved, [email])
            self.assertEqual(set(found), {'ada-x', 'bo-y', 'cy-z'})
            self.assertEqual(found['ada-x'], {'name': 'Ada Example', 'pr': 7, 'commits': [outside]})
            self.assertEqual(found['bo-y']['commits'], [rewritten])
            with self.assertRaisesRegex(notes.NotesError, r'Bo Example \(@bo-y; .*Cy Example \(@cy-z'):
                notes.thanks_for(dict(ENTRY), found)
            entry = dict(ENTRY, thanks=[{'name': 'Ada Example', 'login': 'ada-x', 'for': 'a model'},
                                        {'name': 'Bo Example', 'login': 'bo-y', 'for': 'a fix', 'pr': 3},
                                        {'name': 'Cy Example', 'login': 'Cy-Z', 'for': 'a typo'}])
            thanked = notes.thanks_for(entry, found)
            self.assertEqual([(p['login'], p['pr']) for p in thanked], [('ada-x', 7), ('bo-y', 3), ('Cy-Z', None)])
            # Unknown accounts still stop the release, under the author's name.
            found = notes.contributors(f'{base}..HEAD', cwd=temporary, resolve_login=lambda sha: None)
            self.assertIn('<Cy Example>', found)
            commit('fix: x\n\nContributed-by: nobody')
            with self.assertRaisesRegex(notes.NotesError, 'malformed trailer'):
                notes.contributors(f'{base}..HEAD', cwd=temporary, resolve_login=lambda sha: None)

    @unittest.skipUnless(shutil.which('node'), 'Node.js reads the TypeScript changelog')
    def test_the_committed_changelog_reads_and_released_kinds_are_complete(self):
        changelog = notes.load_changelog(ROOT)
        self.assertGreater(len(changelog), 50)
        for version in ('0.33.1', '0.33.2', '0.33.3'):
            with self.subTest(version=version):
                notes.entry_for(changelog, version)
        nathan = next(e for e in changelog if e.get('version') == '0.28.0')['thanks']
        self.assertEqual([p['login'] for p in nathan], ['Nathan-Roll1'])

    def test_release_prepares_notes_before_building_and_publishes_nothing_internal(self):
        source = (ROOT / 'scripts/release.py').read_text()
        body = source[source.index('def prepare('):source.index('def publish(')]
        self.assertLess(body.index('release_notes(commit, version, tag, previous)'), body.index('export_snapshot(commit)'))
        self.assertIn('"--release-notes", output / "notes.html"', body)
        tail = body[body.index('(output / "release.json").write_text'):]
        for leak in ("live_insertion['reason']", 'test_scope', 'insertionMatrix', 'subject', 'Built locally'):
            self.assertNotIn(leak, tail)


if __name__ == '__main__':
    unittest.main()
