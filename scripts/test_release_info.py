"""Offline publishing checks. Fixtures never contact release or signing services."""
import base64
from pathlib import Path
from tempfile import TemporaryDirectory
import unittest

import release_info as info
import merge_appcast


class PublicReleaseTests(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory()
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)

    def feed(self, attributes, older=''):
        item = merge_appcast.build_item('6.0', '101', info.MIRROR, attributes, '16.0')
        path = self.root / 'feed.xml'
        path.write_text(merge_appcast.CHANNEL_HEAD + item + older + merge_appcast.CHANNEL_TAIL)
        return path

    def test_missing_signature_is_rejected(self):
        with self.assertRaisesRegex(ValueError, 'signature'):
            info.read_release(self.feed('length="123456"'))

    def test_duplicate_or_reversed_build_is_rejected(self):
        for build in ('101', '102'):
            other = merge_appcast.build_item('5.99', build, info.MIRROR, '')
            with self.assertRaisesRegex(ValueError, 'newest first'):
                info.read_release(self.feed('', other))

    def test_new_release_updates_all_consumers_once(self):
        fixture = base64.b64encode(bytes(64)).decode()
        release = info.read_release(self.feed(f'length="7213456" sparkle:edSignature="{fixture}"'))
        self.assertEqual(release.minimum, '16.0')
        public = ('README.md', 'README.en.md', 'website/index.html', 'docs/getting-started.md')
        landing = [path.relative_to(info.ROOT).as_posix() for path in (info.ROOT / 'website/landing').glob('*.html')
                   if path.name != 'template.html']
        self.assertTrue(landing)
        for name in (*public, 'CHANGELOG.md', 'website/landing/claims.json', *landing):
            dest = self.root / name
            dest.parent.mkdir(parents=True, exist_ok=True)
            dest.write_text((info.ROOT / name).read_text())
        (self.root / 'CHANGELOG.md').write_text('- [5.99](docs/release-notes-5.99.md)\n')
        (self.root / release.notes).write_text('# KoK 6.0 (101)\n')
        updates = info.pending_updates(release, self.root)
        for name in landing:
            self.assertEqual(updates[name].count(f'href="{release.url}" download'), 3)
            self.assertIn(release.requirement, updates[name])
        for name in public:
            rendered = updates.get(name, (self.root / name).read_text())
            self.assertIn(release.url, rendered)
            self.assertIn('/releases/tag/v6.0', rendered)
            if name != 'docs/getting-started.md':
                self.assertIn('DMG 7.2 MB', rendered)
                self.assertIn('macOS 16.0', rendered)
        self.assertIn(release.notes, updates['CHANGELOG.md'])
        for name, text in updates.items():
            (self.root / name).write_text(text)
        self.assertEqual(info.pending_updates(release, self.root), {})

    def test_absent_release_link_is_not_silently_added(self):
        with self.assertRaisesRegex(ValueError, 'expected one release field'):
            info.sync_text('README.md', 'Missing download', info.read_release())

    def test_download_cannot_point_to_an_intermediate_page(self):
        release = info.read_release()
        for name in ('website/index.html', 'website/landing/bilingual-reply.html'):
            text = (info.ROOT / name).read_text()
            for url in ('../index.html#download', f'{info.TAGS}/v{release.version}'):
                with self.assertRaisesRegex(ValueError, 'direct DMG'):
                    info.sync_text(name, text.replace(release.url, url, 1), release)
