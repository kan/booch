#!/usr/bin/env bash
# Codex CLI の設定ヘルパー。~/.codex/config.toml を、リポジトリの config.toml をソースに
# キー単位で冪等更新する。丸ごと上書きせず、ユーザーが足した他キー・セクションを壊さない。
# 何をソースにするか・環境依存キー（model_instructions_file 等の絶対パス）の上書きは利用側が
# 決める（Windows 側 booch-win の lib/codex.ps1 Update-CodexConfig と対称。TOML の書き込みは
# lib/fs.sh の booch_set_toml_key に委譲する）。
#
# 使い方:
#   source "$BOOCH_ROOT/lib/fs.sh"     # booch_set_toml_key を使う
#   source "$BOOCH_ROOT/lib/codex.sh"
#   booch_codex_config_sync "$repo/codex/config.toml"                 # → ~/.codex/config.toml
#   booch_set_toml_key "$HOME/.codex/config.toml" model_instructions_file "\"$HOME/AGENTS.md\""
#
# 依存: awk, mkdir, dirname（＋ lib/fs.sh。読み取りと書き込みの両方で使うので先に source すること）。

# TOML のトップレベル `key = value` だけを "key<TAB>value" で 1 行ずつ返す。full parser ではなく
# 用途特化の軽量実装: コメント行・空行を無視し、最初の `[section]` 以降は対象外。値は TOML 表記の
# まま返す（呼び出し側が booch_set_toml_key へそのまま渡せる）。複数行にまたがる値は、意味を変えずに
# 1 行へまとめて返す（値の中のコメントは落ちる）。閉じていない値は返さず、stderr に知らせて非 0 を
# 返す。ファイルが無ければ無出力。
booch_codex_config_top_level_keys() { # source_config
  local source_config=$1
  [ -f "$source_config" ] || return 0
  awk "$(_booch_toml_awk)"'
    toml_is_header($0) { exit }
    {
      continued = toml_open
      if (!continued) line = $0
      toml_scan($0)
      if (toml_open) next
      if (continued) line = toml_text
      if (line !~ /^[[:space:]]*[A-Za-z0-9_.-]+[[:space:]]*=/) next
      sub(/^[[:space:]]*/, "", line)
      key = line
      sub(/[[:space:]]*=.*$/, "", key)
      value = line
      sub(/^[^=]*=[[:space:]]*/, "", value)
      if (continued) sub(/[[:space:]]+$/, "", value)
      print key "\t" value
    }
    END {
      if (toml_open) {
        print "エラー: 閉じていない値があります: " FILENAME > "/dev/stderr"
        exit 1
      }
    }
  ' "$source_config"
}

# source_config のトップレベルキーで dest（既定 ~/.codex/config.toml）をキー単位に冪等更新する。
# セクション・他キーは温存する（booch_set_toml_key がトップレベルのみ置換/挿入）。source が無ければ
# 何もしない。環境依存キー（絶対パスを含む model_instructions_file 等）は、呼び出し側がこの後に
# booch_set_toml_key で OS 固有値へ上書きする（source 側に値があっても最後の書き込みが勝つ）。
booch_codex_config_sync() { # source_config [dest_config]
  local source_config=$1
  local dest=${2:-$HOME/.codex/config.toml}
  [ -f "$source_config" ] || return 0
  local keys key value
  # 読み取りに失敗したら dest に触れない（一部のキーだけを同期して成功扱いにしない）。
  keys=$(booch_codex_config_top_level_keys "$source_config") || return 1
  mkdir -p "$(dirname "$dest")"
  while IFS=$'\t' read -r key value; do
    [ -n "$key" ] || continue
    booch_set_toml_key "$dest" "$key" "$value" || return 1
  done <<< "$keys"
}
