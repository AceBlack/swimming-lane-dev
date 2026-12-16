#!/usr/bin/env bash
# 多泳道脚本公共函数，由其他 lane-*.sh 引入（source），不单独运行。
# 兼容 macOS 自带 bash 3.2：不用关联数组、mapfile、${var,,}。
set -u

die()  { echo "❌ $*" >&2; exit 2; }
info() { echo "ℹ️  $*"; }

ROOT=$(git rev-parse --show-toplevel 2>/dev/null) || die "不在 git 仓库里"
MAIN_WT=$(git worktree list --porcelain | awk '/^worktree /{print substr($0,10); exit}')
REPO_NAME=$(basename "$MAIN_WT")
RULES="${LANE_FILE:-$ROOT/.lanes}"
[ -f "$RULES" ] || RULES="$MAIN_WT/.lanes"
[ -f "$RULES" ] || die "找不到规则文件 .lanes（从标准包的 template/.lanes 复制）"

# ---------- 读规则 ----------
# rule <键>：取一行规则 / 配置的值（第一列为键；行尾 " # ..." 注释去掉）
rule() {
  awk -v k="$1" '{ sub(/[ \t]+#.*$/, "") } $1 == k { $1 = ""; sub(/^[ \t]+/, ""); print; exit }' "$RULES"
}
# cfg <键> [默认值]：取 @ 配置
cfg() { local v; v=$(rule "@$1"); if [ -n "$v" ]; then echo "$v"; else echo "${2:-}"; fi; }
# kv "<k1=v1 k2=v2>" <k>
kv() { echo "$1" | tr ' ' '\n' | awk -F= -v k="$2" '$1 == k { print $2; exit }'; }
lanes_all() { awk '{ sub(/[ \t]+#.*$/, "") } !/^[ \t]*#/ && !/^[!@]/ && NF { print $1 }' "$RULES"; }
lane_exists() { lanes_all | grep -qx "$1"; }
is_readonly_lane() { [ "$(rule "$1")" = "-" ]; }

MAIN_BRANCH=$(cfg 主分支 main)
REMOTE=$(cfg 远端 origin)
CARD_RE=$(cfg 卡号格式 '[A-Z]+-[0-9]+[a-z]?|[0-9]+[a-z]?-[A-Z]+')
CARD_DIR=$(cfg 任务卡目录 docs/任务卡)
BOARD_FILE=$(cfg 看板文件 docs/看板.md)
HANDOFF_DIR=$(cfg 交接目录 docs/交接记录)
REQ_DIR=$(cfg 需求目录 docs/需求)
FLOW_DIR=$(cfg 流程目录 docs/流程)
OWNER_COMMIT=$(cfg 总控提交策略 auto)
if [ -n "${LANE_BASE:-}" ]; then BASE_REF="$LANE_BASE"
elif git rev-parse -q --verify "$REMOTE/$MAIN_BRANCH" >/dev/null; then BASE_REF="$REMOTE/$MAIN_BRANCH"
else BASE_REF="$MAIN_BRANCH"; fi

STATUSES="未就绪 就绪 开发中 待审查 修复中 待验收 待合并 已合并 已交接 阻塞 取消"
ACTIVE_STATUSES="开发中 待审查 修复中 待验收 待合并"
DONE_STATUSES="已合并 已交接 取消"
in_list() { case " $2 " in *" $1 "*) return 0;; esac; return 1; }

# match <文件> <模式列表>：文件命中任一模式即返回 0（关闭路径展开，模式按字面传给 case）
match() {
  local f="$1" p r=1
  set -f
  for p in $2; do case "$f" in $p) r=0; break;; esac; done
  set +f
  return $r
}

# v1 → v3 升级接入时允许改动的文件（lane-check 升级豁免用）：安装产物 + 规则 + 卡板 + 代理文档
UPGRADE_WHITELIST="scripts/lane/* .githooks/pre-commit .github/workflows/lane-check.yml .github/pull_request_template.md .github/ISSUE_TEMPLATE/待人定.md .github/ISSUE_TEMPLATE/补漏.md docs/流程/* docs/任务卡/* docs/看板.md docs/看板-历史.md docs/交接记录/_模板.md docs/决策/_模板.md docs/发布/_模板.md .lanes CLAUDE.md AGENTS.md .gitignore"

# ---------- 需求原文（D10-C / 迁移 ⑤） ----------
# req_text <编号>：先找需求目录里以「### 编号」开头的小节；找不到再在 @需求文件 里找「| 编号 |」开头的表格行
req_text() {
  local id="$1" f out=""
  f=$(grep -rlE "^#+ ${id}([ ：:]|$)" "$MAIN_WT/$REQ_DIR" 2>/dev/null | head -1)
  if [ -n "$f" ]; then
    out=$(awk -v id="$id" '
      !p && match($0, /^#+ /) { lv = RLENGTH - 1; s = substr($0, RLENGTH + 1); if (index(s, id) == 1 && substr(s, length(id) + 1, 1) !~ /[0-9A-Za-z-]/) { p = 1; print; next } }
      p && match($0, /^#+ /) { if (RLENGTH - 1 <= lv) exit }
      p { print }' "$f")
    [ -n "$out" ] && { printf '%s\n（出自 %s）\n' "$out" "${f#$MAIN_WT/}"; return 0; }
  fi
  for f in $(cfg 需求文件); do
    [ -f "$MAIN_WT/$f" ] || continue
    out=$(awk -v id="$id" -F'|' 'NF > 2 { c = $2; gsub(/^[ \t]+|[ \t]+$/, "", c); if (c == id) { print; exit } }' "$MAIN_WT/$f")
    [ -n "$out" ] && { printf '%s\n（出自 %s）\n' "$out" "$f"; return 0; }
  done
  return 1
}

# ---------- 任务卡 ----------
# 卡片以主目录（总控的工作副本）为准：总控刚改的状态，各 worktree 立即可见；不在本机时退回基线分支。
card_file() { echo "$MAIN_WT/$CARD_DIR/$1.md"; }
card_text() {
  local f; f=$(card_file "$1")
  if [ -f "$f" ]; then cat "$f"; else git show "$BASE_REF:$CARD_DIR/$1.md" 2>/dev/null; fi
}
card_exists() { [ -n "$(card_text "$1")" ]; }
# card_field <卡号> <字段>：读 front matter（--- 之间的 "字段: 值"）
card_field() {
  card_text "$1" | awk -v k="$2" '
    NR == 1 && /^---[ \t]*$/ { fm = 1; next }
    fm && /^---[ \t]*$/ { exit }
    fm { i = index($0, ":"); if (i && substr($0, 1, i - 1) == k) { v = substr($0, i + 1); sub(/^[ \t]+/, "", v); sub(/[ \t]+$/, "", v); print v; exit } }'
}
card_body() { card_text "$1" | awk 'NR == 1 && /^---/ { fm = 1; next } fm && /^---/ { fm = 0; next } !fm'; }
cards_all() {
  { ls "$MAIN_WT/$CARD_DIR" 2>/dev/null || git ls-tree --name-only "$BASE_REF" "$CARD_DIR/" 2>/dev/null | xargs -n1 basename; } |
    grep -E "^($CARD_RE)\.md$" | sed 's/\.md$//' | sort
}
# 依赖字段允许逗号、顿号或空格分隔
card_list_field() { card_field "$1" "$2" | tr ',，、' '   '; }
# card_req_ids <卡号>：「需求」字段里像编号的词：字母开头、只含字母数字下划线连字符，且至少有一个连字符和一个数字（如 REQ-012、SP-13、A1-B）。
# 字段里的说明文字、单独的数字（如「第 1 项」）不当编号，免得匹配上需求表里序号相同的行
card_req_ids() { card_list_field "$1" 需求 | tr ' \t' '\n\n' | grep -E '^[A-Za-z][A-Za-z0-9_-]*$' | grep -e '-' | grep '[0-9]'; }
card_id_from_branch() { echo "$1" | sed -nE "s#^[a-z]+/($CARD_RE)-[a-z0-9-]+\$#\\1#p" | head -1; }

# ---------- 由卡号推出的资源 ----------
card_seq() { local s; s=$(echo "${1#*-}" | grep -oE '^[0-9]+'); echo $((10#${s:-0})); }
# 拆卡小写后缀（BE-03a → 1，BE-03b → 2，无后缀 → 0），避免拆卡端口冲突
card_suffix_idx() {
  local sfx
  sfx=$(echo "${1#*-}" | sed -nE 's/^[0-9]+([a-z])$/\1/p')
  if [ -n "$sfx" ]; then echo $(( $(printf '%d' "'$sfx") - 96 )); else echo 0; fi
}
card_line_idx() { local i; i=$(kv "$(cfg 开发线)" "${1%%-*}"); echo "${i:-0}"; }
# 分段卡号：<功能号>[拆卡字母]-<段>，如 256-BE、256b-FE（D8 纵切卡 + 卡内分段）
is_seg_id() { echo "$1" | grep -qE '^[0-9]+[a-z]?-[A-Z]+$'; }
seg_feature() { echo "${1%%-*}"; }
seg_name() { echo "${1#*-}"; }
# seg_ports <分段卡号>：端口 = 段端口基数 + ((功能号 % 500) × 4 + 拆卡字母序号) × 10 + 段的开发线序号
# 每个基数占 2 万个端口，默认 前端=20000 后端=40000，互不重叠
seg_ports() {
  local id="$1" f num sfx idx out="" pair port
  f=$(seg_feature "$id"); num=$(echo "$f" | grep -oE '^[0-9]+'); num=$((10#$num))
  sfx=$(echo "$f" | sed -nE 's/^[0-9]+([a-z])$/\1/p')
  if [ -n "$sfx" ]; then sfx=$(( $(printf '%d' "'$sfx") - 96 )); else sfx=0; fi
  idx=$(kv "$(cfg 开发线)" "$(seg_name "$id")")
  [ -z "$idx" ] && echo "⚠️  段「$(seg_name "$id")」不在 @开发线 里，按序号 0 推端口，可能与同功能其他段重叠" >&2
  idx=${idx:-0}
  [ "$idx" -ge 10 ] && echo "⚠️  段「$(seg_name "$id")」的开发线序号 ≥10，端口会越到相邻功能号" >&2
  [ "$num" -ge 500 ] && echo "⚠️  功能号 ≥500，端口与功能号 $((num % 500)) 重叠" >&2
  [ "$sfx" -gt 3 ] && echo "⚠️  拆卡字母超过 c，端口可能与相邻功能号重叠" >&2
  for pair in $(cfg 段端口基数 '前端=20000 后端=40000'); do
    port=$(( ${pair#*=} + ((num % 500) * 4 + sfx) * 10 + idx ))
    out="$out ${pair%%=*}=$port"
  done
  echo "${out# }"
}
# card_ports <卡号>：输出 "前端=6303 后端=8303"；拆卡后缀 a..e 加 10000..50000 偏移（BE-03a → 16303/18303）
card_ports() {
  local id="$1" idx seq sfx out="" pair port
  if is_seg_id "$id"; then seg_ports "$id"; return; fi
  idx=$(card_line_idx "$id"); seq=$(card_seq "$id"); sfx=$(card_suffix_idx "$id")
  # 纯数字卡号（259、256a）没有开发线前缀，端口就是 基数 + 卡号，不存在"越到下一条开发线"的问题
  if ! echo "$id" | grep -qE '^[0-9]+[a-z]?$'; then [ "$seq" -ge 100 ] && echo "⚠️  卡序号 ≥100，端口可能和下一条开发线重叠" >&2; fi
  for pair in $(cfg 端口基数 '前端=6000 后端=8000'); do
    port=$(( ${pair#*=} + idx * 100 + seq + sfx * 10000 ))
    [ "$port" -gt 65535 ] && echo "⚠️  端口 $port 超过 65535，请调整 @端口基数 或减少拆卡层级" >&2
    out="$out ${pair%%=*}=$port"
  done
  echo "${out# }"
}
card_db() { echo "$(cfg 测试库前缀 app_test_)$(echo "$1" | tr 'A-Z-' 'a-z_')"; }
card_wt_path() {
  local t d b
  t=$(cfg worktree '../{仓库}-{卡号}')
  t=$(echo "$t" | sed -e "s#{仓库}#$REPO_NAME#g" -e "s#{卡号}#$1#g")
  case "$t" in
    /*) echo "$t";;
    *)
      d=$(dirname "$t"); b=$(basename "$t")
      if [ -d "$MAIN_WT/$d" ]; then echo "$(cd "$MAIN_WT/$d" && pwd)/$b"
      else echo "$MAIN_WT/$t"; fi
      ;;
  esac
}
lane_branch_type() { local t; t=$(kv "$(cfg 分支类型)" "$1"); echo "${t:-feat}"; }

# ---------- 代理分工（D1） ----------
# card_agent_set <卡号>：只取明确指定的代理（卡片「代理」→ .lanes「@泳道代理」按泳道取），都没写则为空
card_agent_set() {
  local a
  a=$(card_field "$1" 代理)
  [ -z "$a" ] && a=$(kv "$(cfg 泳道代理)" "$(card_field "$1" 泳道)")
  echo "$a"
}
AGENTS_ALLOWED="claude codex antigravity gemini"
# agent_valid <值>：恰好是一个合法代理名
agent_valid() { local a; for a in $AGENTS_ALLOWED; do [ "$1" = "$a" ] && return 0; done; return 1; }
# ---------- 模型档位与流程分档（D10-D / D10-E） ----------
TIERS_ALLOWED="强 中 轻"; FLOWS_ALLOWED="轻 标准 严"
# card_tier <卡号>：卡片「档位」→ .lanes「@泳道档位」按泳道取 → 中
card_tier() { local t; t=$(card_field "$1" 档位); [ -z "$t" ] && t=$(kv "$(cfg 泳道档位)" "$(card_field "$1" 泳道)"); echo "${t:-中}"; }
# card_flow <卡号>：卡片「流程」→ .lanes「@默认流程」→ 标准
card_flow() { local f; f=$(card_field "$1" 流程); echo "${f:-$(cfg 默认流程 标准)}"; }
word_in() { local w; for w in $2; do [ "$1" = "$w" ] && return 0; done; return 1; }   # 精确匹配单个词

# kickoff_rec <卡号>：校验并读取卡片 worktree 的开工记录。worktree 有 .lane、卡号恰好一行且是本卡、当前分支是卡片分支、
# 流程和风险各恰好一行，才输出「<流程>\t<风险>」；否则输出空（调用方按"没有可信的开工记录"处理）
kickoff_rec() {
  local wt br hb f r a; wt=$(card_field "$1" worktree); br=$(card_field "$1" 分支)
  [ -n "$wt" ] && [ -f "$wt/.lane" ] && [ -n "$br" ] || return 0
  [ "$(lane_key_count 卡号 "$wt")" = 1 ] && [ "$(lane_get 卡号 "$wt")" = "$1" ] || return 0
  hb=$(git -C "$wt" rev-parse --abbrev-ref HEAD 2>/dev/null) && [ "$hb" = "$br" ] || return 0
  [ "$(lane_key_count 代理 "$wt")" = 1 ] && a=$(lane_get 代理 "$wt") && agent_valid "$a" || return 0
  [ "$(lane_key_count 流程 "$wt")" = 1 ] && [ "$(lane_key_count 风险 "$wt")" = 1 ] || return 0
  f=$(lane_get 流程 "$wt"); r=$(lane_get 风险 "$wt")
  word_in "$f" "$FLOWS_ALLOWED" || return 0          # 取值必须是单个合法词（不夹制表符、空格）
  case "$r" in ''|低|高) ;; *) return 0;; esac
  printf '%s\t%s\n' "$f" "$r"
}

# card_dev_agent <卡号>：实际写代码的代理——优先卡片 worktree 的开工记录（恰好一行且合法），否则同 card_agent
card_dev_agent() {
  local wt a; wt=$(card_field "$1" worktree)
  if [ -n "$wt" ] && [ -f "$wt/.lane" ] && [ "$(lane_key_count 代理 "$wt")" = 1 ]; then
    a=$(lane_get 代理 "$wt"); agent_valid "$a" && { echo "$a"; return; }
  fi
  card_agent "$1"
}
# review_target_sha <卡号>：审查要看的提交，与 lane-review.sh 一致——有远端取远端分支（只读私有拉取），否则本地分支；取不到输出空
review_target_sha() {
  local br r; br=$(card_field "$1" 分支); [ -z "$br" ] && return 0
  if git remote | grep -qx "$REMOTE"; then
    r=$(priv_fetch "$br" "rt-$1") && git rev-parse -q --verify "$r" 2>/dev/null
  else git rev-parse -q --verify "refs/heads/$br" 2>/dev/null; fi
  return 0
}
# card_agent <卡号>：明确指定的代理 → 「@默认开发代理」
card_agent() { local a; a=$(card_agent_set "$1"); echo "${a:-$(cfg 默认开发代理 claude)}"; }
# agent_bin <代理>：该代理的命令行（antigravity → agy，其余同名）
agent_bin() { case "$1" in antigravity) echo agy;; *) echo "$1";; esac; }
# agent_model <代理>：「@代理模型」里该代理的默认模型；空 = 命令行自己的默认
agent_model() { kv "$(cfg 代理模型)" "$1"; }
# card_model <卡号> [代理]：卡片「模型」→「@代理模型」（代理缺省取实际写代码的代理）
card_model() { local m a="${2:-}"; m=$(card_field "$1" 模型); [ -z "$a" ] && a=$(card_dev_agent "$1"); echo "${m:-$(agent_model "$a")}"; }
# review_agent_for <写代码的代理>：「@审查矩阵」→「@默认审查代理」；结果绝不等于写代码的代理
review_agent_for() {
  local dev="$1" r c
  r=$(kv "$(cfg 审查矩阵)" "$dev")
  [ -z "$r" ] || [ "$r" = "$dev" ] && r=$(cfg 默认审查代理 codex)
  if [ "$r" = "$dev" ]; then
    for c in codex claude gemini antigravity; do [ "$c" != "$dev" ] && { r="$c"; break; }; done
  fi
  echo "$r"
}

# 泳道 → 该读的规范文件
lane_doc() {
  case "$1" in
    需求*) echo "$FLOW_DIR/10-需求.md";;
    架构*) echo "$FLOW_DIR/20-拆分.md";;
    总控) echo "$FLOW_DIR/30-总控.md";;
    审查) echo "$FLOW_DIR/50-审查.md";;
    验收) echo "$FLOW_DIR/60-验收.md";;
    运维*) echo "$FLOW_DIR/70-发布运维.md";;
    *) echo "$FLOW_DIR/40-开发.md";;
  esac
}

# ---------- .lane（每个 worktree 根目录一份，不进 git） ----------
# lane_key_count <键> [目录]：.lane 里该键出现几行（关键字段要求恰好一行，防止多行只读到第一行）
lane_key_count() { local f="${2:-$ROOT}/.lane"; [ -f "$f" ] || { echo 0; return; }; awk -F= -v k="$1" '$1 == k { n++ } END { print n + 0 }' "$f"; }
# 只读评估用的私有拉取：拉到本进程独占的临时引用，不写 FETCH_HEAD、不动远端跟踪分支；用完调用 priv_cleanup
PRIV_NS="refs/lane-tmp/$$"
priv_fetch() {  # <远端引用> <名字>：成功时输出临时引用名
  # --refmap= 不按 remote.<名>.fetch 顺带更新远端跟踪分支；--no-tags 不跟随标签；--no-prune 不清理
  git fetch -q --no-write-fetch-head --refmap= --no-tags --no-prune "$REMOTE" "+$1:$PRIV_NS/$2" 2>/dev/null && echo "$PRIV_NS/$2"
}
priv_cleanup() { git for-each-ref --format='%(refname)' "$PRIV_NS" 2>/dev/null | while read -r r; do git update-ref -d "$r"; done; }
# 自动合并的待确认记录：已提交合并但未确认完成的 PR（每行「<PR> <卡号>」）；有记录时暂停一切自动合并
# 把开工时生成的 .lane、会话权限文件排除出 git（info/exclude 对所有 worktree 生效，锚定根目录）：被忽略后普通 git worktree remove 也能删
# 注意：普通 remove 会一并删掉 worktree 里所有被 git 忽略的文件（git 本身的行为），被忽略的用户文件不受保护
lane_exclude() {
  local excl p
  excl="$(git rev-parse --git-common-dir)/info/exclude" || return 1
  mkdir -p "$(dirname "$excl")" && touch "$excl" || return 1
  for p in /.lane /.claude/settings.local.json; do
    if ! grep -qxF "$p" "$excl"; then
      [ -s "$excl" ] && [ -n "$(tail -c 1 "$excl")" ] && printf '\n' >> "$excl"
      echo "$p" >> "$excl" || return 1
    fi
  done
}
merge_pending_file() { echo "$(git rev-parse --git-common-dir)/lane-merge-pending"; }
lane_get() { [ -f "${2:-$ROOT}/.lane" ] && awk -F= -v k="$1" '$1 == k { sub(/^[^=]*=/, ""); print; exit }' "${2:-$ROOT}/.lane"; }

# 可改模式的"字面前缀"与"字面后缀"，用来判断两条通配模式是否可能重叠（兼顾前缀与后缀，避免 *.md 与 *.ts 误判）
pat_prefix() { printf '%s\n' "$1" | sed 's/[*?[].*//'; }
pat_suffix() { printf '%s\n' "$1" | sed 's/.*[]*?[]//'; }
pats_overlap() {
  local a b pa pb sa sb p_ok s_ok
  set -f
  for a in $1; do for b in $2; do
    pa=$(pat_prefix "$a"); pb=$(pat_prefix "$b")
    p_ok=0
    case "$pa" in "$pb"*) p_ok=1;; esac
    case "$pb" in "$pa"*) p_ok=1;; esac
    [ "$p_ok" -eq 0 ] && continue
    sa=$(pat_suffix "$a"); sb=$(pat_suffix "$b")
    s_ok=0
    case "$sa" in *"$sb") s_ok=1;; esac
    case "$sb" in *"$sa") s_ok=1;; esac
    if [ "$s_ok" -eq 1 ]; then set +f; return 0; fi
  done; done
  set +f
  return 1
}

# ---------- 时间 ----------
now_str() { date '+%Y-%m-%d %H:%M'; }
to_epoch() {  # 支持 "2026-12-06 10:00" 和 "2026-12-06T10:00:00Z"
  local t="$1"
  case "$t" in
    *T*Z) date -j -u -f '%Y-%m-%dT%H:%M:%SZ' "$t" +%s 2>/dev/null || date -u -d "$t" +%s 2>/dev/null;;
    *) date -j -f '%Y-%m-%d %H:%M:%S' "$t:00" +%s 2>/dev/null || date -d "$t" +%s 2>/dev/null;;   # 补 :00，否则 macOS 会用当前秒数填
  esac
}
hours_since() { local e; e=$(to_epoch "$1"); [ -n "$e" ] && echo $(( ($(date +%s) - e) / 3600 )); }

# gh 可用 = 装了、登录了、且本仓库有 GitHub 远端（结果缓存，避免重复调用）
has_gh() {
  if [ -z "${_HAS_GH:-}" ]; then
    _HAS_GH=no
    command -v gh >/dev/null 2>&1 && gh repo view --json name >/dev/null 2>&1 && _HAS_GH=yes
  fi
  [ "$_HAS_GH" = yes ]
}
