#!/usr/bin/env bash
# Claude Code ヘルパー。本体の導入/更新と、marketplace / plugin の冪等な追加・更新を
# 共通化する。どの marketplace・どの plugin を入れるか（個人の選択）や、WSL + 1Password
# 環境での SSH→HTTPS 迂回（GIT_CONFIG_* の設定）は持ち込まない。利用側が選択して呼ぶ。
#
# 使い方:
#   source "$BOOCH_ROOT/lib/claude.sh"
#   booch_claude_ensure                                 # 本体。outcome を stdout に 1 行返す
#   booch_claude_marketplace_ensure <owner>/<marketplace>   # 失敗時は理由を stdout に 1 行
#   booch_claude_marketplace_update_all                     #   〃（内訳が要るなら下を名前ごとに）
#   booch_claude_marketplace_update <marketplace>           #   〃
#   booch_claude_plugin_ensure <plugin>@<marketplace>   # outcome を stdout に 1 行返す
#   booch_claude_marketplaces_ensure <source>...        # 複数をまとめて。失敗だけを 1 行ずつ返す
#   booch_claude_plugins_ensure <plugin>@<marketplace>...   # 複数をまとめて。outcome を 1 行ずつ返す
#
# marketplace や plugin が複数あるなら、まとめて渡す方（booch_claude_marketplaces_ensure /
# booch_claude_plugins_ensure）を使う。一覧を取る claude の起動が個数に比例しない。
#
# booch_claude_ensure / booch_claude_plugin_ensure は導入結果を stdout にタブ区切り 1 行
# "<status>\t<old>\t<new>"（status= installed|updated|current）で返す。利用側（ジョブ）は
# これを受けて booch_result を書ける（役割分担: ヘルパー=動作、ジョブ=報告）。例:
#   IFS=$'\t' read -r status old new < <(booch_claude_plugin_ensure acme-tools@acme)
#   booch_result "  acme-tools" "$status" "$old" "$new"
#
# marketplace 系は同じ役割分担を「失敗の報告」側で行う。**成功なら無出力で 0、失敗なら理由
# 1 行を stdout に出して非 0**（CLI の全文は stderr でジョブのログに残す）。例:
#   if ! reason=$(booch_claude_marketplace_update acme); then
#     booch_result_failed "  mkt:acme" "更新失敗: $reason"
#   fi
#
# 本体の導入だけで報告が要らない場合は booch_claude_install を直接呼んでよい（出力なし）。
#
# PATH 上の claude は WSL 経由で Windows 版を拾うことがあるため、install.sh が置く
# Linux 版（既定 ~/.local/bin/claude）に固定する。BOOCH_CLAUDE_BIN で上書き可能。
#
# 依存: curl, Claude Code（導入後）。
#
# テスト用の継ぎ目（seam）:
#   booch_claude_run <args...>     固定した claude バイナリを実行（read/write 共通）
#   booch_claude_install_script    本体インストーラ（install.sh）の実行

# runner の bash -c 子（ジョブ）から参照できるよう export する。非 export だと
# ジョブ内で空になり、install/marketplace/plugin 操作がすべて空パスで壊れる。
: "${BOOCH_CLAUDE_BIN:=$HOME/.local/bin/claude}"
export BOOCH_CLAUDE_BIN

booch_claude_run() { "$BOOCH_CLAUDE_BIN" "$@"; }

# install.sh を temp に落としてから実行する（`curl | bash` だと curl 失敗が bash の
# 成功で隠れるため。apt.sh / github.sh / uv.sh と同じ方針）。
booch_claude_install_script() {
  local tmp; tmp=$(mktemp)
  # 発火時に自身を解除し、RETURN トラップが呼び出し元へ漏れて再発火するのを防ぐ
  # （呼び出し元の set -u 下で解放済みローカル変数を踏んで落ちないように）。
  trap 'rm -f "${tmp:-}"; trap - RETURN' RETURN
  curl -fsSL https://claude.ai/install.sh -o "$tmp" || return 1
  bash "$tmp" || return 1
}

booch_claude_installed_version() {
  [ -x "$BOOCH_CLAUDE_BIN" ] || return 0
  # head -1 だと pipefail 下で SIGPIPE(141) になりうるので、awk で全消費して 1 行目を出す。
  booch_claude_run --version 2>/dev/null | awk 'NR==1{print}'
}

# 本体を導入/更新する（PATH の Windows 版でなく固定バイナリに対して行う）。
# 既存なら自己更新、失敗時はインストーラで入れ直す。未導入ならインストーラで導入。
# 最後に固定パスで実行可能になっていることまで確認する（uv.sh と同方針）。
booch_claude_install() {
  if [ ! -x "$BOOCH_CLAUDE_BIN" ]; then
    booch_claude_install_script || return 1
  else
    booch_claude_run update >/dev/null 2>&1 || booch_claude_install_script || return 1
  fi
  [ -x "$BOOCH_CLAUDE_BIN" ] || {
    echo "claude: 導入後も見つかりません: $BOOCH_CLAUDE_BIN" >&2
    return 1
  }
}

# `claude --version` は "2.1.220 (Claude Code)" のように版の後ろに製品名が付く。報告用に
# 版だけを残す（プラグインの版表示と粒度を揃える）。doctor 等が使う
# booch_claude_installed_version は生の 1 行のままにし、ここでは加工しない。
_booch_claude_ver_short() { # version-line
  local v=$1
  v=${v#"${v%%[![:space:]]*}"}   # 先頭空白除去
  printf '%s' "${v%%[[:space:]]*}"
}

# 本体を導入/更新し、結果を stdout にタブ区切り 1 行 "<status>\t<old>\t<new>"
# （status= installed|updated|current）で返す（booch_claude_plugin_ensure と同じ契約）。
# 版は導入の前後で取り直す。後だけ見ると更新が current に潰れ、サマリーに版の変化が
# 出ない（本体だけプラグインと非対称になる）。
# 導入コマンド（claude update / インストーラ）の出力は stdout の outcome 行に混ざらない
# よう stderr へ寄せる（ジョブのログには残る）。install 失敗は非 0 を返し outcome は出さない。
booch_claude_ensure() { # -> "<status>\t<old>\t<new>"
  local old new status
  old=$(_booch_claude_ver_short "$(booch_claude_installed_version)")
  booch_claude_install >&2 || return 1
  new=$(_booch_claude_ver_short "$(booch_claude_installed_version)")
  if [ -z "$old" ]; then
    status=installed
  elif [ "$old" != "$new" ]; then
    status=updated
  else
    status=current
  fi
  printf '%s\t%s\t%s\n' "$status" "$old" "$new"
}

# claude の出力から、サマリーの failed 行に載せる 1 行の理由を作る。CLI の出力書式に
# 依存する処理なので、利用側（ジョブ）ではなくここに置く（"❯" / "Version:" 行の解析と同じ層）。
#   - 空白と改行を潰して 1 行にする（結果ファイルは 1 行 1 レコード）
#   - claude は進捗と結果を同じ行に吐くので、失敗マーカー（✘）以降を本文とみなして前を落とす。
#     マーカーが無ければ何も削らない（書式が変わっても壊れず、切り詰めだけが効く）
#   - 長すぎるとサマリーが読めないので max 文字で切る（全文は stderr 経由でログに残る）
_booch_claude_reason() { # message [max]
  local msg max=${2:-140}
  msg=$(printf '%s' "$1" | tr -s '[:space:]' ' ')
  msg=${msg#*✘ }
  msg=${msg# }; msg=${msg% }
  [ "${#msg}" -le "$max" ] || msg="${msg:0:$max}…"
  printf '%s\n' "$msg"
}

# claude を実行し、**成功なら無出力で 0、失敗なら理由 1 行を stdout に出して非 0** を返す。
# 全文は stderr へ流してジョブのログに残す（握り潰さない。>/dev/null で捨てると
# 「marketplace が参照できない」ことに気付けないままプラグインが古い版で凍結する）。
# 利用側は `if ! reason=$(...); then booch_result_failed "$label" "$reason"; fi` と書ける
# ——「動作＝ヘルパー / 報告＝ジョブ」の役割分担（booch_claude_plugin_ensure と同じ）。
_booch_claude_run_reported() { # claude-args...
  local out rc=0
  out=$(booch_claude_run "$@" 2>&1) || rc=$?
  [ -z "$out" ] || printf '%s\n' "$out" >&2
  [ "$rc" -eq 0 ] && return 0
  _booch_claude_reason "$out"
  return "$rc"
}

# marketplace を冪等に追加する。list の "Source: GitHub (owner/repo)" に source が
# 出るので、"(owner/repo)" を括弧ごと固定文字列照合して未登録なら add する
# （括弧を含めることで foo/bar が (foo/bar-baz) を誤検出しない）。
# 失敗時は理由 1 行を stdout に出して非 0（_booch_claude_run_reported の契約）。
booch_claude_marketplace_ensure() { # source (owner/repo)
  local src=$1
  if booch_claude_run plugin marketplace list 2>/dev/null | grep -qF "($src)"; then
    return 0
  fi
  _booch_claude_run_reported plugin marketplace add "$src"
}

# 複数の marketplace をまとめて冪等に追加する。登録済みの一覧を取る claude の起動は 1 回で済む。
# 追加に失敗したものだけを "<source>\t<理由>" で stdout に 1 行ずつ出し、残りを続ける。
# 1 つでも失敗があれば最後に非 0 を返す。
booch_claude_marketplaces_ensure() { # source...
  [ "$#" -gt 0 ] || return 0
  local list src reason rc=0
  list=$(booch_claude_run plugin marketplace list 2>/dev/null) || true
  for src in "$@"; do
    case "$list" in *"($src)"*) continue ;; esac
    if ! reason=$(_booch_claude_run_reported plugin marketplace add "$src"); then
      printf '%s\t%s\n' "$src" "$reason"
      rc=1
    fi
  done
  return "$rc"
}

# marketplace を 1 つ更新する。**どれが失敗したかを報告したい呼び出し側は、update_all では
# なくこちらを名前ごとに呼ぶ**（update_all は 1 つでも壊れていれば非 0 になるが、内訳は
# 呼び出し側から判別できない）。失敗時は理由 1 行を stdout に出して非 0。
booch_claude_marketplace_update() { # name
  _booch_claude_run_reported plugin marketplace update "$1"
}

# 全 marketplace を最新化する（plugin 更新の前に呼ぶ）。失敗時は理由 1 行を stdout に出して
# 非 0。内訳が要るなら、これが非 0 を返したときだけ booch_claude_marketplace_update を
# 名前ごとに回す（正常時は claude 1 起動で済む）。
booch_claude_marketplace_update_all() {
  _booch_claude_run_reported plugin marketplace update
}

# plugin が導入済みか。list の "❯ <plugin@source>" 行の id を完全一致で判定する
# （非アンカー部分一致だと @foo が @foo2 を誤検出するため awk で第 2 フィールド一致）。
booch_claude_plugin_installed() { # plugin@source
  _booch_claude_plugin_in_list "$(booch_claude_run plugin list 2>/dev/null)" "$1"
}
_booch_claude_plugin_in_list() { # plugin-list-output plugin@source
  awk -v p="$2" '$1=="❯" && $2==p {found=1} END{exit !found}' <<< "$1"
}

# plugin の導入バージョン。"❯" 行で対象ブロックかを判定（別ブロックに入ったら解除）し、
# 対象ブロック内の最初の "Version:" 行の値を返す（Version 行が無いブロックで次の版を拾わない）。
booch_claude_plugin_version() { # plugin@source
  _booch_claude_plugin_version_in_list "$(booch_claude_run plugin list 2>/dev/null)" "$1"
}
_booch_claude_plugin_version_in_list() { # plugin-list-output plugin@source
  awk -v p="$2" '
    $1=="❯" { found = ($2==p) }
    found && $1=="Version:" { print $2; exit }
  ' <<< "$1"
}

# plugin を冪等に用意する。導入済みなら update（失敗は致命でない）、未導入なら install。
# 導入結果を stdout にタブ区切り 1 行 "<status>\t<old>\t<new>"
# （status= installed|updated|current）で返し、呼び出し側が booch_result を書けるようにする。
# install 失敗は従来どおり非 0 を返す（出力は出さない）。update 失敗は許容し、版が変わら
# なければ current として報告する。
# **導入コマンドの出力は stderr へ寄せる**（booch_claude_ensure と同じ規約）。stdout は
# outcome 行だけの契約なので、install の進捗表示が混ざると呼び出し側の
# `out=$(booch_claude_plugin_ensure ...)` がそれごと取り込み、status に化けてサマリー行が
# 壊れる（新規 install のときだけ起きる。update は元から >/dev/null）。ログには stderr で残る。
booch_claude_plugin_ensure() { # plugin@source -> "<status>\t<old>\t<new>"
  local plugin=$1 old new status
  if booch_claude_plugin_installed "$plugin"; then
    old=$(booch_claude_plugin_version "$plugin")
    booch_claude_run plugin update "$plugin" >/dev/null 2>&1 || true
    new=$(booch_claude_plugin_version "$plugin")
    if [ "$old" = "$new" ]; then status=current; else status=updated; fi
  else
    old=""
    booch_claude_run plugin install "$plugin" >&2 || return 1
    new=$(booch_claude_plugin_version "$plugin")
    status=installed
  fi
  printf '%s\t%s\t%s\n' "$status" "$old" "$new"
}

# `plugin list` の出力。失敗したら 1 回だけ取り直し、それでも失敗なら非 0（理由は stderr に出る）。
# まとめて処理する側は 1 回の一覧で全 plugin を判定するので、一時的な失敗の影響が全件に及ぶ。
_booch_claude_plugin_list_output() {
  local out
  out=$(booch_claude_run plugin list) || out=$(booch_claude_run plugin list) || return 1
  printf '%s\n' "$out"
}

# 複数の plugin をまとめて冪等に用意する。1 個ずつの booch_claude_plugin_ensure は plugin ごとに
# `plugin list` を 3 回起動するので、個数が増えると claude の起動時間が大半になる。こちらは一覧を
# 導入/更新の前後で 1 回ずつだけ取る。更新の確認（plugin update）は省かず、全 plugin に対して行う。
# 結果は引数の順に 1 行ずつ "<plugin@source>\t<status>\t<old>\t<new>" で stdout に出す
# （status= installed|updated|current|failed）。install に失敗した plugin は failed の行にして残りを
# 続け、1 つでも failed があれば最後に非 0 を返す。update 失敗の扱いと、導入コマンドの出力を
# stderr へ寄せる規約は booch_claude_plugin_ensure と同じ。
# plugin 同士は並列にしない（同じ config dir の導入記録を書き換えるため）。
# 一覧の取得に失敗したら、全 plugin を failed の行にして非 0 を返す（空の一覧と同じに扱うと、
# 導入済みを未導入と取り違えたり、版が空に変わったと報告したりする）。更新前の一覧が取れない
# ときは、導入も更新もしない。
booch_claude_plugins_ensure() { # plugin@source... -> "<plugin@source>\t<status>\t<old>\t<new>"
  [ "$#" -gt 0 ] || return 0
  local before after plugin old new status rc=0
  local -A failed=()
  if ! before=$(_booch_claude_plugin_list_output); then
    printf '%s\tfailed\t\t\n' "$@"
    return 1
  fi
  for plugin in "$@"; do
    if _booch_claude_plugin_in_list "$before" "$plugin"; then
      booch_claude_run plugin update "$plugin" >/dev/null 2>&1 || true
    else
      booch_claude_run plugin install "$plugin" >&2 || { failed[$plugin]=1; rc=1; }
    fi
  done
  if ! after=$(_booch_claude_plugin_list_output); then
    printf '%s\tfailed\t\t\n' "$@"
    return 1
  fi
  for plugin in "$@"; do
    old=""; new=""
    if [ -n "${failed[$plugin]:-}" ]; then
      status=failed
    else
      new=$(_booch_claude_plugin_version_in_list "$after" "$plugin")
      if _booch_claude_plugin_in_list "$before" "$plugin"; then
        old=$(_booch_claude_plugin_version_in_list "$before" "$plugin")
        if [ "$old" = "$new" ]; then status=current; else status=updated; fi
      else
        status=installed
      fi
    fi
    printf '%s\t%s\t%s\t%s\n' "$plugin" "$status" "$old" "$new"
  done
  return "$rc"
}

# --- 列挙・削除・MCP 登録のプリミティブ（autoremove / MCP 再登録で使う）---------------
# plugin list / marketplace list は先頭に "❯" マーカー付きで name が 2 列目に出る。その name
# だけを 1 行ずつ返す共通パーサ（"❯" は UTF-8 の e2 9d af）。CLI 出力書式に依存する薄い層で、
# 利用側の autoremove / 診断がこの 1 箇所を共有する（各所で同じ awk を書かない）。
#
# 拾うのは**最初の節**の行だけ。出力はインデントの無い見出し（"Installed plugins:" /
# "Configured marketplaces:"）で節に分かれ、最初の節が導入済み・登録済みの一覧になる。後ろの節には
# 未登録のものも並ぶ（marketplace list の "From claude.ai:" は、アカウントから追加できる
# marketplace を "not added" で出す）。全節を拾うと、未登録のものを登録済みと数え、autoremove が
# 消しても毎回候補に戻る。見出しの文言には依存せず、2 つ目の見出しが来たら打ち切る。見出しの無い
# 出力（古い CLI）は全体が 1 つの節として扱われる。
_booch_claude_marked_names() { # claude-subcommand...
  booch_claude_run "$@" 2>/dev/null | awk '
    /^[^ \t]/          { if (++sections > 1) exit }
    $1=="\xe2\x9d\xaf" { print $2 }
  '
}

# 導入済みプラグイン名（plugin@source）を 1 行ずつ返す。`--json` の scope で判定し、セッション限定
# （`session`）のものは除く。`--plugin-dir` / `--plugin-url` や環境変数 CLAUDE_CODE_PLUGIN_DIRS で
# 読み込まれたプラグインは config dir に導入されたものではなく、表示用の出力では
# "Session-only plugins" の節に並ぶ。導入済みが 0 件だとその節が最初の節になり、「最初の節だけ」を
# 読む表示用の解析では除けない。jq が無いか `--json` を持たない古い CLI のときだけ表示用の出力から拾う。
#
# Claude Code 本体に同梱の組込みプラグイン（`<name>@builtin`）も除く。`--json` は組込みも
# `scope: "user"` で返すので scope では区別できず、`plugin uninstall` は "not installed" で失敗する。
# 数えると autoremove が消せない候補を毎回出す。表示用の出力でも、導入済みが 0 件だと
# "Built-in plugins" の節が最初の節になりうるので、どちらの経路でも id の接尾辞で落とす。
booch_claude_plugin_list() {
  local json
  if command -v jq >/dev/null 2>&1 &&
    json=$(booch_claude_run plugin list --json 2>/dev/null) && [ -n "$json" ]; then
    printf '%s\n' "$json" | jq -r '.[] | select(.scope != "session") | .id'
  else
    _booch_claude_marked_names plugin list
  fi | awk '!/@builtin$/'
}

# プラグインをアンインストールする（成功で 0）。
booch_claude_plugin_uninstall() { # plugin@source
  booch_claude_run plugin uninstall "$1" >/dev/null 2>&1
}

# 登録済み marketplace 名を 1 行ずつ返す。`--json` は利用者が add したものだけを返す。表示用の
# 出力は組込み（"Source: Built in"）も最初の節に並べるので、それを数えると autoremove が毎回
# リスト外として候補に出す。jq が無いか `--json` を持たない古い CLI のときだけ表示用の出力から拾う。
booch_claude_marketplace_list() {
  local json
  if command -v jq >/dev/null 2>&1 &&
    json=$(booch_claude_run plugin marketplace list --json 2>/dev/null); then
    printf '%s\n' "$json" | jq -r '.[].name'
  else
    _booch_claude_marked_names plugin marketplace list
  fi
}

# marketplace を登録解除する（clone ディレクトリも消える。成功で 0）。
booch_claude_marketplace_remove() { # name
  booch_claude_run plugin marketplace remove "$1" >/dev/null 2>&1
}

# user スコープ MCP を冪等登録する（remove → add で定義変更に追従）。対話用シェル関数ラッパー
# （1Password 未到達で本体を起動しない等）を迂回するため booch_claude_run（固定バイナリ直叩き）
# で行う。プロビジョニングを実行時トークンに依存させないための設計。
#   引数: <name> <claude mcp add に渡す残りの引数...>（-e KEY=val / -- cmd args 等）。成功で 0。
booch_claude_mcp_ensure() { # name mcp-add-args...
  local name=$1; shift
  # remove は未登録サーバーに exit 1 を返す。set -e 下の呼び出しでも初回登録（未存在→add）が
  # 中断しないよう握る。
  booch_claude_run mcp remove -s user "$name" >/dev/null 2>&1 || true
  booch_claude_run mcp add -s user "$name" "$@" >/dev/null 2>&1
}

# user スコープ MCP 名を 1 行ずつ返す（既定 ~/.claude.json の mcpServers キー）。jq 必須で、
# jq / ファイルが無ければ無出力（呼び出し側は空を「対象なし」として扱える）。
booch_claude_mcp_list() { # [claude_json]
  local cj=${1:-$HOME/.claude.json}
  [ -f "$cj" ] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  jq -r '.mcpServers // {} | keys[]' "$cj" 2>/dev/null
}

# user スコープ MCP を登録解除する（成功で 0）。
booch_claude_mcp_remove() { # name
  booch_claude_run mcp remove -s user "$1" >/dev/null 2>&1
}

# autoremove plan の Claude 系 kind（plugin / marketplace / mcpserver）を削除する。パス検証が
# 要る利用側固有の kind（marketplace clone 残渣 / 壊れ symlink 等）は扱わず、2 を返して呼び出し側へ
# 委ねる（安全な削除の責任分界。0=削除実行 / 1=削除失敗 / 2=非対象 kind）。
booch_claude_autoremove_apply() { # kind id
  case "$1" in
    plugin)      booch_claude_plugin_uninstall "$2" ;;
    marketplace) booch_claude_marketplace_remove "$2" ;;
    mcpserver)   booch_claude_mcp_remove "$2" ;;
    *) return 2 ;;
  esac
}
