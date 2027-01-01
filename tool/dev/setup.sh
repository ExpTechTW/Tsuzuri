#!/bin/sh
# One-time developer setup, after cloning:
#
#     tool/dev/setup.sh [<private term list>]
#
# 1. `git config core.hooksPath .githooks`: from then on every commit and push in
#    this clone goes through the hooks. That setting replaces
#    .git/hooks, so .githooks also carries Git LFS's hooks; pre-push chains to
#    `git lfs pre-push`, which is what uploads the weights.
# 2. With an argument, `git config tsuzuri.denylist <absolute path>`: the list of
#    terms that must never appear in this public repository. It lives outside it
#    (the terms are themselves what the list keeps out), so each clone points at
#    it. Without one, the term check says it skipped and passes.
# 3. Checks that Git LFS is set up and the weights are real files, not pointers.
#
# Nothing else is changed, and running it twice does no harm.
set -eu

list=''
if [ $# -gt 0 ]; then
  case $1 in
    -h | --help) sed -n '2,16p' "$0"; exit 0 ;;
  esac
  # Checked before anything is set, so a typo changes nothing.
  if [ ! -f "$1" ] || [ ! -r "$1" ]; then
    echo "cannot read $1: nothing changed" >&2
    exit 1
  fi
  # Absolute and normalised: the value outlives the directory it was typed in.
  list="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"
fi

root=$(git rev-parse --show-toplevel)
cd "$root"

git config core.hooksPath .githooks
hooks=''
for h in .githooks/*; do hooks="$hooks ${h#.githooks/}"; done
echo "hooks: core.hooksPath = .githooks ($hooks )"

[ -z "$list" ] || git config tsuzuri.denylist "$list"
current=$(git config --type=path --get tsuzuri.denylist || true)
if [ -n "$current" ]; then
  echo "private terms: tsuzuri.denylist = $current"
  [ -r "$current" ] || echo "  ! that file cannot be read: every commit will be refused until it can" >&2
else
  echo 'private terms: tsuzuri.denylist is unset, so that check is skipped'
  echo '  tool/dev/setup.sh <the private term list>   # once you have it'
fi

if ! command -v git-lfs >/dev/null 2>&1; then
  echo '! git-lfs is not on PATH: install it (brew install git-lfs / apt install git-lfs)' >&2
elif [ -z "$(git config --get filter.lfs.process || true)" ]; then
  # --skip-repo: filters only. The hooks are already in .githooks.
  echo '! Git LFS filters are not configured: git lfs install --skip-repo' >&2
fi
for f in models/*.tsz; do
  [ -f "$f" ] || continue
  if head -c 40 "$f" | grep -q '^version https://git-lfs'; then
    echo "! $f is an LFS pointer, not the weights: git lfs pull" >&2
  fi
done
