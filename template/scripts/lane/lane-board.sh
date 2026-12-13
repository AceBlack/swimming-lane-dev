#!/usr/bin/env bash
# 看板（总控用）：从任务卡的 front matter 生成在途统计、卡片表、可转就绪、关键路径、依赖图，并做一致性检查。
# 任务卡是唯一数据源；看板是生成物，不手工维护卡片表。
# 用法：lane-board.sh            打印到终端
#       lane-board.sh --write    写进看板文件的自动生成区（两个标记之间）
#       lane-board.sh --check    只做一致性检查，有问题返回 1（可放进 CI）
. "$(dirname "$0")/lib.sh"

mode="${1:-print}"
wip=$(cfg WIP '开发=3 待审查=2 待合并=2 会话=6')

# 每张卡单次 awk 提取全部 front matter 字段，用 ASCII Unit Separator (\037) 分隔（避免标题含 | 错位，也避免 IFS 折叠连续空字段）
US=$(printf '\037')
data=$(for id in $(cards_all); do
  raw=$(card_text "$id" | awk -v id="$id" -v us="$US" '
    NR == 1 && /^---[ \t]*$/ { fm = 1; next }
    fm && /^---[ \t]*$/ { exit }
    fm {
      i = index($0, ":")
      if (i) {
        k = substr($0, 1, i - 1); v = substr($0, i + 1)
        gsub(/\r/, "", v); gsub(/\t/, " ", v); sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v)
        f[k] = v
      }
    }
    END {
      dep = f["依赖"]; gsub(/[,，、]+/, " ", dep); gsub(/[ \t]+/, " ", dep); sub(/^ /, "", dep); sub(/ $/, "", dep)
      req = f["需求"]; gsub(/[,，、]+/, " ", req); gsub(/[ \t]+/, " ", req); sub(/^ /, "", req); sub(/ $/, "", req)
      printf "%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n", id, us, f["泳道"], us, f["标题"], us, f["状态"], us, f["状态时间"], us, dep, us, f["PR"], us, f["估时"], us, f["可改"], us, req, us, f["短名"]
    }')
  IFS="$US" read -r c_id c_ln c_ti c_st c_tm c_dep c_pr c_est c_pat c_req c_sn <<EOF
$raw
EOF
  h=""; [ -n "${c_tm:-}" ] && h=$(hours_since "$c_tm")
  printf '%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s%s\n' \
    "$c_id" "$US" "$c_ln" "$US" "$c_ti" "$US" "$c_st" "$US" "$h" "$US" "$c_dep" "$US" "$c_pr" "$US" "$c_est" "$US" "$c_pat" "$US" "$c_req" "$US" "$c_sn"
done)

reqs=$(grep -rhoE '^#+ (REQ|NFR)-[0-9]+' "$MAIN_WT/$REQ_DIR" 2>/dev/null | sed -E 's/^#+ //' | sort -u | tr '\n' ' ' | sed 's/ *$//')

report=$(printf '%s\n' "$data" | awk -F"$US" -v wip="$wip" -v reqs="$reqs" -v lanes="$(lanes_all | tr '\n' ' ')" -v ro="$(for l in $(lanes_all); do is_readonly_lane "$l" && printf '%s ' "$l"; done)" '
function has(list, x,   a, n, i) { n = split(list, a, " "); for (i = 1; i <= n; i++) if (a[i] == x) return 1; return 0 }
function days(e) { if (e ~ /h$/) return (e + 0) / 8; return e + 0 }
function done(s) { return s == "已合并" || s == "已交接" || s == "取消" }
function active(s) { return s == "开发中" || s == "修复中" || s == "待审查" || s == "待验收" || s == "待合并" }
function prefix(p) { sub(/[*?[].*/, "", p); return p }
function suffix(p) { sub(/.*[]*?[]/, "", p); return p }
function ends_with(s, suf) { if (suf == "") return 1; if (length(s) < length(suf)) return 0; return substr(s, length(s) - length(suf) + 1) == suf }
function pat_overlap(a, b,   pa, pb, sa, sb) {
  pa = prefix(a); pb = prefix(b)
  if (index(pa, pb) != 1 && index(pb, pa) != 1) return 0
  sa = suffix(a); sb = suffix(b)
  if (!ends_with(sa, sb) && !ends_with(sb, sa)) return 0
  return 1
}
function md_cell(s) { gsub(/\|/, "\\|", s); return s }
# 最长剩余路径（按估时），沿"我依赖谁"往上走
function longest(id,   n, a, i, best, v, d) {
  if (id in memo) return memo[id]
  if (vis[id]) { cyc[id] = 1; return 0 }
  vis[id] = 1; best = 0; nxt[id] = ""
  n = split(dep[id], a, " ")
  for (i = 1; i <= n; i++) { d = a[i]; if (!(d in st) || done(st[d])) continue; v = longest(d); if (v > best) { best = v; nxt[id] = d } }
  vis[id] = 0
  memo[id] = best + days(est[id]); return memo[id]
}
function blockers(id,   c, k) { c = 0; for (k in st) if (k != id && !done(st[k]) && reach(k, id)) c++; return c }
function reach(from, to,   n, a, i) {  # from 是否（间接）依赖 to
  if ((from SUBSEP to) in rc) return rc[from, to]
  rc[from, to] = 0; n = split(dep[from], a, " ")
  for (i = 1; i <= n; i++) if (a[i] == to || ((a[i] in st) && reach(a[i], to))) { rc[from, to] = 1; break }
  return rc[from, to]
}
NF >= 4 && $1 != "" {
  id = $1; ids[++N] = id; ln[id] = $2; ti[id] = $3; st[id] = $4; hr[id] = $5; dep[id] = $6; pr[id] = $7; est[id] = $8; pat[id] = $9; rq[id] = $10; sn[id] = $11
}
END {
  order = "开发中 修复中 待审查 待验收 待合并 阻塞 就绪 未就绪 已合并 已交接 取消"
  ns = split(order, so, " ")
  for (i = 1; i <= N; i++) cnt[st[ids[i]]]++
  split(wip, w, " "); for (i in w) { split(w[i], kv, "="); lim[kv[1]] = kv[2] + 0 }
  dev = cnt["开发中"] + cnt["修复中"]; rev = cnt["待审查"] + cnt["待验收"]; mer = cnt["待合并"]
  print "## 在途 / 上限\n"
  print "| 阶段 | 当前 | 上限 | |"; print "|---|---|---|---|"
  printf "| 开发（开发中 + 修复中） | %d | %d | %s |\n", dev, lim["开发"], (dev > lim["开发"] ? "🔴" : "🟢")
  printf "| 待审查（含待验收） | %d | %d | %s |\n", rev, lim["待审查"], (rev > lim["待审查"] ? "🔴" : "🟢")
  printf "| 待合并 | %d | %d | %s |\n", mer, lim["待合并"], (mer > lim["待合并"] ? "🔴" : "🟢")
  pull = (mer > lim["待合并"] || rev > lim["待审查"] || dev >= lim["开发"]) ? "下游已满：先合并、再审查，不派新卡" : "可以派新卡"
  print "\n**拉动判断**：" pull "\n"

  print "## 卡片\n"
  print "| 卡号 | 泳道 | 标题 | 状态 | 已停留 | 依赖 | 阻塞几张 | PR |"; print "|---|---|---|---|---|---|---|---|"
  for (s = 1; s <= ns; s++) for (i = 1; i <= N; i++) { id = ids[i]; if (st[id] != so[s]) continue
    dl = ""; n = split(dep[id], a, " "); for (j = 1; j <= n; j++) dl = dl (j > 1 ? " " : "") a[j] ((a[j] in st) && done(st[a[j]]) ? "✅" : "⏳")
    printf "| %s | %s | %s | %s | %s | %s | %d | %s |\n", id, ln[id], md_cell(ti[id]), st[id], (hr[id] == "" ? "" : hr[id] "h"), dl, blockers(id), pr[id]
  }
  for (i = 1; i <= N; i++) if (!has(order, st[ids[i]])) printf "| %s | %s | %s | ❓%s | | | | |\n", ids[i], ln[ids[i]], md_cell(ti[ids[i]]), st[ids[i]]

  print "\n## 可转「就绪」（前置卡都已合并，做完 DoR 检查后用 lane-status.sh 改）\n"
  k = 0
  for (i = 1; i <= N; i++) { id = ids[i]; if (st[id] != "未就绪") continue; okk = 1
    n = split(dep[id], a, " "); for (j = 1; j <= n; j++) if (!(a[j] in st) || !done(st[a[j]])) okk = 0
    if (okk) { printf "- %s %s（阻塞 %d 张）\n", id, ti[id], blockers(id); k++ } }
  if (!k) print "- 无"

  best = 0; head = ""
  for (i = 1; i <= N; i++) { id = ids[i]; if (done(st[id])) continue; v = longest(id); if (v > best) { best = v; head = id } }
  print "\n## 关键路径（剩余估时最长的依赖链，优先排）\n"
  if (head == "") print "- 无"
  else { path = ""; for (x = head; x != ""; x = nxt[x]) path = x (path == "" ? "" : " → ") path; printf "- %s（约 %.1f 人天）\n", path, best }

  print "\n## 依赖图\n\n```mermaid\nflowchart LR"
  for (i = 1; i <= N; i++) { id = ids[i]; m = (done(st[id]) ? " ✅" : (active(st[id]) ? " ⏳" : ""))
    printf "  %s[\"%s %s%s\"]\n", gensub_safe(id), id, ln[id], m }
  for (i = 1; i <= N; i++) { id = ids[i]; n = split(dep[id], a, " "); for (j = 1; j <= n; j++) if (a[j] in st) printf "  %s --> %s\n", gensub_safe(a[j]), gensub_safe(id) }
  print "```"

  # ---------- 一致性检查 ----------
  print "\n## 检查\n"; bad = 0
  for (i = 1; i <= N; i++) { id = ids[i]
    if (!has(lanes, ln[id])) { print "- ❌ " id "：泳道「" ln[id] "」不在 .lanes 里"; bad++ }
    if (!has(order, st[id])) { print "- ❌ " id "：未知状态「" st[id] "」"; bad++ }
    if (!has(ro, ln[id]) && pat[id] == "") { print "- ❌ " id "：没写【可改】"; bad++ }
    if (!has(ro, ln[id]) && sn[id] !~ /^[a-z0-9-]+$/) { print "- ❌ " id "：短名须为小写英文加连字符"; bad++ }
    if (ln[id] != "总控" && rq[id] == "" && id !~ /^(ARC|OPS|FIX)-/ && id !~ /-(ARC|OPS|FIX)$/) { print "- ⚠️  " id "：没有关联需求编号（无法追溯）" }
    n = split(dep[id], a, " "); for (j = 1; j <= n; j++) if (!(a[j] in st)) { print "- ❌ " id "：依赖的 " a[j] " 没有任务卡"; bad++ }
    if (cyc[id]) { print "- ❌ " id "：依赖成环"; bad++ }
    if (st[id] != "未就绪" && st[id] != "取消" && st[id] != "阻塞") { n = split(dep[id], a, " ")
      for (j = 1; j <= n; j++) if ((a[j] in st) && !done(st[a[j]])) print "- ⚠️  " id "：状态「" st[id] "」但前置卡 " a[j] " 未合并（叠加 PR 请在卡片备注写明）" }
  }
  for (i = 1; i <= N; i++) for (j = i + 1; j <= N; j++) { x = ids[i]; y = ids[j]
    if (!active(st[x]) || !active(st[y])) continue
    n = split(pat[x], a, " "); m = split(pat[y], b, " ")
    for (p = 1; p <= n; p++) for (q = 1; q <= m; q++) {
      if (pat_overlap(a[p], b[q])) { print "- ❌ 在途卡 " x " 与 " y " 的【可改】重叠：" a[p] " ↔ " b[q]; bad++; p = n; q = m } }
  }
  nr = split(reqs, ra, " ")
  for (r = 1; r <= nr; r++) { hit = 0; for (i = 1; i <= N; i++) if (st[ids[i]] != "取消" && has(rq[ids[i]], ra[r])) hit = 1
    if (!hit) print "- ⚠️  需求 " ra[r] " 没有任何任务卡覆盖" }
  if (!bad) print "- ✅ 无错误"
  print "\nBAD=" bad
}
function gensub_safe(s) { gsub(/-/, "_", s); return s }
')

bad=$(printf '%s\n' "$report" | sed -n 's/^BAD=//p')
report=$(printf '%s\n' "$report" | grep -v '^BAD=')
# 卡片引用的需求编号要找得到原文（标题小节或 @需求文件 表格行），否则派工说明里没有需求原文
for x in $(cards_all); do
  in_list "$(card_field "$x" 状态)" "$DONE_STATUSES" && continue
  for q in $(card_list_field "$x" 需求); do
    req_text "$q" >/dev/null || report="$report
- ⚠️  ${x}：需求编号 $q 找不到原文（需求目录的标题小节或 @需求文件 的表格行都没有）"
  done
done
# 流程 / 档位 / 成本字段校验（D10）
for x in $(cards_all); do
  fl=$(card_flow "$x"); tr_=$(card_tier "$x"); co=$(card_field "$x" 成本)
  word_in "$fl" "$FLOWS_ALLOWED" || { report="$report
- ❌ ${x}：流程「${fl}」不认识（只能是 ${FLOWS_ALLOWED}）"; bad=$(( ${bad:-0} + 1 )); }
  word_in "$tr_" "$TIERS_ALLOWED" || { report="$report
- ❌ ${x}：档位「${tr_}」不认识（只能是 ${TIERS_ALLOWED}）"; bad=$(( ${bad:-0} + 1 )); }
  [ "$fl" = 轻 ] && [ "$(card_field "$x" 风险)" != 低 ] && { report="$report
- ❌ ${x}：流程「轻」只允许风险为「低」"; bad=$(( ${bad:-0} + 1 )); }
  [ "$fl" = 严 ] && [ "$(card_field "$x" 需验收)" != 是 ] && report="$report
- ⚠️  ${x}：流程「严」应当单卡验收（需验收: 是）"
  [ -n "$co" ] && ! echo "$co" | grep -qE '^[0-9]+(\.[0-9]+)?$' && report="$report
- ⚠️  ${x}：成本「${co}」不是数字，lane-cost.sh 会跳过"
done
[ "${bad:-0}" -gt 0 ] && report=$(printf '%s\n' "$report" | grep -v '^- ✅ 无错误$')
# 任务卡目录里文件名不符合 @卡号格式 的卡会被所有脚本忽略，这里显式报出来（常见于老 .lanes 用分段卡号 256-BE）
ignored=$(ls "$MAIN_WT/$CARD_DIR" 2>/dev/null | grep '\.md$' | grep -v '^_' | sed 's/\.md$//' | grep -vE "^($CARD_RE)$")
if [ -n "$ignored" ]; then
  report=$(printf '%s\n' "$report" | grep -v '^- ✅ 无错误$')
  for x in $ignored; do
    if is_seg_id "$x"; then
      report="$report
- ❌ ${x}：文件名不符合 @卡号格式（${CARD_RE}），被所有脚本忽略。要用分段卡号，请把 .lanes 的 @卡号格式 改为 [A-Z]+-[0-9]+[a-z]?|[0-9]+[a-z]?-[A-Z]+"
    else
      report="$report
- ❌ ${x}：文件名不符合 @卡号格式（${CARD_RE}），被所有脚本忽略"
    fi
    bad=$(( ${bad:-0} + 1 ))
  done
fi
# 功能汇总：分段卡号（256-BE）按功能号聚合各段状态，规划和晨报按功能看
feat_rows=$(for c in $(cards_all); do
  is_seg_id "$c" || continue
  printf '%s\t%s\t%s\n' "$(seg_feature "$c")" "$(seg_name "$c")" "$(card_field "$c" 状态)"
done | sort -t "$(printf '\t')" -k1,1 -k2,2 | awk -F '\t' -v done_st=" $DONE_STATUSES " '
  function flush() { if (f != "") printf "| %s | %s | %d/%d |\n", f, segs, d, n }
  $1 != f { flush(); f = $1; segs = ""; d = 0; n = 0 }
  { segs = segs (segs == "" ? "" : " · ") $2 " " $3
    if ($3 != "取消") { n++; if (index(done_st, " " $3 " ")) d++ } }
  END { flush() }')
if [ -n "$feat_rows" ]; then
  feat_sec="## 功能汇总（分段卡）

| 功能 | 各段状态 | 已合并 / 段数 |
|---|---|---|
$feat_rows
"
  report=$( { printf '%s\n' "$report" | sed '/^## 检查/,$d'; printf '%s\n' "$feat_sec"; printf '%s\n' "$report" | sed -n '/^## 检查/,$p'; } )
fi
stamp="> 由 \`scripts/lane/lane-board.sh --write\` 生成于 $(now_str)，不要手工改这一段；改卡片 front matter 后重新生成。"

case "$mode" in
  --check) printf '%s\n' "$report" | sed -n '/^## 检查/,$p'; [ "${bad:-0}" -eq 0 ];;
  --write)
    f="$MAIN_WT/$BOARD_FILE"; [ -f "$f" ] || die "没有 ${f}（从模板复制）"
    grep -q '<!-- 自动生成:开始 -->' "$f" || die "$f 里没有 <!-- 自动生成:开始 --> / <!-- 自动生成:结束 --> 标记"
    body=$(mktemp); { echo "$stamp"; echo; printf '%s\n' "$report"; } > "$body"
    tmp=$(mktemp)
    awk -v bf="$body" '
      /<!-- 自动生成:开始 -->/ { print; while ((getline l < bf) > 0) print l; skip = 1; next }
      /<!-- 自动生成:结束 -->/ { skip = 0 }
      !skip { print }' "$f" > "$tmp" && mv "$tmp" "$f"
    rm -f "$body"
    echo "✅ 已更新 ${f}（错误 ${bad:-0} 项）";;
  *) printf '%s\n' "$report";;
esac
