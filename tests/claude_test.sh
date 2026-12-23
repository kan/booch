#!/usr/bin/env bash
# lib/claude.sh のユニットテスト。claude 実行（booch_claude_run）を canned 出力/捕捉に
# 差し替え、install/marketplace/plugin の冪等ロジックを検証する（実 claude 不要）。

# stub（booch_claude_run 等の再定義）は間接呼び出しで shellcheck から到達不能に見える
# shellcheck disable=SC2317,SC2329

TESTS_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
BOOCH_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
export BOOCH_ROOT

# shellcheck source=tests/lib.sh
source "$TESTS_DIR/lib.sh"
# shellcheck source=lib/claude.sh
source "$BOOCH_ROOT/lib/claude.sh"

# --- 本体 install ---
test_claude_install_runs_script_when_absent() {
  local d; d=$(mktemp -d); BOOCH_CLAUDE_BIN="$d/claude"
  local script_called=0
  # 導入後検証を通すため、インストーラ stub は実際にバイナリを作る。
  booch_claude_install_script() { script_called=1; printf '#!/bin/sh\n' > "$BOOCH_CLAUDE_BIN"; chmod +x "$BOOCH_CLAUDE_BIN"; }
  booch_claude_install
  rm -rf "$d"
  assert_eq "1" "$script_called" "未導入ならインストーラ実行"
}
# インストーラが成功扱いでもバイナリが無ければ install は失敗（導入後検証の回帰ガード）。
test_claude_install_fails_if_missing_after_script() {
  BOOCH_CLAUDE_BIN="/nonexistent/claude"
  booch_claude_install_script() { :; }   # "成功" だが何も作らない
  local rc; if booch_claude_install 2>/dev/null; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
}
test_claude_install_updates_when_present() {
  local d; d=$(mktemp -d); BOOCH_CLAUDE_BIN="$d/claude"
  printf '#!/bin/sh\n' > "$BOOCH_CLAUDE_BIN"; chmod +x "$BOOCH_CLAUDE_BIN"
  local script_called=0 update_cap=""
  booch_claude_install_script() { script_called=1; }
  booch_claude_run() { update_cap="$*"; return 0; }
  booch_claude_install
  rm -rf "$d"
  assert_eq "0" "$script_called" "導入済みならインストーラを呼ばない"
  assert_eq "update" "$update_cap"
}
test_claude_install_falls_back_when_update_fails() {
  local d; d=$(mktemp -d); BOOCH_CLAUDE_BIN="$d/claude"
  printf '#!/bin/sh\n' > "$BOOCH_CLAUDE_BIN"; chmod +x "$BOOCH_CLAUDE_BIN"
  local script_called=0
  booch_claude_install_script() { script_called=1; }
  booch_claude_run() { return 1; }   # update 失敗
  booch_claude_install
  rm -rf "$d"
  assert_eq "1" "$script_called" "update 失敗ならインストーラで入れ直す"
}

# --- installed_version ---
test_claude_installed_version() {
  local d; d=$(mktemp -d); BOOCH_CLAUDE_BIN="$d/claude"
  printf '#!/bin/sh\necho "2.1.195 (Claude Code)"\n' > "$BOOCH_CLAUDE_BIN"; chmod +x "$BOOCH_CLAUDE_BIN"
  assert_eq "2.1.195 (Claude Code)" "$(booch_claude_installed_version)"
  rm -rf "$d"
}
test_claude_installed_version_empty_when_absent() {
  BOOCH_CLAUDE_BIN="/nonexistent/claude"
  assert_eq "" "$(booch_claude_installed_version)"
}

# --- 本体 ensure（outcome 行）---
# 版は状態ファイルで表現する（fake claude が実行時にそれを読む）。install stub が
# その版を書き換えることで「更新された / されなかった」を作り分ける。
_claude_ensure_fixture() { # dir version
  BOOCH_CLAUDE_BIN="$1/claude"
  printf '%s' "$2" > "$1/version"
  printf '#!/bin/sh\ncat "%s/version"\n' "$1" > "$BOOCH_CLAUDE_BIN"
  chmod +x "$BOOCH_CLAUDE_BIN"
}

# 導入で版が上がれば "updated\t<old>\t<new>"（前後で版を取り直している回帰ガード）。
test_claude_ensure_outputs_updated() {
  local d; d=$(mktemp -d); _claude_ensure_fixture "$d" "2.1.195 (Claude Code)"
  booch_claude_install() { printf '2.1.220 (Claude Code)' > "$d/version"; }
  local out; out=$(booch_claude_ensure)
  rm -rf "$d"
  assert_eq "$(printf 'updated\t2.1.195\t2.1.220')" "$out"
}

# 版が変わらなければ "current\t<v>\t<v>"。
test_claude_ensure_outputs_current_when_unchanged() {
  local d; d=$(mktemp -d); _claude_ensure_fixture "$d" "2.1.220 (Claude Code)"
  booch_claude_install() { :; }
  local out; out=$(booch_claude_ensure)
  rm -rf "$d"
  assert_eq "$(printf 'current\t2.1.220\t2.1.220')" "$out"
}

# 未導入からの導入は "installed\t\t<new>"（old は空）。
test_claude_ensure_outputs_installed_when_absent() {
  local d; d=$(mktemp -d); BOOCH_CLAUDE_BIN="$d/claude"
  booch_claude_install() { _claude_ensure_fixture "$d" "2.1.220 (Claude Code)"; }
  local out; out=$(booch_claude_ensure)
  rm -rf "$d"
  assert_eq "$(printf 'installed\t\t2.1.220')" "$out"
}

# install 失敗は非 0 を返し outcome 行は出さない（呼び出し側が failed を書けるように）。
test_claude_ensure_install_failure_returns_error_without_output() {
  BOOCH_CLAUDE_BIN="/nonexistent/claude"
  booch_claude_install() { return 1; }
  local out rc
  if out=$(booch_claude_ensure 2>/dev/null); then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  assert_eq "" "$out" "失敗時は outcome を出さない"
}

# 導入コマンドの出力は stderr へ寄せ、stdout の outcome 行に混ぜない
# （混ざると利用側の "<status>\t<old>\t<new>" パースが壊れる）。
test_claude_ensure_install_output_does_not_pollute_stdout() {
  local d; d=$(mktemp -d); _claude_ensure_fixture "$d" "2.1.220 (Claude Code)"
  booch_claude_install() { echo "installing..."; }
  local out; out=$(booch_claude_ensure 2>/dev/null)
  rm -rf "$d"
  assert_eq "$(printf 'current\t2.1.220\t2.1.220')" "$out"
}

# runner の bash -c 子（ジョブ）に伝わるよう BOOCH_CLAUDE_BIN は export されている。
test_claude_bin_is_exported() {
  assert_eq "$BOOCH_CLAUDE_BIN" "$(bash -c 'printf %s "${BOOCH_CLAUDE_BIN:-UNSET}"')"
}

# --- marketplace ---
# marketplace 系は実処理を _booch_claude_run_reported（コマンド置換で出力を捕まえる）に
# 通すため、stub の引数記録は**変数ではなくファイル**へ書く（サブシェルでの代入は親へ
# 戻らない）。以降の marketplace テストは $CAP_FILE を使う。
_mkt_cap_file() { CAP_FILE=$(mktemp); }
_mkt_cap() { printf '%s' "$*" > "$CAP_FILE"; }
_mkt_captured() { cat "$CAP_FILE"; }

test_claude_marketplace_ensure_skips_when_present() {
  _mkt_cap_file
  booch_claude_run() {
    case "$*" in
      "plugin marketplace list") printf '  ❯ acme\n    Source: GitHub (acme/claude-plugin)\n' ;;
      *) _mkt_cap "$@" ;;
    esac
  }
  booch_claude_marketplace_ensure acme/claude-plugin
  assert_eq "" "$(_mkt_captured)" "登録済みなら add しない"
}
test_claude_marketplace_ensure_adds_when_absent() {
  _mkt_cap_file
  booch_claude_run() {
    case "$*" in
      "plugin marketplace list") printf '  ❯ other\n    Source: GitHub (foo/bar)\n' ;;
      *) _mkt_cap "$@" ;;
    esac
  }
  booch_claude_marketplace_ensure acme/claude-plugin
  assert_eq "plugin marketplace add acme/claude-plugin" "$(_mkt_captured)"
}
# 部分一致の誤検出ガード: foo/bar は (foo/bar-baz) にマッチせず add する。
test_claude_marketplace_ensure_adds_when_only_substring_present() {
  _mkt_cap_file
  booch_claude_run() {
    case "$*" in
      "plugin marketplace list") printf '  ❯ baz\n    Source: GitHub (foo/bar-baz)\n' ;;
      *) _mkt_cap "$@" ;;
    esac
  }
  booch_claude_marketplace_ensure foo/bar
  assert_eq "plugin marketplace add foo/bar" "$(_mkt_captured)"
}
test_claude_marketplace_update_all_invokes_update() {
  _mkt_cap_file
  booch_claude_run() { _mkt_cap "$@"; }
  booch_claude_marketplace_update_all
  assert_eq "plugin marketplace update" "$(_mkt_captured)"
}
test_claude_marketplace_update_invokes_update_with_name() {
  _mkt_cap_file
  booch_claude_run() { _mkt_cap "$@"; }
  booch_claude_marketplace_update acme
  assert_eq "plugin marketplace update acme" "$(_mkt_captured)"
}
# 更新失敗（marketplace が消えた等）は rc として呼び出し側へ伝える。握り潰すと
# 「どの marketplace が壊れているか」を報告できない。
test_claude_marketplace_update_propagates_failure() {
  booch_claude_run() { return 1; }
  local rc=0
  booch_claude_marketplace_update acme >/dev/null || rc=$?
  assert_eq 1 "$rc"
}
test_claude_marketplace_update_all_propagates_failure() {
  booch_claude_run() { return 1; }
  local rc=0
  booch_claude_marketplace_update_all >/dev/null || rc=$?
  assert_eq 1 "$rc"
}
# 失敗時は理由 1 行を stdout に返し（呼び出し側が booch_result_failed へ渡せる）、
# 全文は stderr でジョブのログに残す。成功時の stdout は空のまま。
test_claude_marketplace_update_reports_reason_on_stdout() {
  booch_claude_run() { echo "Failed to refresh marketplace 'acme': gone"; return 1; }
  local reason
  reason=$(booch_claude_marketplace_update acme 2>/dev/null) || true
  assert_eq "Failed to refresh marketplace 'acme': gone" "$reason"
}
test_claude_marketplace_update_keeps_full_output_on_stderr() {
  booch_claude_run() { echo "1 marketplace could not be refreshed: acme"; return 1; }
  local err
  err=$(booch_claude_marketplace_update acme 2>&1 >/dev/null) || true
  assert_eq "1 marketplace could not be refreshed: acme" "$err"
}
test_claude_marketplace_update_silent_on_success() {
  booch_claude_run() { return 0; }
  local out
  out=$(booch_claude_marketplace_update acme 2>/dev/null)
  assert_eq "" "$out" "成功時は stdout に何も出さない"
}
# 進捗と結果を同じ行に吐く claude の書式から、✘ 以降だけを理由として拾う。
test_claude_reason_strips_progress_prefix() {
  local r
  r=$(_booch_claude_reason "Updating marketplace: acme...✘ Failed to update: gone")
  assert_eq "Failed to update: gone" "$r"
}
# マーカーが無い書式でも壊れない（切り詰めだけが効く）。
test_claude_reason_without_marker_is_collapsed() {
  local r
  r=$(_booch_claude_reason $'error: cannot reach\n  the registry')
  assert_eq "error: cannot reach the registry" "$r"
}
test_claude_reason_truncates_to_max() {
  local r
  r=$(_booch_claude_reason "aaaaaaaaaa" 4)
  assert_eq "aaaa…" "$r"
}

# --- plugin 判定 / バージョン ---
test_claude_plugin_installed_true() {
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ acme-tools@acme\n    Version: 1.72.0\n' ;; esac; }
  local rc; if booch_claude_plugin_installed acme-tools@acme; then rc=0; else rc=$?; fi
  assert_status 0 "$rc"
}
test_claude_plugin_installed_false() {
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ other@x\n    Version: 1.0.0\n' ;; esac; }
  local rc; if booch_claude_plugin_installed acme-tools@acme; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
}
# 別 marketplace の同名 plugin（@acme2）を @acme と誤検出しない（id 完全一致）。
test_claude_plugin_installed_no_cross_marketplace_match() {
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ acme-tools@acme2\n    Version: 9.9.9\n' ;; esac; }
  local rc; if booch_claude_plugin_installed acme-tools@acme; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
}
test_claude_plugin_version_reads_following_version_line() {
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ acme-tools@acme\n    Version: 1.72.0\n  ❯ codex@openai-codex\n    Version: 1.0.5\n' ;;
    esac
  }
  assert_eq "1.72.0" "$(booch_claude_plugin_version acme-tools@acme)"
  assert_eq "1.0.5"  "$(booch_claude_plugin_version codex@openai-codex)"
}
# 対象ブロックに Version 行が無ければ、次ブロックの版を拾わず空を返す。
test_claude_plugin_version_empty_when_no_version_line() {
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ broken@x\n    Status: error\n  ❯ other@y\n    Version: 9.9.9\n' ;;
    esac
  }
  assert_eq "" "$(booch_claude_plugin_version broken@x)"
}

# --- plugin_ensure ---
test_claude_plugin_ensure_installs_when_absent() {
  local cap=""
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ other@x\n' ;; *) cap="$*" ;; esac; }
  booch_claude_plugin_ensure acme-tools@acme
  assert_eq "plugin install acme-tools@acme" "$cap"
}
test_claude_plugin_ensure_updates_when_present() {
  local cap=""
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ acme-tools@acme\n' ;; *) cap="$*" ;; esac; }
  booch_claude_plugin_ensure acme-tools@acme
  assert_eq "plugin update acme-tools@acme" "$cap"
}
# 導入済み plugin の update が失敗しても ensure は成功（|| true の許容）。
test_claude_plugin_ensure_tolerates_update_failure() {
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ acme-tools@acme\n' ;;
      *) return 1 ;;   # update 失敗
    esac
  }
  local rc; if booch_claude_plugin_ensure acme-tools@acme >/dev/null; then rc=0; else rc=$?; fi
  assert_status 0 "$rc"
}

# --- plugin_ensure の outcome 出力（呼び出し側が booch_result を書けるよう stdout で返す） ---
# 版判定の booch_claude_run は pipeline 経由（サブシェル）で呼ばれカウンタが持てないため、
# install/update の前後状態は temp ファイルで表現する（list はその時点の状態を反映する）。
# 未導入なら install 後に "installed\t\t<new>" を返す。
test_claude_plugin_ensure_outputs_installed() {
  local sf; sf=$(mktemp); : > "$sf"   # 空 = 未導入
  booch_claude_run() {
    case "$*" in
      "plugin list")
        if [ -s "$sf" ]; then printf '  ❯ acme-tools@acme\n    Version: %s\n' "$(cat "$sf")"
        else printf '  ❯ other@x\n'; fi ;;
      "plugin install acme-tools@acme") printf '2.0.0' > "$sf" ;;
    esac
  }
  local out; out=$(booch_claude_plugin_ensure acme-tools@acme)
  rm -f "$sf"
  assert_eq "$(printf 'installed\t\t2.0.0')" "$out"
}

# 回帰ガード: install が進捗を stdout に書いても outcome 行に混ざらない（stderr へ寄せる）。
# 混ざると status が進捗表示ごと取り込まれ、呼び出し側のサマリー行が壊れる（新規 install のみ）。
test_claude_plugin_ensure_installed_outcome_excludes_install_output() {
  local sf; sf=$(mktemp); : > "$sf"
  booch_claude_run() {
    case "$*" in
      "plugin list")
        if [ -s "$sf" ]; then printf '  ❯ acme-tools@acme\n    Version: %s\n' "$(cat "$sf")"
        else printf '  ❯ other@x\n'; fi ;;
      "plugin install acme-tools@acme")
        printf 'Installing plugin "acme-tools@acme"...done\n'   # CLI の進捗表示（stdout）
        printf '2.0.0' > "$sf" ;;
    esac
  }
  local out; out=$(booch_claude_plugin_ensure acme-tools@acme 2>/dev/null)
  rm -f "$sf"
  assert_eq "$(printf 'installed\t\t2.0.0')" "$out"
}

# 導入済みで版が変われば "updated\t<old>\t<new>"（update が状態ファイルの版を上げる）。
test_claude_plugin_ensure_outputs_updated() {
  local sf; sf=$(mktemp); printf '1.0.0' > "$sf"
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ acme-tools@acme\n    Version: %s\n' "$(cat "$sf")" ;;
      "plugin update acme-tools@acme") printf '1.1.0' > "$sf" ;;
      *) : ;;
    esac
  }
  local out; out=$(booch_claude_plugin_ensure acme-tools@acme)
  rm -f "$sf"
  assert_eq "$(printf 'updated\t1.0.0\t1.1.0')" "$out"
}

# 導入済みで版が変わらなければ "current\t<v>\t<v>"。
test_claude_plugin_ensure_outputs_current_when_unchanged() {
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ acme-tools@acme\n    Version: 3.0.0\n' ;;
      *) : ;;
    esac
  }
  assert_eq "$(printf 'current\t3.0.0\t3.0.0')" "$(booch_claude_plugin_ensure acme-tools@acme)"
}

# install 失敗は非 0 を返し、outcome 行は出さない（従来の失敗伝播を保つ）。
test_claude_plugin_ensure_install_failure_returns_error_without_output() {
  booch_claude_run() {
    case "$*" in
      "plugin list") printf '  ❯ other@x\n' ;;   # 未導入
      *) return 1 ;;                              # install 失敗
    esac
  }
  local out rc
  if out=$(booch_claude_plugin_ensure acme-tools@acme 2>/dev/null); then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  assert_eq "" "$out" "失敗時は outcome を出さない"
}

# --- 複数をまとめて用意する版 ---
# 引数の順に outcome を出し、install の失敗は failed の行にして残りを続ける。一覧の取得は
# 個数によらず前後 1 回ずつ（個数に比例させない、がこの関数の目的なので回数も固定する）。
test_claude_plugins_ensure_reports_each_and_lists_twice() {
  local d; d=$(mktemp -d)
  printf '1.0.0' > "$d/up@m"; printf '3.0.0' > "$d/same@m"
  booch_claude_run() {
    local f
    printf '%s\n' "$*" >> "$d/calls"
    case "$*" in
      "plugin list")
        for f in "$d"/*@m; do printf '  ❯ %s\n    Version: %s\n' "${f##*/}" "$(cat "$f")"; done ;;
      "plugin update up@m") printf '1.1.0' > "$d/up@m" ;;
      "plugin install new@m") echo "Installing..."; printf '2.0.0' > "$d/new@m" ;;
      "plugin install bad@m") return 1 ;;
    esac
  }
  local out rc calls
  if out=$(booch_claude_plugins_ensure bad@m up@m new@m same@m 2>/dev/null); then rc=0; else rc=$?; fi
  calls=$(cat "$d/calls"); rm -rf "$d"
  assert_status 1 "$rc" "failed があれば非 0"
  assert_eq "$(printf 'bad@m\tfailed\t\t\nup@m\tupdated\t1.0.0\t1.1.0\nnew@m\tinstalled\t\t2.0.0\nsame@m\tcurrent\t3.0.0\t3.0.0')" "$out"
  assert_eq "2" "$(grep -c '^plugin list$' <<< "$calls")" "plugin list の起動回数"
  assert_contains "$calls" "plugin update same@m" "版が同じ plugin も更新を確認する"
}
# update の失敗は許容し（current）、全体も成功のまま。
test_claude_plugins_ensure_tolerates_update_failure() {
  booch_claude_run() {
    case "$*" in "plugin list") printf '  ❯ a@m\n    Version: 1.0.0\n' ;; *) return 1 ;; esac
  }
  local out rc
  if out=$(booch_claude_plugins_ensure a@m); then rc=0; else rc=$?; fi
  assert_status 0 "$rc"
  assert_eq "$(printf 'a@m\tcurrent\t1.0.0\t1.0.0')" "$out"
}
# 一覧の取得失敗を「何も入っていない」「版が空になった」と取り違えない。n 回目の list を失敗させる。
_claude_list_failing_at() { # calls-file n...
  local calls=$1; shift
  _FAIL_CALLS=$calls; _FAIL_AT=" $* "
  booch_claude_run() {
    printf '%s\n' "$*" >> "$_FAIL_CALLS"
    [ "$*" = "plugin list" ] || return 0
    case "$_FAIL_AT" in *" $(grep -c '^plugin list$' "$_FAIL_CALLS") "*) return 1 ;; esac
    printf '  ❯ a@m\n    Version: 1.0.0\n'
  }
}
test_claude_plugins_ensure_retries_list_once() {
  local cap; cap=$(mktemp); _claude_list_failing_at "$cap" 1 3
  assert_eq "$(printf 'a@m\tcurrent\t1.0.0\t1.0.0')" "$(booch_claude_plugins_ensure a@m)"
  rm -f "$cap"
}
test_claude_plugins_ensure_changes_nothing_when_first_list_fails() {
  local cap out rc; cap=$(mktemp); _claude_list_failing_at "$cap" 1 2
  if out=$(booch_claude_plugins_ensure a@m b@m); then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  assert_eq "$(printf 'a@m\tfailed\t\t\nb@m\tfailed\t\t')" "$out"
  assert_not_contains "$(cat "$cap")" "install" "導入済みかもしれないものを install しない"
  rm -f "$cap"
}
test_claude_plugins_ensure_reports_failed_when_last_list_fails() {
  local cap out rc; cap=$(mktemp); _claude_list_failing_at "$cap" 2 3
  if out=$(booch_claude_plugins_ensure a@m); then rc=0; else rc=$?; fi
  rm -f "$cap"
  assert_status 1 "$rc"
  assert_eq "$(printf 'a@m\tfailed\t\t')" "$out"
}
test_claude_plugins_ensure_without_args_runs_nothing() {
  booch_claude_run() { echo called; }
  assert_eq "" "$(booch_claude_plugins_ensure)"
  assert_eq "" "$(booch_claude_marketplaces_ensure)"
}
# 未登録のものだけを add し、失敗は "<source>\t<理由>" で返して残りを続ける。
# foo/bar が登録済みの (foo/bar-baz) に一致しないことも見る。
test_claude_marketplaces_ensure_adds_missing_and_reports_failures() {
  local cap; cap=$(mktemp)
  booch_claude_run() {
    printf '%s\n' "$*" >> "$cap"
    case "$*" in
      "plugin marketplace list") printf '  ❯ x\n    Source: GitHub (foo/bar-baz)\n' ;;
      "plugin marketplace add foo/bad") echo "✘ not found"; return 1 ;;
    esac
  }
  local out rc calls
  if out=$(booch_claude_marketplaces_ensure foo/bar-baz foo/bad foo/bar 2>/dev/null); then rc=0; else rc=$?; fi
  calls=$(cat "$cap"); rm -f "$cap"
  assert_status 1 "$rc"
  assert_eq "$(printf 'foo/bad\tnot found')" "$out"
  assert_eq "$(printf 'plugin marketplace list\nplugin marketplace add foo/bad\nplugin marketplace add foo/bar')" "$calls"
}

# --- 列挙・削除・MCP プリミティブ（autoremove / 再登録で使う）---
test_claude_plugin_list_returns_names() {
  booch_claude_run() { case "$*" in "plugin list") printf '  ❯ acme-tools@acme\n    Version: 1.0.0\n  ❯ codex@openai-codex\n    Version: 2.0.0\n' ;; esac; }
  assert_eq 'acme-tools@acme
codex@openai-codex' "$(booch_claude_plugin_list)"
}
# `--json` の scope で判定し、セッション限定（--plugin-dir / CLAUDE_CODE_PLUGIN_DIRS）のものを除く。
test_claude_plugin_list_excludes_session_scope() {
  booch_claude_run() {
    case "$*" in "plugin list --json")
      printf '[{"id":"acme-tools@acme","scope":"user"},{"id":"codex@openai-codex","scope":"project"},{"id":"editor-mod@inline","scope":"session"}]\n' ;; esac
  }
  assert_eq 'acme-tools@acme
codex@openai-codex' "$(booch_claude_plugin_list)"
}
# 本体同梱の組込みプラグイン（@builtin）は `--json` で scope が user でも除く（uninstall できないため）。
test_claude_plugin_list_excludes_builtin() {
  booch_claude_run() {
    case "$*" in "plugin list --json")
      printf '[{"id":"acme-tools@acme","scope":"user"},{"id":"cc-plugin-privacy@builtin","scope":"user"}]\n' ;; esac
  }
  assert_eq 'acme-tools@acme' "$(booch_claude_plugin_list)"
}
# 表示用の出力でも、導入済みが 0 件で組込みの節が最初の節になったときに拾わない。
test_claude_plugin_list_fallback_excludes_builtin() {
  booch_claude_run() {
    case "$*" in
    "plugin list --json") return 1 ;;
    "plugin list") printf '%s\n' \
      'Built-in plugins:' '' '  ❯ cc-plugin-privacy@builtin' '    Status: ✔ enabled' ;; esac
  }
  assert_eq '' "$(booch_claude_plugin_list)"
}
# 導入済みが 0 件でセッション限定のものだけがあるとき（表示用の出力ではその節が最初の節になる）も
# 何も返さない。
test_claude_plugin_list_session_only_returns_nothing() {
  booch_claude_run() {
    case "$*" in
    "plugin list --json") printf '[{"id":"editor-mod@inline","scope":"session"}]\n' ;;
    "plugin list") printf '%s\n' \
      'Session-only plugins (--plugin-dir / --plugin-url):' '' '  ❯ editor-mod@inline' '    Version: 0.1.0' ;; esac
  }
  assert_eq '' "$(booch_claude_plugin_list)"
}
# `--json` を持たない古い CLI では表示用の出力の最初の節から拾う。
test_claude_plugin_list_falls_back_without_json() {
  booch_claude_run() {
    case "$*" in
    "plugin list --json") return 1 ;;
    "plugin list") printf '%s\n' \
      'Installed plugins:' '' '  ❯ acme-tools@acme' '    Version: 1.0.0' '' \
      'Session-only plugins (--plugin-dir / --plugin-url):' '' '  ❯ editor-mod@inline' '    Version: 0.1.0' ;; esac
  }
  assert_eq 'acme-tools@acme' "$(booch_claude_plugin_list)"
}
test_claude_marketplace_list_returns_names() {
  booch_claude_run() {
    case "$*" in "plugin marketplace list --json")
      printf '[{"name":"acme","source":"github"},{"name":"openai-codex","source":"github"}]\n' ;; esac
  }
  assert_eq 'acme
openai-codex' "$(booch_claude_marketplace_list)"
}
# `--json` を持たない古い CLI では表示用の出力から拾う。見出し付きの出力では最初の節（登録済み）
# だけを返し、後ろの節に並ぶ未登録の marketplace（"From claude.ai:" の "not added"）を数えない。
test_claude_marketplace_list_falls_back_without_json() {
  booch_claude_run() {
    case "$*" in
    "plugin marketplace list --json") return 1 ;;
    "plugin marketplace list") printf '%s\n' \
      'Configured marketplaces:' '' \
      '  ❯ acme' '    Source: GitHub (acme/plugins)' '' \
      '  ❯ openai-codex' '    Source: GitHub (openai/codex-plugin-cc)' '' \
      'From claude.ai:' '' \
      '  ❯ claudeai-my-uploads (listed as "My Uploads") — hosted on claude.ai, your uploads · not added' \
      '    Add: claude plugin marketplace add --claudeai claudeai-my-uploads' ;; esac
  }
  assert_eq 'acme
openai-codex' "$(booch_claude_marketplace_list)"
}
test_claude_plugin_list_with_heading_returns_names() {
  booch_claude_run() {
    case "$*" in "plugin list") printf '%s\n' \
      'Installed plugins:' '' '  ❯ acme-tools@acme' '    Version: 1.0.0' ;; esac
  }
  assert_eq 'acme-tools@acme' "$(booch_claude_plugin_list)"
}
test_claude_plugin_uninstall_invokes_command() {
  local cap=""
  booch_claude_run() { cap="$*"; }
  booch_claude_plugin_uninstall acme-tools@acme
  assert_eq "plugin uninstall acme-tools@acme" "$cap"
}
test_claude_marketplace_remove_invokes_command() {
  local cap=""
  booch_claude_run() { cap="$*"; }
  booch_claude_marketplace_remove acme
  assert_eq "plugin marketplace remove acme" "$cap"
}
test_claude_mcp_remove_invokes_user_scope() {
  local cap=""
  booch_claude_run() { cap="$*"; }
  booch_claude_mcp_remove notion
  assert_eq "mcp remove -s user notion" "$cap"
}
# ensure は remove → add の順で呼ぶ（定義変更に追従）。remove の失敗は握って add に到達する。
test_claude_mcp_ensure_removes_then_adds() {
  local calls=""
  booch_claude_run() { calls="$calls|$*"; case "$1 $2" in "mcp remove") return 1 ;; esac; }  # remove は未登録想定で失敗
  local rc; if booch_claude_mcp_ensure notion -e 'K=v' -- npx foo; then rc=0; else rc=$?; fi
  assert_status 0 "$rc"
  assert_eq "|mcp remove -s user notion|mcp add -s user notion -e K=v -- npx foo" "$calls"
}
# mcp_list は ~/.claude.json の mcpServers キーを返す（jq がある時のみ実質検証）。
test_claude_mcp_list_reads_json() {
  if ! command -v jq >/dev/null 2>&1; then return 0; fi
  local f; f=$(mktemp)
  printf '{"mcpServers":{"notion":{},"playwright":{}}}' > "$f"
  assert_eq 'notion
playwright' "$(booch_claude_mcp_list "$f")"
  rm -f "$f"
}
test_claude_mcp_list_missing_file_empty() {
  assert_eq "" "$(booch_claude_mcp_list /nonexistent/claude.json)"
}
# autoremove_apply は kind を claude プリミティブへ振り分け、非対象 kind は 2 を返す。
test_claude_autoremove_apply_dispatches() {
  local cap=""
  booch_claude_run() { cap="$*"; }
  booch_claude_autoremove_apply plugin acme-tools@acme
  assert_eq "plugin uninstall acme-tools@acme" "$cap"
  booch_claude_autoremove_apply marketplace acme
  assert_eq "plugin marketplace remove acme" "$cap"
  booch_claude_autoremove_apply mcpserver notion
  assert_eq "mcp remove -s user notion" "$cap"
}
test_claude_autoremove_apply_unknown_kind_returns_2() {
  booch_claude_run() { :; }
  local rc; if booch_claude_autoremove_apply mktclone /some/path; then rc=0; else rc=$?; fi
  assert_status 2 "$rc"
}

run_tests
