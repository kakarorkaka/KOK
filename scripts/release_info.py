"""Validate the stable Sparkle release; sync public download links only on --write."""
from __future__ import annotations

import argparse
import base64
import json
from dataclasses import dataclass
from pathlib import Path
import re
import sys
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
FEED = ROOT / 'docs/appcast.xml'
SPARKLE = '{http://www.andymatuschak.org/xml-namespaces/sparkle}'
MIRROR = 'https://api.openvoice.top/updates/downloads'
TAGS = 'https://github.com/kakarorkaka/KOK/releases/tag'
NUMBER = r'[0-9]+(?:\.[0-9]+){1,2}'


@dataclass(frozen=True)
class Release:
    version: str
    build: int
    minimum: str
    size: int

    @property
    def url(self):
        return f'{MIRROR}/KoK-{self.version}.dmg'

    @property
    def requirement(self):
        return (f'KoK {self.version} · DMG {self.size / 1_000_000:.1f} MB · '
                f'macOS {self.minimum} 及以上 · Apple 芯片与 Intel')

    @property
    def notes(self):
        return f'docs/release-notes-{self.version}.md'


def read_release(path=FEED):
    items = ET.parse(path).findall('./channel/item')
    if not items:
        raise ValueError('Empty appcast')
    builds = [int(item.findtext(SPARKLE + 'version', '0')) for item in items]
    if min(builds) <= 0 or builds != sorted(set(builds), reverse=True):
        raise ValueError('Appcast builds must be unique and newest first')
    item = items[0]
    enclosure = item.find('enclosure')
    if enclosure is None:
        raise ValueError('Missing enclosure')
    release = Release(item.findtext(SPARKLE + 'shortVersionString', ''), builds[0],
                      item.findtext(SPARKLE + 'minimumSystemVersion', ''), int(enclosure.get('length', '0')))
    if not all(re.fullmatch(NUMBER, value) for value in (release.version, release.minimum)):
        raise ValueError('Invalid version or minimum macOS version')
    if (release.size <= 0 or enclosure.get('url') != release.url
            or enclosure.get(SPARKLE + 'version') != str(release.build)
            or enclosure.get(SPARKLE + 'shortVersionString') != release.version
            or item.findtext('title') != f'KoK {release.version}'):
        raise ValueError('Mismatched Sparkle enclosure, title, version or size')
    # Structural check only. Sparkle signs the final stapled DMG in publish-update.sh.
    if len(base64.b64decode(enclosure.get(SPARKLE + 'edSignature', ''), validate=True)) != 64:
        raise ValueError('Missing or malformed Sparkle signature')
    return release


def sync_text(name, text, release):
    landing = name.startswith('website/landing/')
    dmg = re.escape(MIRROR) + rf'/KoK-{NUMBER}\.dmg'
    if name.startswith('website/'):
        button = 'btn' if landing else 'download'
        links = re.findall(rf'<a class="{button}" href="([^"]*)" download>', text)
        if landing:
            links += re.findall(r'<a href="([^"]*)" download>下载</a>', text)
        if len(links) != (3 if landing else 1) or not all(re.fullmatch(dmg, link) for link in links):
            raise ValueError(f'{name}: expected direct DMG downloads')
    if landing:
        text = re.sub(dmg, release.url, text)
        text, count = re.subn(r'<p class="note">[^<]*</p>', f'<p class="note">{release.requirement}</p>', text)
        if count != 1:
            raise ValueError(f'{name}: expected one system requirement')
        return text
    patterns = [
        (dmg, release.url),
        (re.escape(TAGS) + rf'/v{NUMBER}', f'{TAGS}/v{release.version}'),
    ]
    if name != 'docs/getting-started.md':
        patterns += [
            (rf'KoK {NUMBER}', f'KoK {release.version}'),
            (r'DMG [0-9]+\.[0-9] MB', f'DMG {release.size / 1_000_000:.1f} MB'),
            (rf'macOS {NUMBER}', f'macOS {release.minimum}'),
        ]
    for pattern, value in patterns:
        text, count = re.subn(pattern, value, text)
        if count != 1:
            raise ValueError(f'{name}: expected one release field for {pattern}, found {count}')
    return text


def pending_updates(release, root=ROOT):
    notes = (root / release.notes).read_text(encoding='utf-8')
    if not notes.startswith(f'# KoK {release.version} ({release.build})\n'):
        raise ValueError(f'{release.notes}: expected title with matching version and build')
    changelog = (root / 'CHANGELOG.md').read_text(encoding='utf-8')
    latest = re.search(r'^- \[([\d.]+)\]\((docs/release-notes-[\d.]+\.md)\)', changelog, re.M)
    changes = {}
    if not latest:
        raise ValueError('Missing release list in CHANGELOG.md')
    if latest.groups() != (release.version, release.notes):
        if release.notes in changelog:
            raise ValueError('Expected latest release first in CHANGELOG.md')
        line = f'- [{release.version}]({release.notes})\n'
        changes['CHANGELOG.md'] = changelog[:latest.start()] + line + changelog[latest.start():]
    claims = json.loads((root / 'website/landing/claims.json').read_text(encoding='utf-8'))['claims']
    landing = []
    for claim in claims:
        if not re.fullmatch(r'[a-z0-9][a-z0-9-]*', claim['id']):
            raise ValueError('Invalid landing page id')
        landing.append(f"website/landing/{claim['id']}.html")
    for name in ['README.md', 'README.en.md', 'website/index.html', 'docs/getting-started.md', *landing]:
        text = (root / name).read_text(encoding='utf-8')
        updated = sync_text(name, text, release)
        if updated != text:
            changes[name] = updated
    return changes


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--write', action='store_true', help='sync public fields from the latest signed appcast entry')
    parser.add_argument('--candidate', type=Path, help='preflight a generated appcast before publishing')
    parser.add_argument('--dmg', type=Path, help='compare the candidate against the final DMG')
    args = parser.parse_args()
    if bool(args.candidate) != bool(args.dmg) or (args.write and args.candidate):
        parser.error('--candidate and --dmg are used together, without --write')
    release = read_release(args.candidate or FEED)
    changes = pending_updates(release)
    if args.candidate:
        current = read_release()
        if (release.build <= current.build or release.size != args.dmg.stat().st_size
                or args.dmg.name != f'KoK-{release.version}.dmg'
                or tuple(map(int, release.version.split('.'))) <= tuple(map(int, current.version.split('.')))):
            raise ValueError('Expected a newer version and build, with matching DMG name and length')
    elif changes and not args.write:
        raise ValueError('Stale release information in ' + ', '.join(changes) + '; run scripts/release_info.py --write')
    else:
        for name, text in changes.items():
            (ROOT / name).write_text(text, encoding='utf-8')
    print(f'KoK {release.version} ({release.build}) · macOS {release.minimum}+ · {release.size} bytes')


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, ET.ParseError) as error:
        sys.exit(str(error))
