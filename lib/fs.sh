#!/usr/bin/env bash
# ファイルシステム系の汎用ユーティリティ。設定ファイルの symlink 配置と、TOML のキー単位
# 冪等更新。どちらも sudo / network 不要の純粋な fs 操作で、利用側は「どこへ何を」だけを
# 決める。
#
# 使い方:
#   source "$BOOCH_ROOT/lib/fs.sh"
#   booch_symlink "$repo/bash/bashrc" "$HOME/.bashrc"
#   booch_set_toml_key "$HOME/.codex/config.toml" model '"gpt-5.4"'
#   booch_fs_broken_symlinks "$HOME/.local/bin" "$HOME/.config"   # "dest<TAB>target" を列挙
#   booch_fs_remove_broken_symlink "$HOME/.local/bin/foo"          # 壊れリンクだけ再検証して削除
#
# 依存: ln, readlink, mkdir, mv, awk, date, touch, mktemp, find（GNU coreutils）。

# src を指す symlink を dest に作る（冪等）。
#   dest が同じ src を指す symlink     → 何もしない
#   dest が別を指す symlink            → 張り替える
#   dest が symlink でない実体         → <dest>.bak へ退避してから張る
#   dest が無い                        → 親ディレクトリを作って張る
booch_symlink() { # src dest
  local src=$1 dest=$2 resolved
  if [ -L "$dest" ]; then
    # 解決後どうしのパスで比較する。生 src と readlink -f(dest) を比べると、src が
    # symlink 親配下や相対パスのとき毎回「更新」になり冪等性が崩れるため。
    # 親ディレクトリごと無いパスは解決できず、結果が空になる。空どうしを一致と見なさないよう、
    # 解決できたときだけ比べる。解決できないリンクは、リンクの文字列が src と同じなら配置済みとする。
    if [ "$(readlink "$dest")" = "$src" ] \
      || { resolved=$(readlink -f "$dest" 2>/dev/null) && [ "$resolved" = "$(readlink -f "$src" 2>/dev/null)" ]; }; then
      echo "symlink 済み: $dest"
    else
      ln -sfn "$src" "$dest"
      echo "symlink 更新: $dest -> $src"
    fi
  elif [ -e "$dest" ]; then
    # 実体は退避してから張る。既存の .bak は上書きしない（最初のバックアップを壊さないよう、
    # 既にあればタイムスタンプ付きの別名へ退避する）。
    local bak="${dest}.bak"
    [ -e "$bak" ] && bak="${dest}.bak.$(date +%Y%m%d%H%M%S)"
    echo "警告: $dest は symlink ではありません。${bak} へ退避します" >&2
    mv "$dest" "$bak"
    ln -s "$src" "$dest"
    echo "symlink 作成: $dest -> $src"
  else
    mkdir -p "$(dirname "$dest")"
    ln -s "$src" "$dest"
    echo "symlink 作成: $dest -> $src"
  fi
}

# TOML を行単位で読む awk 関数を出力する（内部用）。複数行にまたがる値（配列、インラインテーブル、
# """ / ''' の文字列）を 1 つの値として追い、セクションヘッダと配列の要素の行を区別する。
# booch_set_toml_key（書き込み）と booch_codex_config_top_level_keys（読み取り）で共有する。
# 変数ではなく関数で持つのは、ジョブの別プロセスへは関数定義しか渡らないため。
#   toml_is_header(line)  値の途中ではなく、セクションヘッダの行なら真
#   toml_scan(line)       1 行読み進める。トップレベルの行だけを先頭から順に渡す
#   toml_open             直前の行の時点で値が閉じていなければ真
#   toml_text             今の `key = value` を、意味を変えずに 1 行へまとめたもの。コメントは落とし、
#                         ''' の文字列は """ へ直す（改行を \n で書けるのは """ だけのため）
_booch_toml_awk() {
  cat <<'AWK'
    function toml_is_header(line) { return !toml_open && line ~ /^[ \t]*\[/ }
    function toml_scan(line,    i, n, c, run, closing) {
      sub(/\r$/, "", line)
      if (!toml_open) { toml_text = ""; toml_depth = 0; toml_quote = "" }
      n = length(line)
      i = 1
      while (i <= n) {
        c = substr(line, i, 1)
        if (toml_quote == "") {
          if (c == "#") break
          if (c == "\"" || c == "'") {
            if (substr(line, i, 3) == c c c) {
              toml_quote = c c c
              toml_text = toml_text "\"\"\""
              i += 3
              # 開始の直後の改行は、値に含まれない。
              toml_skip_newline = (i > n)
              toml_trim = 0
              continue
            }
            toml_quote = c
          } else if (c == "[" || c == "{") toml_depth++
          else if ((c == "]" || c == "}") && toml_depth > 0) toml_depth--
          toml_text = toml_text c
          i++
          continue
        }
        if (length(toml_quote) == 1) {
          if (c == "\\" && toml_quote == "\"") {
            toml_text = toml_text substr(line, i, 2)
            i += 2
            continue
          }
          if (c == toml_quote) toml_quote = ""
          toml_text = toml_text c
          i++
          continue
        }
        # ここから複数行の文字列の中。行末の \ の後は、次の空白以外の文字までを読み飛ばす。
        if (toml_trim && (c == " " || c == "\t")) { i++; continue }
        toml_trim = 0
        if (c == substr(toml_quote, 1, 1)) {
          # 終わりの引用符の直前には、値に含まれる引用符を 2 個まで書ける（合わせて最大 5 個）。
          run = 1
          while (run < 5 && substr(line, i + run, 1) == c) run++
          i += run
          closing = (run >= 3)
          if (closing) run -= 3
          while (run-- > 0) toml_text = toml_text (c == "\"" ? "\\\"" : c)
          if (closing) { toml_quote = ""; toml_text = toml_text "\"\"\"" }
          continue
        }
        if (toml_quote == "'''") {
          toml_text = toml_text ((c == "\\" || c == "\"") ? "\\" c : c)
          i++
          continue
        }
        if (c == "\\") {
          if (substr(line, i + 1) ~ /^[ \t]*$/) { toml_trim = 1; break }
          toml_text = toml_text substr(line, i, 2)
          i += 2
          continue
        }
        toml_text = toml_text c
        i++
      }
      if (length(toml_quote) == 3) {
        if (!toml_skip_newline && !toml_trim) toml_text = toml_text "\\n"
        toml_skip_newline = 0
      } else {
        # 1 行の文字列は行をまたげない。閉じ忘れ（不正な TOML）を次の行へ持ち越さない。
        toml_quote = ""
        toml_text = toml_text " "
      }
      toml_open = (toml_depth > 0 || toml_quote != "")
    }
AWK
}

# TOML の「トップレベル」キーを冪等に設定する。既にあれば値を置換、無ければ追記する。他キーには
# 触れない（ユーザーが足した他キーを壊さないため、丸ごと上書きしない用途に使う）。
# 親ディレクトリが無ければ作る（初回配置で touch が失敗しないように）。key/value は
# リテラル扱いで、regex/置換のメタ文字（. [ & | \ 等）を解釈させない（sed だと誤置換・
# 構文エラーになりうるため awk で 1 パス置換/追記する）。
#
# セクション対応（重要）: 対象はあくまでトップレベルのキー。最初の `[section]` ヘッダより前
# （トップレベル領域）だけを置換・挿入対象にする。トップレベルに未存在で、かつファイルが
# セクションを含む場合、EOF ではなく最初のセクションヘッダの直前に挿入する（EOF 追記だと
# 末尾のセクション内に入り込み、キーが `[section].key` として解釈されて無効化するため）。
# セクション内の同名キーには触れない。
#
# 複数行にまたがる値は 1 つの値として扱う（途中へ挿入せず、置換では値の全行を置き換える）。トップ
# レベルの値が閉じないままファイルが終わるときは、値の範囲を決められないので、書き換えずに非 0 を返す。
booch_set_toml_key() { # file key value
  local file=$1 key=$2 value=$3 tmp rc
  mkdir -p "$(dirname "$file")" || return 1
  touch "$file" || return 1
  tmp=$(mktemp) || return 1
  # key/value は環境変数で渡す。awk -v は値のバックスラッシュをエスケープとして解釈するため。
  _BOOCH_TOML_KEY=$key _BOOCH_TOML_VALUE=$value awk "$(_booch_toml_awk)"'
    BEGIN {
      k = ENVIRON["_BOOCH_TOML_KEY"] ""   # "" の連結で、数字だけのキーも文字列として比べる
      kv = k " = " ENVIRON["_BOOCH_TOML_VALUE"]
      done = 0; in_top = 1
    }
    # トップレベル領域の終わり（最初のセクションヘッダ）。未挿入ならここで挿入する。
    in_top && toml_is_header($0) {
      if (!done) { print kv; done = 1 }
      in_top = 0
    }
    !in_top { print; next }
    {
      continued = toml_open   # 前の行から続く値の途中か
      toml_scan($0)
      if (!continued) {
        replaced = 0
        # トップレベル領域内で同名キーがあれば置換する（セクション内は対象外）。
        if (!done) {
          probe = $0
          sub(/^[ \t]+/, "", probe)
          sub(/[ \t]*=.*$/, "", probe)
          if (probe == k) { print kv; done = 1; replaced = 1 }
        }
      }
      if (!replaced) print
    }
    END {
      if (toml_open) {
        print "エラー: 閉じていない値があるため書き換えません: " FILENAME > "/dev/stderr"
        exit 1
      }
      if (!done) print kv
    }
  ' "$file" > "$tmp" && cat "$tmp" > "$file"
  rc=$?
  rm -f "$tmp"
  return "$rc"
}

# root（複数、直下のみ maxdepth 1）から壊れた symlink を "dest\ttarget" で 1 行ずつ返す。
# 生きているリンク・非リンク・読めないリンクは対象外（列挙のみ。実体は消さない）。どの target を
# 掃除対象とするか（自分が配置したものだけ、等）の絞り込みは利用側が行う。$HOME 直下など user 自作
# リンクが混じる場所を巻き込まないよう、走査は maxdepth 1（root 直下）に限る。
booch_fs_broken_symlinks() { # root...
  local root link tgt
  for root in "$@"; do
    [ -d "$root" ] || continue
    while IFS= read -r link; do
      [ -e "$link" ] && continue                  # 生きているリンクは対象外
      tgt=$(readlink "$link" 2>/dev/null) || continue
      printf '%s\t%s\n' "$link" "$tgt"
    done < <(find "$root" -maxdepth 1 -type l 2>/dev/null)
  done
}

# symlink かつ壊れている（指す先が存在しない）ことを再検証してから削除する。生きたリンク・実体は
# 消さない（apply 直前の TOCTOU 対策として再検証する）。成功で 0。
booch_fs_remove_broken_symlink() { # dest
  [ -L "$1" ] || return 1
  [ -e "$1" ] && return 1
  rm -f "$1"
}
