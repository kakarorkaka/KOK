"""Check local references in KoK's public entry points, without network access."""
from html.parser import HTMLParser
import json
from uuid import UUID
from pathlib import Path
import re
import struct
import subprocess
import sys
from urllib.parse import unquote, urlsplit

from release_info import read_release

ROOT = Path(__file__).resolve().parents[1]
PAGES = ('README.md', 'README.en.md', 'CONTRIBUTING.md', 'CHANGELOG.md',
         'SECURITY.md', 'docs/getting-started.md', 'docs/privacy.md',
         'docs/architecture.md', 'docs/release.md', 'website/index.html',
         'website/README.md', 'website/landing/README.md') + tuple(
             file.relative_to(ROOT).as_posix() for file in sorted((ROOT / 'website/landing').glob('*.html'))
             if file.name != 'template.html')


class Page(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = set()
        self.links = []
        self.images = []
        self.videos = []
        self.downloads = []
        self.windows_downloads = []
        self.action_packs = []

    def handle_starttag(self, tag, attrs):
        attrs = dict(attrs)
        if attrs.get('id'):
            self.ids.add(attrs['id'])
        if tag == 'img':
            self.images.append(attrs)
        if tag == 'video':
            self.videos.append(attrs)
        if tag == 'a' and attrs.get('download') == 'KoK-Starter.json' and attrs.get('href') == 'assets/kok-starter-v1.json':
            self.action_packs.append(attrs['href'])
        elif tag == 'a' and 'windows' in attrs.get('class', '').split() and 'download' in attrs:
            self.windows_downloads.append(attrs.get('href', ''))
        elif tag == 'a' and ('download' in attrs or {'btn', 'download'} & set(attrs.get('class', '').split())):
            self.downloads.append(attrs.get('href'))
        for key in ('src', 'href', 'poster'):
            if attrs.get(key):
                self.links.append((self.getpos()[0], attrs[key]))


def check(name, files, download_url):
    source = ROOT / name
    if name not in files:
        yield f'{name}: missing page'
        return
    page = Page()
    text = source.read_text(encoding='utf-8')
    if source.suffix == '.md':
        text = re.sub(r'(?ms)^```.*?^```[^\n]*', lambda m: '\n' * m[0].count('\n'), text)
        for match in re.finditer(r'\]\((?:<([^>]+)>|([^\s)]+))(?:\s+"[^"]*")?\)', text):
            page.links.append((text.count('\n', 0, match.start()) + 1, match[1] or match[2]))
    page.feed(text)
    page.close()
    if source.suffix == '.html':
        expected = 1 if name == 'website/index.html' else 3
        if page.downloads != [download_url] * expected:
            yield f'{name}: expected {expected} direct downloads of {download_url}'
    if name == 'website/index.html':
        if len(page.windows_downloads) != 1 or not re.fullmatch(
                r'https://github\.com/kakarorkaka/KOK/releases/download/v\d+\.\d+\.\d+-windows-preview\.\d+/KoK-Windows-x64\.zip',
                page.windows_downloads[0]):
            yield f'{name}: expected one Windows x64 preview ZIP from GitHub Releases'
        if len(page.action_packs) != 1:
            yield f'{name}: expected one starter pack download'
        else:
            try:
                archive = json.loads((source.parent / page.action_packs[0]).read_text(encoding='utf-8'))
                items = archive['actions']
                if (archive['version'] != 1 or len(items) != 6 or len({UUID(a['id']) for a in items}) != 6
                        or len({a['name'] for a in items}) != 6 or any(
                            not 0 < len(a['name'].strip()) <= 32 or not 0 < len(a['instruction'].strip()) <= 4000
                            or 'shortcut' in a or a['isEnabled'] is not False or a['isPinned'] is not False
                            or a['allowsReplacement'] is not False for a in items)):
                    yield f'{name}: invalid or unsafe starter pack'
            except (OSError, ValueError, TypeError, KeyError, AttributeError):
                yield f'{name}: unreadable action pack'
        for image in page.images:
            if image.get('class') != 'shot':
                continue
            if not image.get('alt', '').strip():
                yield f'{name}: product screenshot needs alternative text'
            path = source.parent / image.get('src', '')
            if path.is_file() and path.resolve().parent == ROOT / 'website/assets':
                with path.open('rb') as file:
                    header = file.read(24)
                if len(header) != 24 or not header.startswith(b'\x89PNG\r\n\x1a\n'):
                    yield f'{name}: invalid PNG header: {path.name}'
                elif struct.unpack('>II', header[16:]) != tuple(
                        2 * int(image.get(key, 0)) for key in ('width', 'height')):
                    yield f'{name}: expected a 2x screenshot matching width and height for {path.name}'
        if len(page.videos) != 1:
            yield f'{name}: expected one demo video'
        else:
            video = page.videos[0]
            if ('autoplay' in video or 'controls' not in video or video.get('preload') != 'none'
                    or not video.get('src') or video.get('aria-describedby') not in page.ids):
                yield f'{name}: demo must have controls, text alternative, no autoplay or preload'
    for line, url in page.links:
        ref = urlsplit(url)
        if url.startswith('https://github.com/kakarorkaka/KOK/blob/main/'):
            target = ROOT / unquote(ref.path.split('/blob/main/', 1)[1])
        elif ref.scheme or ref.netloc:
            continue
        else:
            path = unquote(ref.path)
            if path.startswith('/'):
                target = ROOT / 'website' / path.lstrip('/')
            else:
                target = source.parent / path if path else source
        try:
            relative = target.resolve().relative_to(ROOT).as_posix()
        except ValueError:
            yield f'{name}:{line}: outside repository: {url}'
            continue
        if relative not in files and not any(f.startswith(relative + '/') for f in files):
            yield f'{name}:{line}: missing local target: {url}'
        elif relative.endswith('.html') and ref.fragment:
            destination = page
            if relative != name:
                destination = Page()
                destination.feed(target.read_text(encoding='utf-8'))
                destination.close()
            if unquote(ref.fragment) not in destination.ids:
                yield f'{name}:{line}: missing section: {url}'


def main():
    paths = subprocess.check_output(['git', 'ls-files', '-z', '--cached', '--others', '--exclude-standard'], cwd=ROOT)
    files = {p for p in paths.decode().split('\0') if p and (ROOT / p).is_file()}
    download_url = read_release().url
    errors = [error for name in PAGES for error in check(name, files, download_url)]
    if errors:
        print('\n'.join(errors), file=sys.stderr)
        return 1
    print(f'Checked {len(PAGES)} public pages: local references resolved; direct downloads: {download_url}')
    return 0


if __name__ == '__main__':
    sys.exit(main())
