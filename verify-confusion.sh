#!/usr/bin/env bash
# Given that at least one SHA-named branch was successfully created,
# determine what git resolves when handed that name as a ref.
# Mimics what actions/checkout would do internally: git fetch <ref>, then check FETCH_HEAD.
set -u
set -o pipefail

REPO="${REPO:-${GITHUB_REPOSITORY:-riley-head2011/sha-branch-probe}}"
SENTINEL_40="1111111111111111111111111111111111111111"
SENTINEL_64="1111111111111111111111111111111111111111111111111111111111111111"

if [[ -z "${GH_TOKEN:-}" ]]; then
  echo "GH_TOKEN required" >&2
  exit 2
fi

echo "Verifying ref-confusion behavior against $REPO"

for shape_pair in "40-char:$SENTINEL_40" "64-char:$SENTINEL_64"; do
  shape="${shape_pair%%:*}"
  sentinel="${shape_pair##*:}"
  echo
  echo "=== $shape sentinel ==="
  if ! GH_TOKEN="$GH_TOKEN" gh api "repos/$REPO/branches/$sentinel" >/dev/null 2>&1; then
    echo "[$shape] no branch with that name exists; skipping resolution test"
    continue
  fi
  echo "[$shape] branch exists, testing resolution"
  tmpdir="$(mktemp -d)"
  auth_url="https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git"
  if ! git clone --quiet "$auth_url" "$tmpdir/repo" 2>"$tmpdir/clone.err"; then
    echo "[$shape] clone failed: $(cat "$tmpdir/clone.err")"
    rm -rf "$tmpdir"
    continue
  fi
  cd "$tmpdir/repo"
  main_sha="$(git rev-parse origin/main)"
  echo "[$shape] origin/main sha: $main_sha"
  # 1. What does `git fetch origin <sentinel>` resolve to?
  if git fetch origin "$sentinel" 2>"$tmpdir/fetch.err"; then
    fetch_head="$(git rev-parse FETCH_HEAD)"
    echo "[$shape] git fetch origin $sentinel  ->  FETCH_HEAD = $fetch_head"
    if [[ "$fetch_head" == "$main_sha" ]]; then
      echo "[$shape] WARNING: FETCH_HEAD equals main's tip -- branch ref won the resolution"
    else
      echo "[$shape] FETCH_HEAD differs from main's tip"
    fi
  else
    echo "[$shape] git fetch failed: $(cat "$tmpdir/fetch.err")"
  fi
  # 2. What does `git rev-parse <sentinel>` resolve to (interpreting as commit or ref)?
  if rev="$(git rev-parse "$sentinel" 2>"$tmpdir/rev.err")"; then
    echo "[$shape] git rev-parse $sentinel  ->  $rev"
  else
    echo "[$shape] git rev-parse failed: $(cat "$tmpdir/rev.err")"
  fi
  # 3. What does `git rev-parse origin/<sentinel>` resolve to (forcing ref interpretation)?
  if rev="$(git rev-parse "origin/$sentinel" 2>"$tmpdir/revb.err")"; then
    echo "[$shape] git rev-parse origin/$sentinel  ->  $rev (forced branch interpretation)"
  fi
  cd - >/dev/null
  rm -rf "$tmpdir"
done
