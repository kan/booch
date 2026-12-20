#!/usr/bin/env bash
# lib/fs.sh のユニットテスト。temp ディレクトリ上で symlink / toml キーを検証する。

TESTS_DIR="$(cd "$(dirname "$(readlink -f "$0")")" && pwd)"
BOOCH_ROOT="$(cd "$TESTS_DIR/.." && pwd)"
export BOOCH_ROOT

# shellcheck source=tests/lib.sh
source "$TESTS_DIR/lib.sh"
# shellcheck source=lib/fs.sh
source "$BOOCH_ROOT/lib/fs.sh"

# --- booch_symlink ---
test_symlink_creates_when_absent() {
  local d; d=$(mktemp -d)
  : > "$d/src"
  booch_symlink "$d/src" "$d/dest" >/dev/null
  assert_eq "$d/src" "$(readlink "$d/dest")"
  rm -rf "$d"
}

test_symlink_creates_parent_dir() {
  local d; d=$(mktemp -d)
  : > "$d/src"
  booch_symlink "$d/src" "$d/deep/nested/dest" >/dev/null
  assert_eq "$d/src" "$(readlink "$d/deep/nested/dest")"
  rm -rf "$d"
}

test_symlink_updates_when_target_differs() {
  local d; d=$(mktemp -d)
  : > "$d/a"; : > "$d/b"; ln -s "$d/a" "$d/dest"
  booch_symlink "$d/b" "$d/dest" >/dev/null
  assert_eq "$d/b" "$(readlink "$d/dest")"
  rm -rf "$d"
}

test_symlink_skips_when_target_same() {
  local d; d=$(mktemp -d)
  : > "$d/a"; ln -s "$d/a" "$d/dest"
  local out; out=$(booch_symlink "$d/a" "$d/dest")
  assert_contains "$out" "symlink 済み"
  assert_eq "$d/a" "$(readlink "$d/dest")"
  rm -rf "$d"
}

# src も今のリンク先も親ディレクトリごと無いとき、別の場所を指すリンクは張り替え、2 回目は
# 「symlink 済み」になる（#50）。
test_symlink_updates_when_both_targets_unresolvable() {
  local d out; d=$(mktemp -d)
  ln -s "$d/none-a/x" "$d/dest"
  out=$(booch_symlink "$d/none-b/y" "$d/dest")
  assert_contains "$out" "symlink 更新"
  assert_eq "$d/none-b/y" "$(readlink "$d/dest")"
  out=$(booch_symlink "$d/none-b/y" "$d/dest")
  assert_contains "$out" "symlink 済み"
  assert_eq "$d/none-b/y" "$(readlink "$d/dest")"
  rm -rf "$d"
}

# 文字列が違っても、解決後のパスが同じなら張り替えない（src が symlink の親を経由する場合）。
test_symlink_skips_when_resolved_path_same() {
  local d out; d=$(mktemp -d)
  mkdir "$d/real"; : > "$d/real/a"; ln -s "$d/real" "$d/alias"; ln -s "$d/real/a" "$d/dest"
  out=$(booch_symlink "$d/alias/a" "$d/dest")
  assert_contains "$out" "symlink 済み"
  assert_eq "$d/real/a" "$(readlink "$d/dest")"
  rm -rf "$d"
}

# 実体ファイルがあるときは .bak へ退避してから symlink を張る。
test_symlink_backs_up_real_file() {
  local d; d=$(mktemp -d)
  : > "$d/src"; printf 'real-content' > "$d/dest"
  booch_symlink "$d/src" "$d/dest" >/dev/null 2>&1
  assert_eq "real-content" "$(cat "$d/dest.bak")"
  assert_eq "$d/src" "$(readlink "$d/dest")"
  rm -rf "$d"
}

# 既に .bak があるときは上書きせず、最初のバックアップを保持する（別名へ退避）。
test_symlink_preserves_existing_bak() {
  local d; d=$(mktemp -d)
  : > "$d/src"
  printf 'first-backup' > "$d/dest.bak"   # 既存の重要なバックアップ
  printf 'real-content' > "$d/dest"
  booch_symlink "$d/src" "$d/dest" >/dev/null 2>&1
  assert_eq "first-backup" "$(cat "$d/dest.bak")" "既存 .bak を壊さない"
  assert_eq "$d/src" "$(readlink "$d/dest")"
  rm -rf "$d"
}

# --- booch_set_toml_key ---
test_toml_adds_when_absent() {
  local f; f=$(mktemp)
  booch_set_toml_key "$f" model '"gpt-5.4"'
  assert_eq 'model = "gpt-5.4"' "$(cat "$f")"
  rm -f "$f"
}

test_toml_updates_when_present() {
  local f; f=$(mktemp)
  printf 'model = "old"\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq 'model = "new"' "$(cat "$f")"
  rm -f "$f"
}

# 他キーには触れない（前後の行を保つ）。
test_toml_preserves_other_keys() {
  local f; f=$(mktemp)
  printf 'a = 1\nmodel = "old"\nb = 2\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  local content; content=$(cat "$f")
  assert_contains "$content" 'a = 1'
  assert_contains "$content" 'model = "new"'
  assert_contains "$content" 'b = 2'
  rm -f "$f"
}

# キー名前後の空白の有無に関わらず一致して置換する。
test_toml_matches_spaced_key() {
  local f; f=$(mktemp)
  printf 'model="old"\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq 'model = "new"' "$(cat "$f")"
  rm -f "$f"
}

# 親ディレクトリが無くても作って配置する（~/.codex/config.toml 初回相当）。
test_toml_creates_parent_dir() {
  local d; d=$(mktemp -d)
  booch_set_toml_key "$d/nested/config.toml" model '"x"'
  assert_eq 'model = "x"' "$(cat "$d/nested/config.toml")"
  rm -rf "$d"
}

# 置換メタ文字（& | \ /）を含む値もリテラルに書き込む（sed 誤置換の回帰ガード）。
test_toml_value_with_metacharacters_is_literal() {
  local f; f=$(mktemp)
  booch_set_toml_key "$f" url '"a&b|c\d/e"'
  booch_set_toml_key "$f" url '"x&y|z"'   # 既存キーを再置換しても壊れない
  assert_eq 'url = "x&y|z"' "$(cat "$f")"
  rm -f "$f"
}

# regex メタ文字を含むキーはリテラル一致（'a.b' が 'aXb' 行を誤置換しない）。
test_toml_dotted_key_is_literal_match() {
  local f; f=$(mktemp)
  printf 'aXb = 1\n' > "$f"
  booch_set_toml_key "$f" 'a.b' '2'
  local content; content=$(cat "$f")
  assert_contains "$content" 'aXb = 1'      # 別行は触らない
  assert_contains "$content" 'a.b = 2'      # 新規追記
  rm -f "$f"
}

# トップレベルに未存在で、かつファイルがセクションを含むとき、EOF 追記だとセクション内へ
# 入り込むため、最初のセクションヘッダの直前へ挿入する。
test_toml_inserts_before_section_when_absent() {
  local f; f=$(mktemp)
  printf '[notice]\nx = 1\n' > "$f"
  booch_set_toml_key "$f" model '"y"'
  assert_eq 'model = "y"
[notice]
x = 1' "$(cat "$f")"
  rm -f "$f"
}

# トップレベルのキー更新は、セクション内の同名キーに触れない。
test_toml_updates_top_level_not_section() {
  local f; f=$(mktemp)
  printf 'model = "old"\n[s]\nmodel = "sectioned"\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq 'model = "new"
[s]
model = "sectioned"' "$(cat "$f")"
  rm -f "$f"
}

# トップレベルに未存在・セクション内に同名キーがあるとき、セクション内を書き換えず
# トップレベル（最初のセクション前）へ挿入する（codex model_instructions_file 実害の回帰）。
test_toml_absent_top_present_section_inserts_top() {
  local f; f=$(mktemp)
  printf 'a = 1\n[s]\nmodel = "sectioned"\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq 'a = 1
model = "new"
[s]
model = "sectioned"' "$(cat "$f")"
  rm -f "$f"
}

# 配列の要素の行（`[` で始まる）をセクションヘッダと取り違えず、配列の途中へ挿入しない（#49）。
test_toml_does_not_insert_into_multiline_array() {
  local f; f=$(mktemp)
  printf 'matrix = [\n  ["a", "b"],\n]\n' > "$f"
  booch_set_toml_key "$f" model '"x"'
  assert_eq 'matrix = [
  ["a", "b"],
]
model = "x"' "$(cat "$f")"
  rm -f "$f"
}

# 複数行の配列より後ろにあるキーも置換の対象になる。
test_toml_updates_key_after_multiline_array() {
  local f; f=$(mktemp)
  printf 'matrix = [\n  ["a"],\n]\nmodel = "old"\n[s]\nmodel = "sectioned"\n' > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq 'matrix = [
  ["a"],
]
model = "new"
[s]
model = "sectioned"' "$(cat "$f")"
  rm -f "$f"
}

# 複数行の値の置換は、値の全行を置き換える（続きの行を残さない）。
test_toml_replaces_whole_multiline_value() {
  local f; f=$(mktemp)
  printf 'matrix = [\n  ["a"],\n]\nb = 2\n' > "$f"
  booch_set_toml_key "$f" matrix '[]'
  assert_eq 'matrix = []
b = 2' "$(cat "$f")"
  rm -f "$f"
}

# 文字列とコメントの中の括弧や引用符は、値の範囲の判定に数えない。
test_toml_ignores_brackets_in_strings_and_comments() {
  local f before; f=$(mktemp)
  before=$(cat <<'TOML'
a = "[" # ["
b = '\' # [
c = "\"["
d = [
  "]", # ]
  ["x"],
]
e = """
[not-a-header]
model = "in string"
"quoted\""""
f = '''
[not-a-header]
\'''
TOML
)
  printf '%s\n[s]\nx = 1\n' "$before" > "$f"
  booch_set_toml_key "$f" model '"new"'
  assert_eq "$before"'
model = "new"
[s]
x = 1' "$(cat "$f")"
  rm -f "$f"
}

# 値のバックスラッシュをエスケープとして解釈せず、渡したとおりに書く（#49）。
test_toml_value_keeps_backslashes() {
  local f; f=$(mktemp)
  booch_set_toml_key "$f" path '"C:\\tmp"'
  assert_eq 'path = "C:\\tmp"' "$(cat "$f")"
  rm -f "$f"
}

# 閉じていない値があるときは、続きを消さないよう、書き換えずに失敗する。
test_toml_unclosed_value_fails_without_writing() {
  local f rc; f=$(mktemp)
  printf 'a = [\nb = 2\n' > "$f"
  if booch_set_toml_key "$f" a '1' 2>/dev/null; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  assert_eq 'a = [
b = 2' "$(cat "$f")"
  rm -f "$f"
}

# ジョブと同じく、関数定義だけを渡した別プロセスでも動く。
test_toml_works_with_function_definitions_only() {
  local f; f=$(mktemp)
  printf 'm = [\n  [1],\n]\n' > "$f"
  { declare -f; printf 'booch_set_toml_key %q k 1\n' "$f"; } > "$f.sh"
  bash "$f.sh"
  assert_eq 'm = [
  [1],
]
k = 1' "$(cat "$f")"
  rm -f "$f" "$f.sh"
}

# --- 壊れ symlink の列挙・削除 ---
# root 直下の壊れリンクだけを "dest\ttarget" で列挙する（生きたリンク・非リンクは除外）。
test_broken_symlinks_lists_only_broken() {
  local d; d=$(mktemp -d)
  printf 'x\n' > "$d/real"
  ln -s "$d/real" "$d/alive"          # 生きたリンク → 対象外
  ln -s "$d/gone" "$d/broken"         # 壊れリンク → 対象
  local out; out=$(booch_fs_broken_symlinks "$d")
  assert_eq "$(printf '%s\t%s' "$d/broken" "$d/gone")" "$out"
  rm -rf "$d"
}

# maxdepth 1（root 直下のみ）。サブディレクトリの壊れリンクは拾わない。
test_broken_symlinks_maxdepth_one() {
  local d; d=$(mktemp -d)
  mkdir -p "$d/sub"
  ln -s "$d/gone" "$d/sub/deep"       # 深い階層 → 対象外
  local out; out=$(booch_fs_broken_symlinks "$d")
  assert_eq "" "$out"
  rm -rf "$d"
}

# 複数 root を順に走査し、存在しない root はスキップする。
test_broken_symlinks_multiple_roots_skips_missing() {
  local d; d=$(mktemp -d)
  ln -s "$d/gone" "$d/broken"
  local out; out=$(booch_fs_broken_symlinks /nonexistent/root "$d")
  assert_eq "$(printf '%s\t%s' "$d/broken" "$d/gone")" "$out"
  rm -rf "$d"
}

# remove は「symlink かつ壊れている」ときだけ消す。生きたリンク・実体は消さない。
test_remove_broken_symlink_removes_only_broken() {
  local d; d=$(mktemp -d)
  ln -s "$d/gone" "$d/broken"
  local rc; if booch_fs_remove_broken_symlink "$d/broken"; then rc=0; else rc=$?; fi
  assert_status 0 "$rc"
  [ -L "$d/broken" ] && fail "壊れリンクが消えていない"
  rm -rf "$d"
}
test_remove_broken_symlink_keeps_alive_link() {
  local d; d=$(mktemp -d)
  printf 'x\n' > "$d/real"; ln -s "$d/real" "$d/alive"
  local rc; if booch_fs_remove_broken_symlink "$d/alive"; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  [ -L "$d/alive" ] || fail "生きたリンクを消してしまった"
  rm -rf "$d"
}
test_remove_broken_symlink_keeps_regular_file() {
  local d; d=$(mktemp -d)
  printf 'x\n' > "$d/file"
  local rc; if booch_fs_remove_broken_symlink "$d/file"; then rc=0; else rc=$?; fi
  assert_status 1 "$rc"
  [ -f "$d/file" ] || fail "実体ファイルを消してしまった"
  rm -rf "$d"
}

run_tests
