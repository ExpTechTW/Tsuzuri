#!/usr/bin/env bash
# Sample messages for every rule of the commit format, run against tool/check/commits.sh,
# plus the hooks end to end in a scratch repository. CI runs it on Linux and
# macOS, because the gate has to agree with itself under GNU and BSD tools.
#
#     tool/check/test_commits.sh
#
# Each bad sample names the words its failure must print: a gate that rejects
# for the wrong reason teaches the wrong fix. The private term samples use
# invented words; the real list is not in this repository.
#
# Bash 3.2 compatible: it is what macOS ships as /bin/bash.
set -uo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
gate="$here/commits.sh"

work="$(mktemp -d "${TMPDIR:-/tmp}/tsz-gate-test.XXXXXX")"
trap 'rm -rf "$work"' EXIT

# A scratch repository with no user, global or system config: the developer's
# own tsuzuri.denylist or hooks must not change what these samples prove.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_CONFIG_COUNT GIT_DIR GIT_WORK_TREE
export GIT_AUTHOR_NAME=tester GIT_AUTHOR_EMAIL=tester@example.invalid
export GIT_COMMITTER_NAME=tester GIT_COMMITTER_EMAIL=tester@example.invalid
cd "$work" || exit 2
git init -q -b main scratch 2>/dev/null || { git init -q scratch && git -C scratch symbolic-ref HEAD refs/heads/main; }
cd scratch || exit 2
git config commit.gpgsign false

passed=0
failed=0
pass() { passed=$((passed + 1)); }
flunk() { failed=$((failed + 1)); printf '✗ %s\n' "$1"; [ -z "${2:-}" ] || printf '%s\n' "$2" | sed 's/^/    /'; }

msg="$work/msg"
# good <name>   < message   → the gate must accept it
good() {
  local out
  cat > "$msg"
  if out="$("$gate" --message "$msg" 2>&1)"; then pass; else flunk "good: $1" "$out"; fi
}
# bad <name> <expected words>   < message   → the gate must reject it, saying so
bad() {
  local out
  cat > "$msg"
  if out="$("$gate" --message "$msg" 2>&1)"; then
    flunk "bad: $1 (accepted)"
  elif ! grep -qF -- "$2" <<< "$out"; then
    flunk "bad: $1 (rejected without '$2')" "$out"
  else
    pass
  fi
}

ZH='Fix(zh-Hant): 退格之後不會再把前一個詞切錯'
EN='Fix(en-US): a backspace no longer splits the previous word in the wrong place'
JA='Fix(ja-JP): バックスペースの後に前の語が誤って区切られなくなりました'

# ── Accepted ───────────────────────────────────────────────────────────────
good 'engine fix, all platforms' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

$ZH
$EN
$JA
EOF

good 'macOS-only fix, no scope' <<'EOF'
fix: stop the candidate window from opening off screen

Platform: macos

Fix(zh-Hant): 候選窗不會再開到螢幕外面
Fix(en-US): the candidate window no longer opens off screen
Fix(ja-JP): 候補ウィンドウが画面外に開かなくなりました
EOF

good 'two platforms, two categories' <<'EOF'
feat(settings): choose the candidate font size

Platform: windows,linux

New(zh-Hant): 可以調整候選字的大小
New(en-US): the candidate font size can be changed
New(ja-JP): 候補の文字サイズを変更できます
Fix(zh-Hant): 設定存檔後不必重新啟動
Fix(en-US): saved settings apply without a restart
Fix(ja-JP): 保存した設定は再起動なしで反映されます
EOF

good 'platform list with a space' <<'EOF'
fix(composer): keep the cursor after a commit

Platform: macos, linux

Fix(zh-Hant): 送字之後游標留在原處
Fix(en-US): the cursor stays in place after a commit
Fix(ja-JP): 確定後もカーソルが元の位置に残ります
EOF

good 'chore, no body' <<'EOF'
chore(deps): bump the lockfile
EOF

good 'ci, no scope' <<'EOF'
ci: cache the cargo registry
EOF

good 'signed off' <<'EOF'
docs: describe the model file layout

Signed-off-by: A Person <person@example.invalid>
EOF

good 'revert with Reverts' <<'EOF'
revert: bring back the old candidate order

Reverts: 0123abcd
EOF

good 'refactor with a declared category' <<'EOF'
refactor(kernels): share one int8 dot product

Platform: all

Optimization(zh-Hant): 打字時少用一點 CPU
Optimization(en-US): typing uses a little less CPU
Optimization(ja-JP): 入力時の CPU 使用量が少し減りました
EOF

good 'CLAUDE.md is a file, not a signature' <<'EOF'
chore: keep CLAUDE.md and CLAUDE.local.md out of the tree
EOF

good 'fixup while local' <<'EOF'
fixup! fix(engine): keep the clause boundary after a backspace
EOF

good 'summary of exactly 72 characters' <<'EOF'
refactor(candidates): keep the highlighted item when the list is redrawn
EOF

# Not piped into `good`: the right side of a pipe is a subshell, and its count would be lost.
printf 'fix(ffi): return the deletion unit with every candidate\r\n\r\nPlatform: all\r\n\r\n%s\r\n%s\r\n%s\r\n' \
  'Fix(zh-Hant): 刪除時一次刪掉整個字' 'Fix(en-US): a delete removes the whole character' 'Fix(ja-JP): 削除で文字全体が消えます' > "$work/crlf"
good 'CRLF line ends' < "$work/crlf"

# ── Summary line ───────────────────────────────────────────────────────────
bad 'unknown type' 'summary must be' <<'EOF'
feature(engine): add romaji
EOF
bad 'capitalised type' 'summary must be' <<'EOF'
Fix(engine): keep the boundary
EOF
bad 'upper-case scope' 'summary must be' <<'EOF'
fix(Engine): keep the boundary
EOF
bad 'unknown scope' "unknown scope 'ui'" <<'EOF'
fix(ui): keep the boundary
EOF
bad 'no space after the colon' 'summary must be' <<'EOF'
fix:keep the boundary
EOF
bad 'breaking-change marker' 'summary must be' <<'EOF'
feat!: drop the old model format
EOF
bad '73 characters' 'summary is 73 characters' <<'EOF'
fix(candidates): keep the highlighted candidate when the list is reloaded
EOF
bad 'trailing period' 'must not end with a period' <<'EOF'
chore: tidy the build script.
EOF
bad 'non-ASCII summary' 'plain ASCII' <<'EOF'
fix(engine): 修正退格
EOF
bad 'git revert default' "'revert: <summary>'" <<'EOF'
Revert "fix(engine): keep the clause boundary after a backspace"

This reverts commit 0123abcd.
EOF
bad 'merge message' 'no merge commits' <<'EOF'
Merge branch 'topic'
EOF
bad 'summary on two lines' 'second line must be blank' <<'EOF'
chore: tidy the build script
and the install script
EOF

# ── Body ───────────────────────────────────────────────────────────────────
bad 'prose body' 'no prose in the body' <<EOF
fix(engine): keep the clause boundary after a backspace

The boundary was recomputed from scratch, which lost the user's choice.

Platform: all

$ZH
$EN
$JA
EOF
bad 'revert without Reverts' "'Reverts: <sha>'" <<'EOF'
revert: bring back the old candidate order
EOF

# ── Entries ────────────────────────────────────────────────────────────────
bad 'feat without entries' 'needs at least one' <<'EOF'
feat(engine): add romaji

Platform: all
EOF
bad 'perf without entries' 'needs at least one' <<'EOF'
perf(kernels): unroll the int8 loop
EOF
bad 'missing ja-JP' 'missing ja-JP entries' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

$ZH
$EN
EOF
bad 'missing zh-Hant' 'missing zh-Hant entries' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

$EN
$JA
EOF
bad 'uneven counts' 'New entries do not pair up' <<EOF
feat(engine): add romaji

Platform: all

New(zh-Hant): 可以用羅馬字打日文
New(zh-Hant): 可以用羅馬字打片假名
New(en-US): Japanese can be typed in romaji
New(ja-JP): ローマ字で日本語を入力できます
New(ja-JP): ローマ字でカタカナを入力できます
EOF
bad 'unknown locale' "unknown locale 'zh-TW'" <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

Fix(zh-TW): 退格之後不會再把前一個詞切錯
$EN
$JA
EOF
bad 'entry without a colon' 'malformed entry' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

Fix(zh-Hant) 退格之後不會再把前一個詞切錯
$EN
$JA
EOF
bad 'lower-case category' 'malformed entry' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

fix(zh-Hant): 退格之後不會再把前一個詞切錯
$EN
$JA
EOF
bad 'unknown category' 'no prose in the body' <<'EOF'
fix(engine): keep the clause boundary after a backspace

Platform: all

Change(zh-Hant): 退格之後不會再把前一個詞切錯
Change(en-US): a backspace no longer splits the previous word
Change(ja-JP): バックスペースの後に前の語が誤って区切られなくなりました
EOF
bad 'empty entry' 'empty entry' <<EOF
fix(engine): keep the clause boundary after a backspace

Platform: all

$ZH
Fix(en-US):
$JA
EOF

# ── Platform ───────────────────────────────────────────────────────────────
bad 'entries without Platform' 'Platform: is required' <<EOF
fix(engine): keep the clause boundary after a backspace

$ZH
$EN
$JA
EOF
bad 'unknown platform' "'mac' is not one of" <<EOF
fix: stop the candidate window from opening off screen

Platform: mac

$ZH
$EN
$JA
EOF
bad 'all inside a list' "'all' is not one of" <<EOF
fix: stop the candidate window from opening off screen

Platform: all,macos

$ZH
$EN
$JA
EOF
bad 'platform twice' "'macos' is listed twice" <<EOF
fix: stop the candidate window from opening off screen

Platform: macos,macos

$ZH
$EN
$JA
EOF
bad 'three platforms spelled out' "is written 'all'" <<EOF
fix: stop the candidate window from opening off screen

Platform: linux,macos,windows

$ZH
$EN
$JA
EOF
bad 'capitalised platform' 'is not one of' <<EOF
fix: stop the candidate window from opening off screen

Platform: macOS

$ZH
$EN
$JA
EOF
bad 'lower-case trailer key' "write the trailer as 'Platform: <value>'" <<EOF
fix: stop the candidate window from opening off screen

platform: macos

$ZH
$EN
$JA
EOF
bad 'two Platform lines' 'one Platform: line' <<EOF
fix: stop the candidate window from opening off screen

Platform: macos
Platform: linux

$ZH
$EN
$JA
EOF
bad 'Platform checked without entries' "'ios' is not one of" <<'EOF'
chore: tidy the build script

Platform: ios
EOF

# ── Attribution ────────────────────────────────────────────────────────────
bad 'Co-Authored-By trailer' 'no Co-Authored-By' <<'EOF'
chore: tidy the build script

Co-Authored-By: A Person <person@example.invalid>
EOF
bad 'co-authored-by, any case' 'no Co-Authored-By' <<'EOF'
chore: tidy the build script

co-authored-by: a person <person@example.invalid>
EOF
bad 'robot emoji' 'no tool, agent or model signature' <<'EOF'
chore: tidy the build script

🤖
EOF
bad 'Generated with' 'no tool, agent or model signature' <<'EOF'
chore: tidy the build script

Generated with some tool
EOF
bad 'model name in the summary' 'no tool, agent or model signature' <<'EOF'
chore: apply what Claude suggested
EOF
bad 'model name with a version' 'no tool, agent or model signature' <<'EOF'
chore: apply the opus 4 review
EOF
bad 'gpt version' 'no tool, agent or model signature' <<'EOF'
chore: apply the gpt-4o review
EOF
bad 'Assisted-by trailer' 'no tool, agent or model signature' <<'EOF'
chore: tidy the build script

Assisted-by: some agent
EOF
bad 'bot sign-off' 'no tool, agent or model signature' <<'EOF'
chore: tidy the build script

Signed-off-by: helper[bot] <bot@example.invalid>
EOF

# ── Private term list ──────────────────────────────────────────────────────
terms="$work/terms.txt"
cat > "$terms" <<'EOF'
# invented terms, standing in for the real private list
zorblax
(^|[^[:alnum:]_])QZ([^[:alnum:]_]|$)
case:Secret-Repo
allow:^crates/allowed\.rs:.*zorblax
EOF

git config tsuzuri.denylist "$terms"
bad 'private term in an entry' 'matches private term list line 2' <<'EOF'
fix(engine): keep the clause boundary after a backspace

Platform: all

Fix(zh-Hant): 退格之後 zorblax 更好
Fix(en-US): a backspace is now zorblax better
Fix(ja-JP): バックスペースが zorblax 良くなりました
EOF
bad 'private term in the summary' 'matches private term list' <<'EOF'
docs: link the Secret-Repo notes
EOF
bad 'word-bounded term' 'matches private term list line 3' <<'EOF'
docs: add the QZ round
EOF
good 'case-sensitive term in other case' <<'EOF'
docs: describe the secret-repo crate layout
EOF
good 'word-bounded term inside a word' <<'EOF'
docs: describe the QZX layout
EOF

printf 'crates/allowed.rs:the zorblax format string\ncrates/x.rs:zorblax\n' > "$work/content"
if out="$("$gate" --scan "$work/content" 2>&1)"; then
  flunk 'scan: hit accepted' "$out"
elif grep -qF 'crates/x.rs:zorblax' <<< "$out" && ! grep -qF 'crates/allowed.rs' <<< "$out"; then
  pass
else
  flunk 'scan: allow: not applied' "$out"
fi
if out="$(printf 'nothing to see\n' | "$gate" --scan - 2>&1)"; then pass; else flunk 'scan: clean stdin' "$out"; fi

git config tsuzuri.denylist "$work/missing.txt"
bad 'list configured but missing' 'cannot be read' <<'EOF'
chore: tidy the build script
EOF
printf 'broken(\n' > "$work/broken.txt"
git config tsuzuri.denylist "$work/broken.txt"
bad 'invalid regex in the list' 'not a valid extended regex' <<'EOF'
chore: tidy the build script
EOF

git config --unset tsuzuri.denylist
if out="$("$gate" --message "$msg" 2>&1)" && grep -qF 'check skipped' <<< "$out"; then pass; else flunk 'unset list: skipped and passed' "$out"; fi

# ── Format summary ─────────────────────────────────────────────────────────
if out="$("$gate" --format 2>&1)" && grep -qF 'candidates settings installer l10n deps' <<< "$out" &&
    grep -qF 'zh-Hant en-US ja-JP' <<< "$out" && grep -qF 'macos, windows, linux' <<< "$out"; then
  pass
else
  flunk '--format: prints the lists the gate checks' "$out"
fi

# ── Ranges ─────────────────────────────────────────────────────────────────
commit() { git commit -q --allow-empty --no-verify -F - ; }
commit <<'EOF'
chore: start the scratch history
EOF
root="$(git rev-parse HEAD)"
commit <<'EOF'
ci: cache the cargo registry
EOF
if out="$("$gate" "$root..HEAD" 2>&1)" && grep -qF '1 commit(s) OK' <<< "$out"; then pass; else flunk 'range: clean' "$out"; fi
if out="$("$gate" 2>&1)" && grep -qF '1 commit(s) OK' <<< "$out"; then pass; else flunk 'no argument: HEAD alone' "$out"; fi
if out="$("$gate" "HEAD..HEAD" 2>&1)" && grep -qF 'no commits' <<< "$out"; then pass; else flunk 'range: empty' "$out"; fi
"$gate" 'no-such-ref..HEAD' >/dev/null 2>&1
if [ $? -eq 2 ]; then pass; else flunk 'range: an unknown ref is an error, not a pass'; fi

commit <<'EOF'
Fixed stuff.
EOF
badsha="$(git rev-parse --short HEAD)"
if out="$("$gate" "$root..HEAD" 2>&1)"; then
  flunk 'range: bad commit accepted'
elif grep -qF "✗ $badsha" <<< "$out"; then pass; else flunk 'range: bad commit not named' "$out"; fi
git reset -q --hard HEAD~1

commit <<'EOF'
fixup! ci: cache the cargo registry
EOF
if out="$("$gate" "$root..HEAD" 2>&1)"; then
  flunk 'range: fixup! accepted as pushed work'
elif grep -qF 'must be squashed' <<< "$out"; then pass; else flunk 'range: fixup! reason' "$out"; fi
if out="$("$gate" --local "$root..HEAD" 2>&1)"; then pass; else flunk 'range --local: fixup! allowed' "$out"; fi
git reset -q --hard HEAD~1

git switch -q -c topic
commit <<'EOF'
docs: describe the topic
EOF
git switch -q main
commit <<'EOF'
docs: describe main
EOF
git merge -q --no-ff --no-verify -m 'docs: join the topic' topic
if out="$("$gate" "$root..HEAD" 2>&1)"; then
  flunk 'range: merge commit accepted'
elif grep -qF 'a merge commit' <<< "$out"; then pass; else flunk 'range: merge reason' "$out"; fi
git reset -q --hard HEAD~1
git branch -q -D topic

# ── Hooks, end to end ──────────────────────────────────────────────────────
git config core.hooksPath "$repo/.githooks"

printf 'first\n' > notes.txt
git add notes.txt
cat > "$msg" <<'EOF'
docs: add the scratch notes
# a comment line, which git's cleanup drops
EOF
# -v -e: git appends its comment block, a scissors line and the diff, then hands
# that file to the hook; an editor that changes nothing stands in for a person.
if out="$(GIT_EDITOR=true git commit -q -v -e -F "$msg" 2>&1)" &&
    [ "$(git log -1 --format=%B | sed '/^$/d')" = 'docs: add the scratch notes' ]; then
  pass
else
  flunk 'commit-msg: comments and scissors are not the message' "$out"
fi

printf 'second\n' >> notes.txt
git add notes.txt
before="$(git rev-parse HEAD)"
if out="$(git commit -q -m 'Updated notes.' 2>&1)"; then
  flunk 'commit-msg: bad message committed'
elif [ "$(git rev-parse HEAD)" = "$before" ] && grep -qF 'COMMIT_EDITMSG' <<< "$out"; then
  pass
else
  flunk 'commit-msg: refusal unclear' "$out"
fi
git reset -q --hard

mkdir -p target
printf 'obj\n' > target/out.o
git add -f target/out.o
if out="$(git commit -q -m 'chore: add an object file' 2>&1)"; then
  flunk 'pre-commit: build output committed'
elif grep -qF 'cargo build output' <<< "$out"; then pass; else flunk 'pre-commit: reason' "$out"; fi
git rm -q --cached target/out.o
rm -rf target

git config tsuzuri.denylist "$terms"
printf 'a zorblax result\n' > report.txt
git add report.txt
if out="$(git commit -q -m 'docs: add a report' 2>&1)"; then
  flunk 'pre-commit: private term committed'
elif grep -qF 'report.txt:a zorblax result' <<< "$out"; then pass; else flunk 'pre-commit: private term reason' "$out"; fi
git rm -q --cached report.txt
rm -f report.txt
git config --unset tsuzuri.denylist

printf '# notes\n' > NOTES.md
git add NOTES.md
if out="$(git commit -q -m 'chore: add the notes' 2>&1)"; then
  flunk 'pre-commit: markdown committed'
elif grep -qF 'NOTES.md is a markdown file' <<< "$out"; then pass; else flunk 'pre-commit: markdown reason' "$out"; fi
git commit -q --no-verify -m 'chore: add the notes'
git rm -q NOTES.md
if out="$(git commit -q -m 'chore: remove the notes' 2>&1)"; then pass; else flunk 'pre-commit: removing markdown refused' "$out"; fi
git reset -q --hard HEAD~2

printf '# Tsuzuri\n' > README.md
printf '# Tsuzuri\n' > README.en.md
mkdir -p docs
printf '# How it works\n' > docs/how-it-works.md
printf '# Benchmark\n' > docs/benchmark.md
git add README.md README.en.md docs/how-it-works.md docs/benchmark.md
if out="$(git commit -q -m 'docs: add the readme and overview docs' 2>&1)"; then pass; else flunk 'pre-commit: allowed docs refused' "$out"; fi
printf '# other\n' > docs/other.md
git add docs/other.md
if out="$(git commit -q -m 'docs: add another doc' 2>&1)"; then
  flunk 'pre-commit: unapproved docs markdown committed'
elif grep -qF 'docs/other.md is a markdown file' <<< "$out"; then pass; else flunk 'pre-commit: unapproved docs markdown reason' "$out"; fi
git rm -q --cached docs/other.md
rm -f docs/other.md
mkdir -p sub
printf '# sub\n' > sub/README.md
git add sub/README.md
if out="$(git commit -q -m 'chore: add a nested readme' 2>&1)"; then
  flunk 'pre-commit: nested README committed'
elif grep -qF 'sub/README.md is a markdown file' <<< "$out"; then pass; else flunk 'pre-commit: nested README reason' "$out"; fi
git rm -q --cached sub/README.md
rm -rf sub

mkdir -p .claude
printf '{}\n' > .claude/settings.json
git add -f .claude/settings.json
if out="$(git commit -q -m 'chore: add the agent settings' 2>&1)"; then
  flunk 'pre-commit: agent configuration committed'
elif grep -qF '.claude/settings.json is agent configuration' <<< "$out"; then pass; else flunk 'pre-commit: agent configuration reason' "$out"; fi
git rm -q --cached .claude/settings.json
rm -rf .claude

git init -q --bare "$work/remote.git"
git remote add origin "$work/remote.git"
commit <<'EOF'
Bad message pushed.
EOF
if out="$(git push -q origin main 2>&1)"; then
  flunk 'pre-push: bad message pushed'
elif grep -qF 'push refused' <<< "$out" && ! git --git-dir="$work/remote.git" rev-parse -q --verify refs/heads/main >/dev/null; then
  pass
else
  flunk 'pre-push: refusal unclear' "$out"
fi
git reset -q --hard HEAD~1
if out="$(git push -q origin main 2>&1)"; then pass; else flunk 'pre-push: clean history refused' "$out"; fi

pushed="$(git rev-parse HEAD)"
printf '# notes\n' > NOTES.md
git add NOTES.md
git commit -q --no-verify -m 'chore: add the notes'
git rm -q NOTES.md
git commit -q --no-verify -m 'chore: remove the notes'
if out="$(git push -q origin main 2>&1)"; then
  flunk 'pre-push: markdown pushed'
elif grep -qF 'NOTES.md' <<< "$out" && [ "$(git --git-dir="$work/remote.git" rev-parse refs/heads/main)" = "$pushed" ]; then
  pass
else
  flunk 'pre-push: markdown refusal unclear' "$out"
fi
git reset -q --hard "$pushed"

# ── Result ─────────────────────────────────────────────────────────────────
printf '\n%d passed, %d failed\n' "$passed" "$failed"
[ "$failed" -eq 0 ]
