#!/usr/bin/env python3
"""把一个新版本合并进 Sparkle appcast。

用法：
    merge_appcast.py <appcast 路径> <版本> <构建号> <下载地址前缀> '<签名属性>' [最低 macOS 版本]

签名属性是 `sign_update` 的原始输出，例如：
    sparkle:edSignature="abc==" length="123456"

行为：
- 同版本的旧条目会被丢掉，避免 appcast 里出现两个 5.26；
- 新条目插到最前面，旧条目原样保留；
- 写完立刻用 XML 解析器校验，写坏了会直接报错退出，不留半截文件。
"""

import re
import sys
import xml.dom.minidom
from email.utils import formatdate
from pathlib import Path

CHANNEL_HEAD = """<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>KoK</title>
"""

CHANNEL_TAIL = "  </channel>\n</rss>\n"


def build_item(version: str, build: str, base: str, signature: str, minimum: str = '15.7') -> str:
    return f"""    <item>
      <title>KoK {version}</title>
      <pubDate>{formatdate(localtime=False, usegmt=True)}</pubDate>
      <sparkle:version>{build}</sparkle:version>
      <sparkle:shortVersionString>{version}</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>{minimum}</sparkle:minimumSystemVersion>
      <enclosure url="{base}/KoK-{version}.dmg"
                 sparkle:version="{build}"
                 sparkle:shortVersionString="{version}"
                 type="application/octet-stream"
                 {signature} />
    </item>"""


def main() -> int:
    if len(sys.argv) not in (6, 7):
        print(__doc__)
        return 2

    appcast, version, build, base, signature = sys.argv[1:6]
    path = Path(appcast)

    if path.exists():
        existing = path.read_text()
        items = re.findall(r"\s*<item>.*?</item>", existing, re.S)
    else:
        items = []

    kept = []
    for item in items:
        match = re.search(r"<sparkle:shortVersionString>([^<]+)</sparkle:shortVersionString>", item)
        if match and match.group(1) == version:
            continue  # 同版本旧条目丢弃
        kept.append(item.strip())

    new_item = build_item(version, build, base, signature, *sys.argv[6:])
    body = CHANNEL_HEAD + new_item + "\n" + "\n".join(kept) + "\n" + CHANNEL_TAIL

    xml.dom.minidom.parseString(body)  # 校验：写坏了直接抛异常
    path.write_text(body)
    print(f"    appcast 已更新：{appcast}（保留 {len(kept)} 个旧条目）")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
