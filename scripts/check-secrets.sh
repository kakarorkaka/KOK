#!/usr/bin/env bash
#
# 扫描工作区里形状像真实密钥的字符串，命中就让 CI 红。
#
# 背景：2026-05-26 的首个提交把一个 Gemini Key 和一个 sk- 开头的 Key 写进了源码，
# 2026-09-24 才从工作区删掉。公开仓库的 git 历史里它们仍然存在，所以这两个 Key
# 必须视为已经泄露并作废；这个脚本只负责「不要再发生第二次」。
#
# 只扫工作区，不扫 git 历史：历史已经脏了，扫它只会让 CI 永远红。
#
# 命中时只打印位置和密钥的前几位：CI 日志本身也是公开的，
# 把完整密钥打进去等于再泄露一次。
#
# 用法：scripts/check-secrets.sh            # 扫整个工作区
#       scripts/check-secrets.sh path ...   # 只扫指定路径

set -uo pipefail

# 各家 Key 的公开形状。刻意只认「足够长的真实形状」，
# 这样 README 里的正则示例、设置界面的占位符（"AIza..."）都不会误报。
PATTERN='(AIza[0-9A-Za-z_-]{35}|sk-[A-Za-z0-9]{32,}|AKID[A-Za-z0-9]{16,}|xox[baprs]-[A-Za-z0-9-]{10,}|gh[pousr]_[A-Za-z0-9]{36,})'

list_files() {
  if [ "$#" -eq 0 ]; then
    set -- .
  fi
  # 已跟踪 + 未跟踪但没被 .gitignore 忽略的文件：构建产物、DerivedData、
  # 用户自己的 .env 都不在扫描范围内。
  if git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    git ls-files -co --exclude-standard -- "$@"
  else
    find "$@" -type f -not -path '*/.git/*'
  fi
}

hits=0
count=0
while IFS= read -r file; do
  [ -f "$file" ] || continue
  count=$((count + 1))
  # -I 跳过二进制；-n 给出行号；-o 只取命中的那一段；-E 用扩展正则
  while IFS= read -r hit; do
    [ -n "$hit" ] || continue
    lineno=${hit%%:*}
    secret=${hit#*:}
    printf '%s:%s: %s…（已截断）\n' "$file" "$lineno" "${secret:0:6}"
    hits=$((hits + 1))
  done < <(grep -InEo "$PATTERN" -- "$file" 2>/dev/null || true)
done < <(list_files "$@")

if [ "$hits" -gt 0 ]; then
  echo "发现 $hits 处形状像真实密钥的字符串（上面是位置与前几位）。"
  echo "如果这是误报（例如测试夹具），请改用更短的假值，不要放宽这里的规则。"
  exit 1
fi

echo "secret scan: 干净（$count 个文件）"
