#!/usr/bin/env bash
# Claude Code PreToolUse 实时越界守卫（针对 Edit / Write）：
# 从 stdin 读取工具调用 JSON，校验目标 file_path 是否在当前泳道与卡片【可改】白名单内。
# 越界时打印原因到 stderr 并返回退出码 2（阻止写入）；无法解析时放行（由 lane-check.sh 兜底）。
set -u

payload=$(cat)
[ -z "$payload" ] && exit 0

file_path=""
if command -v python3 >/dev/null 2>&1; then
  file_path=$(printf '%s' "$payload" | python3 -c '
import json, sys
try:
    d = json.load(sys.stdin)
    ti = d.get("tool_input") or {}
    p = ti.get("file_path") or ti.get("path") or ""
    if isinstance(p, str):
        print(p, end="")
except Exception:
    pass
' 2>/dev/null)
elif command -v jq >/dev/null 2>&1; then
  file_path=$(printf '%s' "$payload" | jq -r '.tool_input.file_path // .tool_input.path // empty' 2>/dev/null)
else
  file_path=$(printf '%s' "$payload" | sed -nE 's/.*"file_path"[[:space:]]*:[[:space:]]*"([^"]+)".*/\1/p' | head -1)
fi
[ -z "$file_path" ] && exit 0

. "$(dirname "$0")/lib.sh" 2>/dev/null || exit 0
[ -f "$ROOT/.lane" ] || exit 0

lane=$(lane_get 泳道)
card=$(lane_get 卡号)
[ -z "$lane" ] || [ "$lane" = 总控 ] && exit 0

# 规范化符号链接（兼容 macOS /var → /private/var 等），转成相对仓库根的路径；仓库外路径放行
canon_path() {
  local p="$1" d b
  if command -v python3 >/dev/null 2>&1; then
    python3 -c 'import os, sys; print(os.path.realpath(sys.argv[1]), end="")' "$p"
    return
  fi
  d=$(dirname "$p"); b=$(basename "$p")
  while [ ! -d "$d" ] && [ "$d" != "/" ] && [ "$d" != "." ]; do
    b="$(basename "$d")/$b"; d=$(dirname "$d")
  done
  if [ -d "$d" ]; then echo "$(cd -P "$d" && pwd)/$b"; else echo "$p"; fi
}

real_root=$(canon_path "$ROOT")
case "$file_path" in
  /*) real_fp=$(canon_path "$file_path") ;;
  *)  real_fp=$(canon_path "$PWD/$file_path") ;;
esac
case "$real_fp" in
  "$real_root"/*) rel="${real_fp#"$real_root/"}" ;;
  *) exit 0 ;;
esac

deny_pats=$(rule '!禁止')
except_pats=$(rule '!禁止例外')
owner_pats=$(rule '!总控专属')
addonly_pats=$(rule '!只增')
common_pats=$(rule '!公共')
lane_pats=$(rule "$lane")
card_pats=""
[ -n "$card" ] && card_pats=$(card_field "$card" 可改)
[ -z "$card_pats" ] && card_pats=$(lane_get 可改)

block() { echo "❌ [lane-guard] $*" >&2; exit 2; }

if match "$rel" "$deny_pats" && ! match "$rel" "$except_pats"; then
  block "禁止修改敏感文件：$rel"
fi
if match "$rel" "$owner_pats"; then
  block "总控专属文件（单写者），改动建议请写进 PR 描述：$rel"
fi
if [ "$lane_pats" = "-" ]; then
  block "「${lane}」是只读泳道，不能修改文件：$rel"
fi
if match "$rel" "$addonly_pats" && git -C "$ROOT" cat-file -e "$BASE_REF:$rel" 2>/dev/null; then
  block "只增路径中已合入的文件禁止修改：$rel"
fi
if match "$rel" "$common_pats"; then
  case "$rel" in
    "$HANDOFF_DIR"/*)
      if [ -n "$card" ] && [ "$(basename "$rel")" != "$card.md" ]; then
        block "交接记录只能写本卡的 $HANDOFF_DIR/$card.md：$rel"
      fi
      ;;
  esac
  exit 0
fi
# @卡片范围优先 on：落在卡片【可改】内即放行（与 lane-check 一致）
[ "$(cfg 卡片范围优先 off)" = on ] && [ -n "$card_pats" ] && match "$rel" "$card_pats" && exit 0
if ! match "$rel" "$lane_pats"; then
  block "超出泳道「${lane}」范围（${lane_pats}）：$rel"
fi
if [ -n "$card_pats" ] && ! match "$rel" "$card_pats"; then
  block "超出卡片【可改】范围（${card_pats}）：$rel"
fi
exit 0
