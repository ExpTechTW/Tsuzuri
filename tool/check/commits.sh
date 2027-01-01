#!/usr/bin/env bash
# Rejects a commit message that breaks the commit format (`--format` prints it).
#
# This is a gate, not a linter, because the message is the changelog and the
# repository is public: release notes are cut from the `Category(locale):` lines,
# and once a commit is pushed anyone can read it and nobody can edit it. The only
# repair is rewriting public history, which every existing clone then has to
# deal with. Catching it here keeps the repair at `git commit --amend`.
#
# Usage:
#   tool/check/commits.sh                        # HEAD alone (what a hook wants)
#   tool/check/commits.sh <rev-list args>        # e.g. origin/main..HEAD
#   tool/check/commits.sh --local <rev-list args>  # unpushed work: fixup! allowed
#   tool/check/commits.sh --message <file>       # a draft, before `git commit`
#   tool/check/commits.sh --scan <file|->        # private term list only
#   tool/check/commits.sh --format               # print the format
#
# Range mode passes its arguments to `git rev-list`, so the pre-push hook can ask
# for `<oid> --not --remotes=origin` on a first push. Merge commits in the range
# fail: they are generated, not written, and walking around them would let
# anything that arrived through a merge skip every rule below.
#
# `--scan` runs only the private term list (see denylist_scan) over any text.
# tool/commit.sh feeds it the staged diff and .githooks/pre-push the pushed one,
# so the list is read in exactly one place.
#
# Bash 3.2 compatible: it is what macOS ships as /bin/bash.
set -uo pipefail
# No globbing anywhere: words split from a message must stay words.
set -f
# fd 3 is the terminal's stderr even where a caller redirects fd 2 into a report.
exec 3>&2

readonly ALL_TYPES='feat|fix|perf|refactor|docs|test|build|ci|style|chore|revert'

# A closed list because the scope is how
# history is filtered (`git log --grep '^fix(engine)'`): a typo'd scope hides a
# commit from exactly the people looking for it.
readonly SCOPES='kernels model engine ffi cli composer candidates settings installer l10n deps'

# One changelog entry per line, so release notes are extracted by a regex
# rather than parsed out of prose.
readonly LINE_RE='^(New|Optimization|Fix)\(([A-Za-z]{2,3}(-[A-Za-z0-9]+)*)\):(.*)$'

# The interface ships in exactly these three (platform/macos/Resources/*.lproj,
# platform/linux/po/ with English as the msgid, platform/windows/src/core/strings.h),
# so every reader of a release note reads one of them. None is optional: a
# missing one means a whole audience gets a shorter list and no sign of it.
readonly LOCALES='zh-Hant en-US ja-JP'

readonly PLATFORMS='macos windows linux'

# Regexes live in variables: bash 3.2 and 4+ disagree about quoting inside an
# inline [[ =~ ]], and a variable means the same thing to both.
readonly SUBJECT_RE="^($ALL_TYPES)(\\(([a-z0-9-]+)\\))?: [^[:space:]]"
readonly PLATFORM_LINE_RE='^Platform: ([^[:space:]].*)$'
readonly PLATFORM_LIST_RE='^[a-z]+(, ?[a-z]+)*$'
readonly REVERTS_RE='^Reverts: ([0-9a-f]{7,64})$'
readonly SIGNOFF_RE='^Signed-off-by: .+'
readonly SUMMARY_MAX=72

# Word boundaries spelled out: BSD grep has no \b, and a \b it does not know
# matches nothing, silently — a check that passes everything on a Mac.
readonly B0='(^|[^[:alnum:]_])'
readonly B1='([^[:alnum:]_]|$)'
# A tool, agent or model crediting itself. Matched anywhere in the message.
# `cursor` alone is not here: an input method talks about the text cursor.
# Ambiguous model names only count with a version number after them.
readonly TOOL_RE="generated with|${B0}(claude|anthropic|openai|chatgpt|copilot|gemini|codex|deepseek|qwen)${B1}|${B0}gpt-?[0-9o]|${B0}(opus|sonnet|haiku)[ -]?[0-9]|noreply@anthropic|claude\\.(ai|com)|openai\\.com|cursor\\.(com|sh)|^(assisted|generated)-by:|^signed-off-by:.*\\[bot\\]"

# The format, printed from the lists above so that it cannot drift from them.
print_format() {
  cat <<FORMAT
Commit message format (what this gate checks):

    <type>(<scope>): <summary>

    Platform: <platforms>

    <Category>(zh-Hant): <changelog entry>
    <Category>(en-US): <changelog entry>
    <Category>(ja-JP): <changelog entry>

type      ${ALL_TYPES//|/ }
          feat, fix and perf need entries; revert needs a 'Reverts: <sha>' line
scope     optional, one of: $SCOPES
          leave it out when the change spans several of them
summary   English, printable ASCII, imperative, at most $SUMMARY_MAX characters,
          no final period; line 2 is blank
Platform  'all', or a comma-separated list of: ${PLATFORMS// /, }
          required with entries; engine changes (crates/, models/) are 'all'
entries   Category is New, Optimization or Fix: one line per change a user notices,
          the result and not the implementation, no measured numbers;
          each category has as many lines in every locale: $LOCALES
body      only Platform:, entry lines, Reverts:, Signed-off-by: and blank lines
never     Co-Authored-By, tool or model signatures, merge commits,
          pushed fixup!/squash!/amend! commits, terms from the private list
FORMAT
}

mode=range
local_work=0
msg_file=''
scan_file=''
case "${1:-}" in
  --message) mode=message; msg_file="${2:?--message needs a file}" ;;
  --scan) mode=scan; scan_file="${2:?--scan needs a file, or - for stdin}" ;;
  --local) local_work=1; shift ;;
  -h|--help) sed -n '2,26p' "$0"; exit 0 ;;
  --format) print_format; exit 0 ;;
esac

tmp="$(mktemp -d "${TMPDIR:-/tmp}/tsz-commits.XXXXXX")" || exit 2
trap 'rm -rf "$tmp"' EXIT

# ── Private term list ──────────────────────────────────────────────────────
#
# This repository is public and must never carry evaluation records: model
# scores, comparisons with other input methods, measurement logs, test-round
# results, or paths and links into the private repository where those live.
# The terms that identify such content are themselves that content, so they are
# not written here. The list lives in the private repository; each clone points
# at it with
#
#     git config tsuzuri.denylist <file>        (tool/dev/setup.sh <file> does it)
#
# File format: one extended regex per line, matched case-insensitively;
# `case:<regex>` matches case-sensitively; `allow:<regex>` drops a hit whose
# line matches it (staged lines look like `path:text`); `#` starts a comment.
#
# Unset (CI, a fresh clone): the check says it was skipped and passes. Set but
# unreadable: it fails, because whoever set it asked for the check and a moved
# file must not turn it off in silence.
denylist_said_skip=0
denylist_scan() { # <file> <label> → 0 clean or skipped, 1 hits or a broken list
  local input="$1" label="$2" dl n raw line kind pat rc flag found=0 shown
  dl="$(git config --type=path --get tsuzuri.denylist 2>/dev/null || true)"
  if [ -z "$dl" ]; then
    if [ "$denylist_said_skip" -eq 0 ]; then
      printf 'commit gate: private term check skipped (git config tsuzuri.denylist is unset)\n' >&3
      denylist_said_skip=1
    fi
    return 0
  fi
  case "$dl" in
    /*) ;;
    *) dl="$(git rev-parse --show-toplevel 2>/dev/null || pwd)/$dl" ;;
  esac
  if [ ! -r "$dl" ] || [ -d "$dl" ]; then
    printf '    tsuzuri.denylist points at %s, which cannot be read\n' "$dl" >&2
    printf '    fix the path, or turn the check off on purpose: git config --unset tsuzuri.denylist\n' >&2
    return 1
  fi

  : > "$tmp/pats"
  : > "$tmp/allow"
  n=0
  while IFS= read -r raw || [ -n "$raw" ]; do
    n=$((n + 1))
    line="${raw%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    case "$line" in
      '' | '#'*) continue ;;
      allow:*) printf '%s\n' "${line#allow:}" >> "$tmp/allow" ;;
      case:*) printf 'cs\t%s\t%s\n' "$n" "${line#case:}" >> "$tmp/pats" ;;
      *) printf 'ci\t%s\t%s\n' "$n" "$line" >> "$tmp/pats" ;;
    esac
  done < "$dl"

  if [ -s "$tmp/allow" ]; then
    printf '' | grep -E -f "$tmp/allow" >/dev/null 2>&1
    if [ $? -eq 2 ]; then
      printf '    an allow: line in %s is not a valid extended regex\n' "$dl" >&2
      return 1
    fi
  fi

  while IFS="$(printf '\t')" read -r kind n pat; do
    flag=-i
    [ "$kind" = cs ] && flag=
    grep -a -n -E ${flag:+"$flag"} -e "$pat" -- "$input" > "$tmp/hits" 2>/dev/null
    rc=$?
    if [ "$rc" -eq 2 ]; then
      printf '    line %s of %s is not a valid extended regex\n' "$n" "$dl" >&2
      found=1
      continue
    fi
    [ "$rc" -eq 0 ] || continue
    shown=0
    while IFS= read -r line; do
      if [ -s "$tmp/allow" ] && grep -a -q -E -f "$tmp/allow" <<< "${line#*:}"; then
        continue
      fi
      if [ "$shown" -eq 0 ]; then
        printf '    %s matches private term list line %s: %s\n' "$label" "$n" "$pat" >&2
      fi
      shown=$((shown + 1))
      if [ "$shown" -le 5 ]; then
        printf '        %s\n' "$(printf '%s' "$line" | cut -c1-160)" >&2
      fi
    done < "$tmp/hits"
    if [ "$shown" -gt 5 ]; then
      printf '        … and %s more\n' "$((shown - 5))" >&2
    fi
    [ "$shown" -eq 0 ] || found=1
  done < "$tmp/pats"
  return "$found"
}

if [ "$mode" = scan ]; then
  if [ "$scan_file" = - ]; then
    cat > "$tmp/scan"
    scan_file="$tmp/scan"
  fi
  [ -r "$scan_file" ] || { printf 'commit gate: cannot read %s\n' "$scan_file" >&2; exit 2; }
  if denylist_scan "$scan_file" 'content'; then
    exit 0
  fi
  cat >&2 <<'EOF'

This repository is public. Evaluation records (scores, comparisons with other
input methods, measurement logs, test-round results, private paths and links)
belong in the private repository, not in a file or a commit message here.
Remove them, or, for a hit that is not such a record, add an `allow:` line to
the private list.
EOF
  exit 1
fi

# ── One message ────────────────────────────────────────────────────────────
fail=0

check_one() { # <message file> <label> <strict: 1 for pushed work>
  local file="$1" label="$2" strict="$3"
  local subject type scope line first=1 lineno=0 prose=0 prose_first=''
  local entries='' platforms=0 platform='' reverts='' cat loc base n p seen
  local counts uneven distinct
  local problems="$tmp/problems"
  : > "$problems"
  bad() { printf '    %s\n' "$*" >> "$problems"; }

  # CRLF from a Windows editor would make every rule below fail for a reason
  # the author cannot see.
  tr -d '\r' < "$file" > "$tmp/msg"
  subject="$(head -n 1 "$tmp/msg")"
  tail -n +2 "$tmp/msg" > "$tmp/body"

  # 1. Nothing that credits a tool. A commit is authored by a person; a tool that
  #    writes itself into the record makes the history lie about who answers for
  #    the change. CLAUDE.md is a file name (agent notes), not a signature.
  sed -E 's/CLAUDE(\.local)?\.md//g' "$tmp/msg" > "$tmp/judged"
  if grep -Eqi 'co-?authored[- _]?by' "$tmp/judged"; then
    bad "no Co-Authored-By, in any form: a commit has one author, and it is a person"
  fi
  if grep -Fq '🤖' "$tmp/judged" || grep -Eqi -e "$TOOL_RE" "$tmp/judged"; then
    bad "no tool, agent or model signature ('Generated with', 🤖, model names)"
  fi

  # 2. Evaluation records. The message is public the moment it is pushed.
  denylist_scan "$tmp/msg" 'the message' 2>> "$problems"

  # fixup!/squash!/amend! are instructions to `git rebase --autosquash`, fine
  # while the work is local and wrong once it is public: they are not messages.
  case "$subject" in
    'fixup! '* | 'squash! '* | 'amend! '*)
      if [ "$strict" = 1 ]; then
        bad "a ${subject%%!*}! commit must be squashed before it is pushed: git rebase -i --autosquash <base>"
      fi
      report "$label" "$subject"
      return
      ;;
  esac

  # 3. The summary line.
  if [[ "$subject" =~ $SUBJECT_RE ]]; then
    type="${BASH_REMATCH[1]}"
    scope="${BASH_REMATCH[3]}"
    if [ -n "$scope" ]; then
      case " $SCOPES " in
        *" $scope "*) ;;
        *) bad "unknown scope '$scope': one of ${SCOPES// /, }, or none for a cross-area change" ;;
      esac
    fi
  else
    type=''
    bad "summary must be '<type>(<scope>): <summary>' with type one of ${ALL_TYPES//|/, }"
    case "$subject" in
      'Revert "'*) bad "  a git revert is written as 'revert: <summary>' plus a 'Reverts: <sha>' line" ;;
      'Merge '*) bad "  no merge commits: rebase instead" ;;
    esac
  fi
  if [ "${#subject}" -gt "$SUMMARY_MAX" ]; then
    bad "summary is ${#subject} characters; the limit is $SUMMARY_MAX"
  fi
  case "$subject" in
    *.) bad "summary must not end with a period" ;;
  esac
  # ASCII rather than a CJK range: one portable expression (BSD grep has no -P),
  # and it catches kana, Hangul and emoji in the same breath.
  if LC_ALL=C grep -q '[^ -~]' <<< "$subject"; then
    bad "summary must be plain ASCII English: 中文 and 日本語 belong in the entry lines"
  fi

  # 4. The body: entries and trailers only. No prose, because prose is where
  #    reasoning goes, reasoning is where evaluation results creep in, and this
  #    repository is public. Reasons live in code comments.
  while IFS= read -r line || [ -n "$line" ]; do
    lineno=$((lineno + 1))
    if [ "$first" = 1 ]; then
      first=0
      if [ -n "${line//[[:space:]]/}" ]; then
        bad "the second line must be blank: the summary is one line"
      fi
    fi
    [ -n "${line//[[:space:]]/}" ] || continue
    if [[ "$line" =~ $LINE_RE ]]; then
      cat="${BASH_REMATCH[1]}"
      loc="${BASH_REMATCH[2]}"
      if [ -z "${BASH_REMATCH[4]//[[:space:]]/}" ]; then
        bad "empty entry: $line"
      fi
      case " $LOCALES " in
        *" $loc "*) ;;
        *) bad "unknown locale '$loc' in '$line': one of ${LOCALES// /, }" ;;
      esac
      entries="$entries$cat $loc"$'\n'
    elif grep -Eqi '^(new|optimi[sz]ation|fix)[[:space:]]*[(:]|^(New|Optimization|Fix)[[:space:]]' <<< "$line"; then
      bad "malformed entry: $line"
      bad "  expected 'Category(locale): text', e.g. 'Fix(en-US): the candidate window …'"
    elif grep -Eqi '^platform[[:space:]]*:' <<< "$line"; then
      platforms=$((platforms + 1))
      if [[ "$line" =~ $PLATFORM_LINE_RE ]]; then
        platform="${BASH_REMATCH[1]}"
      else
        bad "write the trailer as 'Platform: <value>', got '$line'"
      fi
    elif [[ "$line" =~ $REVERTS_RE ]]; then
      reverts="${BASH_REMATCH[1]}"
    elif [[ "$line" =~ $SIGNOFF_RE ]]; then
      :
    else
      prose=$((prose + 1))
      [ -n "$prose_first" ] || prose_first="line $((lineno + 1)): $line"
    fi
  done < "$tmp/body"
  if [ "$prose" -gt 0 ]; then
    bad "no prose in the body ($prose line(s), first at $prose_first)"
    bad "  the body holds Platform:, the entry lines, Reverts: and Signed-off-by:;"
    bad "  reasons go in code comments"
  fi

  # 5. Entries. feat/fix/perf are the types a user notices; they must say so.
  case "$type" in
    feat | fix | perf)
      [ -n "$entries" ] || bad "a $type commit needs at least one 'New|Optimization|Fix(<locale>): ...' line per locale"
      ;;
    revert)
      [ -n "$reverts" ] || bad "a revert names what it reverts: 'Reverts: <sha>'"
      ;;
  esac
  if [ -n "$entries" ]; then
    for loc in $LOCALES; do
      if ! grep -q " $loc\$" <<< "$entries"; then
        bad "missing $loc entries: every entry is written in ${LOCALES// /, }"
      fi
    done
    # The locales are published as parallel lists, so they must pair up.
    for cat in New Optimization Fix; do
      counts=''
      base=''
      uneven=0
      for loc in $LOCALES; do
        n="$(printf '%s' "$entries" | grep -c "^$cat $loc\$")"
        counts="$counts${counts:+, }$loc $n"
        [ -n "$base" ] || base="$n"
        [ "$n" = "$base" ] || uneven=1
      done
      [ "$uneven" = 0 ] || bad "$cat entries do not pair up ($counts): one line per locale for each entry"
    done
  fi

  # 6. Platform. Required with entries: every release note entry carries its
  #    platforms, and a missing trailer used to mean "all" in silence. `all` is
  #    a decision; leaving the line out is not one.
  if [ "$platforms" -gt 1 ]; then
    bad "one Platform: line, with a comma-separated list if needed"
  fi
  if [ -n "$entries" ] && [ "$platforms" -eq 0 ]; then
    bad "Platform: is required with changelog entries: 'all', or any of macos, windows, linux (comma-separated)"
  elif [ -n "$platform" ]; then
    if [ "$platform" != all ]; then
      seen=' '
      distinct=0
      for p in $(printf '%s' "$platform" | tr ',' ' '); do
        case " $PLATFORMS " in
          *" $p "*) ;;
          *) bad "Platform: '$p' is not one of all, ${PLATFORMS// /, }"; continue ;;
        esac
        case "$seen" in
          *" $p "*) bad "Platform: '$p' is listed twice"; continue ;;
        esac
        seen="$seen$p "
        distinct=$((distinct + 1))
      done
      if ! [[ "$platform" =~ $PLATFORM_LIST_RE ]]; then
        bad "Platform: write the list as 'macos,linux' (commas, lower case), got '$platform'"
      fi
      # One spelling per fact, so `git log --grep 'Platform: all'` finds them all.
      [ "$distinct" -lt 3 ] || bad "Platform: all three platforms is written 'all'"
    fi
  fi

  report "$label" "$subject"
}

report() { # <label> <subject>
  if [ -s "$tmp/problems" ]; then
    printf '\n✗ %s  %s\n' "$1" "$2" >&2
    cat "$tmp/problems" >&2
    fail=1
  fi
}

if [ "$mode" = message ]; then
  [ -r "$msg_file" ] || { printf 'commit gate: cannot read %s\n' "$msg_file" >&2; exit 2; }
  check_one "$msg_file" 'draft' 0
  if [ "$fail" -ne 0 ]; then
    cat >&2 <<'EOF'

Nothing has been committed. Fix the message and try again: this is the cheap
moment, because a pushed message can only be repaired by rewriting public
history. tool/check/commits.sh --format prints the format.
EOF
    exit 1
  fi
  echo "commit gate: the draft message is OK"
  exit 0
fi

# ── A range ────────────────────────────────────────────────────────────────
if [ $# -eq 0 ]; then
  if ! git rev-parse --verify --quiet HEAD >/dev/null; then
    echo "commit gate: no commits yet"
    exit 0
  fi
  set -- --max-count=1 HEAD
fi
if ! git rev-list --parents "$@" > "$tmp/revs" 2> "$tmp/err"; then
  printf 'commit gate: git rev-list %s failed:\n' "$*" >&2
  sed 's/^/  /' "$tmp/err" >&2
  exit 2
fi
if [ ! -s "$tmp/revs" ]; then
  echo "commit gate: no commits in $*"
  exit 0
fi

count=0
strict=1
[ "$local_work" = 1 ] && strict=0
while read -r sha parents; do
  count=$((count + 1))
  short="$(git rev-parse --short "$sha")"
  case "$parents" in
    *' '*)
      printf '\n✗ %s  %s\n' "$short" "$(git log -1 --format=%s "$sha")" >&2
      printf '    a merge commit: history here is linear; rebase instead of merging\n' >&2
      fail=1
      continue
      ;;
  esac
  git log -1 --format=%B "$sha" > "$tmp/one"
  check_one "$tmp/one" "$short" "$strict"
done < "$tmp/revs"

if [ "$fail" -ne 0 ]; then
  cat >&2 <<'EOF'

A commit message cannot be edited in place. While the commits are unpushed:

    git commit --amend             # the last commit
    git rebase -i <base>           # older ones: mark them `reword`

Once pushed, this repository is public: rewriting its history means a force
push that every clone has to recover from. tool/check/commits.sh --format
prints the format.
EOF
  exit 1
fi
echo "commit gate: $count commit(s) OK"
