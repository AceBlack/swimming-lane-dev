#!/usr/bin/env bash
# 改任务卡状态（总控用）：更新 front matter 的 状态 / 状态时间，以及任意 "字段=值"。
# 用法：lane-status.sh <卡号> <状态> [字段=值…] [--commit]
#   例：lane-status.sh BE-03 待审查 PR=#12 --commit
# 状态：未就绪 就绪 开发中 待审查 修复中 待验收 待合并 已合并 已交接 阻塞 取消
# 改的是主目录里的卡片文件；--commit 时在主目录提交（主目录须在主分支上）。
. "$(dirname "$0")/lib.sh"

id="${1:-}"; st="${2:-}"
[ -z "$id" ] || [ -z "$st" ] && { sed -n '2,7p' "$0"; exit 2; }
shift 2
in_list "$st" "$STATUSES" || die "未知状态「${st}」，可选：$STATUSES"
f=$(card_file "$id"); [ -f "$f" ] || die "没有任务卡 $f"

# 状态时间 = 进入当前状态的时间：状态没变（只补字段，如 审查派发、PR）时不刷新，避免绕过超时判断
if [ "$(card_field "$id" 状态)" = "$st" ]; then sets="状态=$st"; else sets="状态=$st"$'\n'"状态时间=$(now_str)"; fi
commit=0; shown=""
for a in "$@"; do
  case "$a" in --commit) commit=1;; *=*) sets="$sets"$'\n'"$a"; shown="$shown $a";; *) die "参数要写成 字段=值：$a";; esac
done

tmp=$(mktemp)
printf '%s\n' "$sets" | awk -v F="$f" '
  BEGIN { FS = "=" }
  NR == FNR { k = $1; v = substr($0, length(k) + 2); want[k] = v; order[++n] = k; next }
  FNR == 1 && /^---[ \t]*$/ { fm = 1; print; next }
  fm && /^---[ \t]*$/ { for (i = 1; i <= n; i++) if (!(order[i] in done)) print order[i] ": " want[order[i]]; fm = 0; print; next }
  fm { i = index($0, ":"); k = substr($0, 1, i - 1); if (i && (k in want)) { print k ": " want[k]; done[k] = 1; next } }
  { print }
' - "$f" > "$tmp" || { rm -f "$tmp"; die "改写卡片 $f 失败"; }
mv "$tmp" "$f" || die "写回卡片 $f 失败"
echo "✅ $id → $st$( [ -n "$shown" ] && printf '（%s）' "${shown# }" )"

if [ "$commit" = 1 ]; then
  [ "$(git -C "$MAIN_WT" rev-parse --abbrev-ref HEAD)" = "$MAIN_BRANCH" ] || die "主目录不在 $MAIN_BRANCH 上，没有提交"
  git -C "$MAIN_WT" add -- "$f" || die "git add $f 失败，没有提交"
  if git -C "$MAIN_WT" diff --cached --quiet -- "$f"; then
    info "卡片内容无变化，跳过空提交"
  else
    mf=$(mktemp) || die "建临时文件失败"
    { printf 'chore(看板): %s → %s\n' "$id" "$st"
      tl=$(cfg 提交尾行)
      if [ -n "$tl" ]; then printf '\n%s\n' "$tl" | tr '|' '\n' | sed 's/^ *//'; fi
    } > "$mf" || { rm -f "$mf"; die "写提交信息失败"; }
    git -C "$MAIN_WT" commit -q -F "$mf" -- "$f" || { rm -f "$mf"; die "主目录提交失败（请查看 pre-commit / commit-msg 提示）"; }
    rm -f "$mf"
    echo "✅ 已在主目录提交（记得 git push）"
  fi
fi
