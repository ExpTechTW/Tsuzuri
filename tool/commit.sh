#!/usr/bin/env bash
# What this commit is about to run into, before you write its message.
#
#     tool/commit.sh                    # the briefing
#     tool/commit.sh --message <file>   # also judge a draft message
#     tool/commit.sh --check            # also run the Rust tests (niced)
#     tool/commit.sh --hook             # problems only; .githooks/pre-commit uses it
#
# It reads and prints. It never stages, commits, fetches or changes a file.
# Read the output, then write the commit yourself. tool/check/commits.sh --format
# prints the format; this script tells you which parts of it this change meets.
#
# Blockers exit 1, which is what lets .githooks/pre-commit refuse the commit:
# build output, markdown or unpacked weights staged, a private term in the staged lines,
# or unpushed commits that fail tool/check/commits.sh. Everything else is a
# warning, said once and not enforced.
#
# Bash 3.2 compatible: it is what macOS ships as /bin/bash.
set -uo pipefail

# The gate next to this script, not the one under the current directory: the
# hooks and the self-test run it against other checkouts.
gate="$(cd "$(dirname "$0")" && pwd)/check/commits.sh"
root="$(git rev-parse --show-toplevel 2>/dev/null)" || {
  echo 'tool/commit.sh: not inside a git checkout' >&2
  exit 2
}
cd "$root" || exit 2

hook=0
run_tests=0
msg_file=''
while [ $# -gt 0 ]; do
  case "$1" in
    --hook) hook=1; shift ;;
    --check) run_tests=1; shift ;;
    --message) msg_file="${2:?--message needs a file}"; shift 2 ;;
    -h | --help) sed -n '2,17p' "$0"; exit 0 ;;
    *) echo 'usage: tool/commit.sh [--message <file>] [--check] [--hook]' >&2; exit 2 ;;
  esac
done
if [ -n "$msg_file" ]; then
  case "$msg_file" in /*) ;; *) msg_file="$OLDPWD/$msg_file" ;; esac
fi

# No colour through a pipe: an agent reading this gets the words, not escapes.
if [ -t 1 ]; then
  BOLD=$'\033[1m' DIM=$'\033[2m' RESET=$'\033[0m'
  RED=$'\033[31m' GREEN=$'\033[32m' YELLOW=$'\033[33m' BLUE=$'\033[34m'
else
  BOLD='' DIM='' RESET='' RED='' GREEN='' YELLOW='' BLUE=''
fi

tmp="$(mktemp -d "${TMPDIR:-/tmp}/tsz-brief.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

blockers=0
warnings=0
pending=''
# In --hook mode a section heading is printed only once the section has a
# problem to show: a commit that is fine costs one line of output, not forty.
heading() {
  if [ "$hook" = 1 ]; then pending="$*"; else printf '\n%s── %s ──%s\n' "$BOLD" "$*" "$RESET"; fi
}
flush() {
  if [ -n "$pending" ]; then printf '\n%s── %s ──%s\n' "$BOLD" "$pending" "$RESET"; pending=''; fi
}
ok()    { [ "$hook" = 1 ] || printf '  %s✓%s %s\n' "$GREEN" "$RESET" "$*"; }
line()  { [ "$hook" = 1 ] || printf '  %s\n' "$*"; }
note()  { [ "$hook" = 1 ] || printf '    %s%s%s\n' "$DIM" "$*" "$RESET"; }
warn()  { flush; printf '  %s!%s %s\n' "$YELLOW" "$RESET" "$*"; warnings=$((warnings + 1)); }
block() { flush; printf '  %s✗%s %s\n' "$RED" "$RESET" "$*"; blockers=$((blockers + 1)); }
# Follows a warn or block, so it prints in --hook mode too.
hint()  { printf '    %s%s%s\n' "$DIM" "$*" "$RESET"; }

list() { # <file> <max>: an indented list, cut at max
  local n
  n="$(wc -l < "$1" | tr -d ' ')"
  head -n "$2" "$1" | sed 's/^/      /'
  [ "$n" -le "$2" ] || printf '      … and %s more\n' "$((n - $2))"
}

# ── Where you are ──────────────────────────────────────────────────────────
heading 'Where you are'

branch="$(git symbolic-ref --short -q HEAD || echo "(detached)")"
line "branch   ${BLUE}${branch}${RESET}"
if git rev-parse --verify --quiet HEAD >/dev/null; then
  line "HEAD     $(git log -1 --format='%h %s')"
  has_head=1
else
  line 'HEAD     (no commits yet)'
  has_head=0
fi
git_dir="$(git rev-parse --git-dir)"
for state in rebase-merge rebase-apply MERGE_HEAD CHERRY_PICK_HEAD REVERT_HEAD; do
  if [ -e "$git_dir/$state" ]; then
    note "a $state is in progress: the state below lasts until it finishes"
  fi
done

# Unpushed means "on no remote-tracking ref". Nothing here fetches — a script
# that reaches the network on every run gets skipped — so this is as fresh as
# the last fetch.
if [ "$has_head" = 1 ]; then
  git rev-list HEAD --not --remotes > "$tmp/unpushed"
else
  : > "$tmp/unpushed"
fi
unpushed="$(wc -l < "$tmp/unpushed" | tr -d ' ')"
if upstream="$(git rev-parse --abbrev-ref --symbolic-full-name '@{u}' 2>/dev/null)"; then
  line "upstream $upstream, $unpushed unpushed commit(s)"
else
  line "upstream none, $unpushed commit(s) on no remote"
fi

# ── Working tree ───────────────────────────────────────────────────────────
heading 'Working tree'

git -c core.quotePath=false diff --cached --name-status > "$tmp/staged-status"
git -c core.quotePath=false diff --cached --name-only > "$tmp/staged"
git -c core.quotePath=false diff --cached --name-only --diff-filter=ACMR > "$tmp/staged-content"
git -c core.quotePath=false diff --name-only > "$tmp/unstaged"
git -c core.quotePath=false ls-files --others --exclude-standard > "$tmp/untracked"
n_staged="$(wc -l < "$tmp/staged" | tr -d ' ')"
n_unstaged="$(wc -l < "$tmp/unstaged" | tr -d ' ')"
n_untracked="$(wc -l < "$tmp/untracked" | tr -d ' ')"

if [ "$n_staged" -eq 0 ]; then
  warn 'nothing staged: the sections below describe an empty commit'
else
  ok "$n_staged file(s) staged"
  [ "$hook" = 1 ] || list "$tmp/staged-status" 20
fi
if [ "$n_unstaged" -gt 0 ]; then
  line "$n_unstaged file(s) modified but not staged"
  [ "$hook" = 1 ] || list "$tmp/unstaged" 12
fi
if [ "$n_untracked" -gt 0 ]; then
  line "$n_untracked untracked file(s)"
  [ "$hook" = 1 ] || list "$tmp/untracked" 12
  note 'CI sees only what is committed: a new file the change needs but nobody'
  note 'staged fails on the runner and nowhere else.'
fi

# ── What must not be committed ─────────────────────────────────────────────
heading 'What must not be committed'

# Public history keeps a blob forever; deleting it later does not shrink the
# clone. So the blockers here are about what would be permanent.
bad_before="$blockers"
while IFS= read -r f; do
  [ -n "$f" ] || continue
  case "$f" in
    target/* | */target/*) block "$f is cargo build output" ;;
    build/* | platform/*/build/*) block "$f is front-end build output" ;;
    out/*) block "$f is local output (out/ holds measurement and packing scratch)" ;;
    .DS_Store | */.DS_Store) block "$f is Finder metadata" ;;
    CLAUDE.local.md | */CLAUDE.local.md) block "$f holds local notes and stays out of the public repository" ;;
    .claude/* | */.claude/*) block "$f is agent configuration and stays out of the public repository" ;;
    # Code and weights only: the reasons live in code comments, where the next
    # person to change the code reads them. The allowed markdown files are the
    # top-level README (and README.<lang>.md), docs/how-it-works.md and
    # docs/benchmark.md. Removing any markdown file passes.
    README.md | README.*.md | docs/how-it-works.md | docs/benchmark.md) ;;
    *.[mM][dD] | *.[mM]arkdown) block "$f is a markdown file: this repository holds code and weights only (README, docs/how-it-works.md and docs/benchmark.md are the exceptions)" ;;
    *.env | .env.* | *.pem | *.p12 | *.key | *.mobileprovision) block "$f looks like a secret" ;;
  esac
  # Weights go through Git LFS: a .tsz as a plain blob is ~80 MB in every clone
  # of a public repository, forever.
  size="$(git cat-file -s ":$f" 2>/dev/null || echo 0)"
  pointer=0
  if [ "$size" -lt 1024 ]; then
    case "$(git cat-file -p ":$f" 2>/dev/null | head -n 1)" in
      'version https://git-lfs.github.com/spec/v1'*) pointer=1 ;;
    esac
  fi
  case "$f" in
    *.tsz)
      if [ "$pointer" = 0 ]; then
        block "$f is staged as a plain blob, not through Git LFS"
        hint 'git lfs install && git rm --cached '"$f"' && git add '"$f"
      fi
      continue
      ;;
  esac
  if [ "$size" -gt 5000000 ]; then
    block "$f is $((size / 1000000)) MB as a plain blob: large files go through Git LFS (.gitattributes)"
  fi
done < "$tmp/staged-content"
[ "$blockers" -gt "$bad_before" ] || ok 'no build output, local files, markdown or unpacked weights staged'

# ── What the change touches ────────────────────────────────────────────────
heading 'What the change touches'

# Path → scope, most specific first. A suggestion, not a rule: the scope is
# whatever area a user would file the change under. Kept in step with SCOPES in
# tool/check/commits.sh.
scope_of() {
  case "$1" in
    crates/tsuzuri-kernels/*) echo kernels ;;
    crates/tsuzuri-model/* | models/*) echo model ;;
    crates/tsuzuri-engine/*) echo engine ;;
    crates/tsuzuri-ffi/*) echo ffi ;;
    crates/tsuzuri-cli/*) echo cli ;;
    Cargo.lock) echo deps ;;
    platform/macos/pkg/* | platform/macos/package.sh | platform/macos/install.sh | \
      platform/macos/Info.plist | platform/macos/make_icon.swift | \
      platform/windows/installer/* | platform/windows/res/* | platform/windows/src/tsf/register.cpp | \
      platform/linux/docker/* | platform/linux/data/*) echo installer ;;
    platform/*.lproj/* | platform/linux/po/* | platform/windows/src/core/strings.h | \
      platform/macos/Shared/Strings.swift) echo l10n ;;
    platform/macos/SettingsApp/* | platform/macos/Shared/Settings.swift) echo settings ;;
    platform/macos/Sources/CandidatePanel.swift | platform/macos/Shared/CandidateView.swift | \
      platform/windows/src/core/candidate_layout.* | platform/windows/src/tsf/candidate_window.* | \
      platform/windows/src/tsf/theme.*) echo candidates ;;
    platform/macos/Sources/* | platform/windows/src/core/* | platform/windows/src/tsf/* | \
      platform/linux/src/*) echo composer ;;
  esac
}
# An engine change reaches every front end, so it is `all`.
platform_of() {
  case "$1" in
    crates/* | models/* | Cargo.toml | Cargo.lock) echo all ;;
    platform/macos/*) echo macos ;;
    platform/windows/*) echo windows ;;
    platform/linux/*) echo linux ;;
  esac
}

if [ "$n_staged" -gt 0 ]; then
  : > "$tmp/scopes"
  : > "$tmp/platforms"
  : > "$tmp/areas"
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    scope_of "$f" >> "$tmp/scopes"
    platform_of "$f" >> "$tmp/platforms"
    case "$f" in
      crates/*) echo engine >> "$tmp/areas" ;;
      platform/*) echo 'front ends' >> "$tmp/areas" ;;
      models/*) echo weights >> "$tmp/areas" ;;
      tool/* | .githooks/*) echo tooling >> "$tmp/areas" ;;
      .github/*) echo CI >> "$tmp/areas" ;;
      *.md | docs/*) echo docs >> "$tmp/areas" ;;
    esac
  done < "$tmp/staged"
  scopes="$(sort -u "$tmp/scopes" | tr '\n' ' ' | sed 's/ $//')"
  areas="$(sort -u "$tmp/areas" | tr '\n' ' ' | sed 's/ $//')"
  [ -z "$areas" ] || line "areas:     $areas"
  [ -z "$scopes" ] || line "scopes:    $scopes"

  n_scopes="$(sort -u "$tmp/scopes" | grep -c . || true)"
  if [ "$n_scopes" -eq 1 ]; then
    note "suggested scope: ($scopes)"
  elif [ "$n_scopes" -gt 1 ]; then
    note 'more than one area: no scope, unless one of them is clearly the point'
  fi
  # "One commit, one thing" cannot be checked; this is the shape worth a look.
  if [ "$n_scopes" -gt 2 ]; then
    warn "$n_scopes scopes in one commit: is this one thing? (one commit, one change)"
  fi

  if grep -qx all "$tmp/platforms"; then
    suggestion=all
  else
    suggestion="$(for p in macos windows linux; do grep -qx "$p" "$tmp/platforms" && echo "$p"; done |
      tr '\n' ',' | sed 's/,$//')"
    [ "$suggestion" != 'macos,windows,linux' ] || suggestion=all
  fi
  if [ -n "$suggestion" ]; then
    line "platforms: $suggestion"
    note "with changelog entries: Platform: $suggestion"
    note 'a front-end file can still serve all three (shared wording, engine glue): judge it'
  else
    note 'no engine or front-end file: usually no changelog entries and no Platform:'
  fi
else
  line 'nothing staged'
fi

# ── Localization ───────────────────────────────────────────────────────────
heading 'Localization'

# The interface ships in zh-Hant, ja and en. A string changed in one language
# and not the others ships that language ahead of the rest, or leaves a key that
# falls back to English without a word. Groups: macOS <lang>.lproj siblings, and
# the Linux gettext catalogues (English is the msgid in the C++ source).
: > "$tmp/l10n-keys"
while IFS= read -r f; do
  case "$f" in
    */en.lproj/* | */ja.lproj/* | */zh-Hant.lproj/*)
      sed -E 's#/(en|ja|zh-Hant)\.lproj/#/@LOC@.lproj/#' <<< "$f" >> "$tmp/l10n-keys" ;;
    platform/linux/po/*.po) echo 'platform/linux/po/@LOC@.po' >> "$tmp/l10n-keys" ;;
    platform/windows/src/core/strings.h)
      note "$f holds all three languages in one file: check each switch has all three" ;;
  esac
done < "$tmp/staged"
partial=0
while IFS= read -r key; do
  [ -n "$key" ] || continue
  if [ "$key" = 'platform/linux/po/@LOC@.po' ]; then
    langs='ja zh_TW'
  else
    langs='en ja zh-Hant'
  fi
  changed=''
  missing=''
  for l in $langs; do
    p="${key/@LOC@/$l}"
    git cat-file -e ":$p" 2>/dev/null || [ -e "$p" ] || continue
    if grep -qxF "$p" "$tmp/staged"; then changed="$changed $l"; else missing="$missing $l"; fi
  done
  if [ -n "$missing" ]; then
    warn "${key/@LOC@/*}: staged for${changed}, not for${missing}"
    partial=1
  fi
done < <(sort -u "$tmp/l10n-keys")
if [ "$partial" = 0 ]; then
  if [ -s "$tmp/l10n-keys" ]; then ok 'every localized file changed in all its languages'; else ok 'no localized files staged'; fi
fi

# ── Private terms ──────────────────────────────────────────────────────────
heading 'Private terms'

# Added lines only, as `path:text`, so an `allow:` entry can name a file. What
# a change removes is never a problem. Header lines are recognised only between
# `diff --git` and the first hunk, so content that starts with "+++" is content.
git -c core.quotePath=false diff --cached --no-color --no-ext-diff --no-textconv -U0 \
  --diff-filter=ACMR --src-prefix=a/ --dst-prefix=b/ |
  awk '/^diff --git /{ hdr = 1; next }
       hdr && /^\+\+\+ /{ p = substr($0, 5); sub(/^b\//, "", p); next }
       /^@@/{ hdr = 0; next }
       !hdr && /^\+/{ print p ":" substr($0, 2) }' > "$tmp/added"
cat "$tmp/staged-content" >> "$tmp/added"
if out="$("$gate" --scan "$tmp/added" 2>&1)"; then
  case "$out" in
    *skipped*)
      warn 'private term check skipped: git config tsuzuri.denylist is unset'
      hint 'tool/dev/setup.sh <the private term list>   # once per clone'
      ;;
    *) ok 'no private term in the staged lines' ;;
  esac
else
  block 'the staged lines carry private terms: this repository is public'
  printf '%s\n' "$out" | sed 's/^/  /'
fi

# ── The message ────────────────────────────────────────────────────────────
if [ "$hook" = 0 ]; then
  heading 'The message'
  cat <<'SHAPE'
    <type>(<scope>): <English summary, imperative, ASCII, ≤72, no period>

    Platform: all | macos,windows,linux (any of them)   ← required with entries

    <Category>(zh-Hant): <一行，使用者感覺得到的結果>
    <Category>(en-US): <the same line in English>
    <Category>(ja-JP): <同じ内容を日本語で>

  type      feat fix perf refactor docs test build ci style chore revert
  scope     kernels model engine ffi cli composer candidates settings
            installer l10n deps, or none for a cross-area change
  Category  New · Optimization · Fix, declared per line, not derived from type
  body      nothing else: no prose, reasons go in code comments
  never     Co-Authored-By, tool or model signatures, evaluation records
SHAPE
fi

# ── Gates ──────────────────────────────────────────────────────────────────
heading 'Gates'

if [ -n "$msg_file" ]; then
  if out="$("$gate" --message "$msg_file" 2>&1)"; then
    ok "draft message in $msg_file passes"
  else
    block "draft message in $msg_file does not pass"
    printf '%s\n' "$out" | grep -v 'check skipped' | sed 's/^/  /'
  fi
fi

if [ "$unpushed" -eq 0 ]; then
  ok 'no unpushed commits to judge'
elif out="$("$gate" --local HEAD --not --remotes 2>&1)"; then
  ok "unpushed: $(printf '%s\n' "$out" | grep '^commit gate:' | tail -n 1 | sed 's/^commit gate: //')"
else
  block 'unpushed commits do not pass the gate: fix them before they are public'
  printf '%s\n' "$out" | grep -v 'check skipped' | sed 's/^/  /'
fi

if [ "$run_tests" = 1 ]; then
  if command -v cargo >/dev/null 2>&1; then
    note 'cargo test --release --workspace (nice 10)'
    if nice -n 10 cargo test --release --workspace > "$tmp/cargo.log" 2>&1; then
      ok "cargo test passed ($(grep -c '^test result: ok' "$tmp/cargo.log" || true) test binaries)"
    else
      block 'cargo test failed'
      tail -n 30 "$tmp/cargo.log" | sed 's/^/      /'
    fi
  else
    warn 'cargo is not on PATH: tests not run'
  fi
fi

# ── Verdict ────────────────────────────────────────────────────────────────
if [ "$hook" = 1 ]; then
  if [ "$blockers" -gt 0 ]; then
    printf '\n  %s%d blocker(s)%s: commit refused. tool/commit.sh shows the full briefing;\n' "$RED" "$blockers" "$RESET"
    printf '  git commit --no-verify skips this when you mean it.\n'
    exit 1
  fi
  exit 0
fi

heading 'Verdict'
if [ "$blockers" -gt 0 ]; then
  printf '  %s%d blocker(s)%s, %d warning(s). Fix the blockers first.\n' "$RED" "$blockers" "$RESET" "$warnings"
  exit 1
fi
if [ "$warnings" -gt 0 ]; then
  printf '  %s%d warning(s)%s, no blockers. Read them, then commit.\n' "$YELLOW" "$warnings" "$RESET"
else
  printf '  %sclear%s. Commit, then run this again: it judges the commit you just wrote.\n' "$GREEN" "$RESET"
fi
note 'The format: tool/check/commits.sh --format'
