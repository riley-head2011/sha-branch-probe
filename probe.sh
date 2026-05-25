#!/usr/bin/env bash
# Probe whether GitHub will accept branch names that look like commit SHAs.
# Usage: GH_TOKEN=<token> ./probe.sh <context>
#   <context>  free-form tag for the report column ("actions" or "laptop")
set -u
set -o pipefail

CONTEXT="${1:-}"
if [[ -z "$CONTEXT" ]]; then
  echo "usage: GH_TOKEN=<token> $0 <context-tag>" >&2
  exit 2
fi

if [[ -z "${GH_TOKEN:-}" ]]; then
  echo "GH_TOKEN env var is required" >&2
  exit 2
fi

REPO="${REPO:-${GITHUB_REPOSITORY:-ornevo/sha-branch-probe}}"
SENTINEL_40="1111111111111111111111111111111111111111"
SENTINEL_64="1111111111111111111111111111111111111111111111111111111111111111"

# Resolve the SHA of main's tip so we can point new refs at it.
BASE_SHA="$(GH_TOKEN="$GH_TOKEN" gh api "repos/$REPO/git/refs/heads/main" --jq '.object.sha')"
if [[ -z "$BASE_SHA" ]]; then
  echo "failed to resolve base SHA of main" >&2
  exit 3
fi

echo "context=$CONTEXT repo=$REPO base_sha=$BASE_SHA"
echo "sentinel_40=$SENTINEL_40"
echo "sentinel_64=$SENTINEL_64"

# Pre-flight: ensure no sentinel refs exist from a prior run (idempotency).
for s in "$SENTINEL_40" "$SENTINEL_64"; do
  if GH_TOKEN="$GH_TOKEN" gh api -X DELETE "repos/$REPO/git/refs/heads/$s" >/dev/null 2>&1; then
    echo "preflight-cleanup: deleted refs/heads/$s"
  fi
done

RESULTS_JSON="${RESULTS_JSON:-results/results-$CONTEXT.json}"
mkdir -p "$(dirname "$RESULTS_JSON")"
echo "[]" > "$RESULTS_JSON"

record_attempt() {
  local path="$1" shape="$2" outcome="$3" detail="$4"
  local entry
  entry="$(jq -n \
    --arg ctx "$CONTEXT" \
    --arg path "$path" \
    --arg shape "$shape" \
    --arg outcome "$outcome" \
    --arg detail "$detail" \
    '{context:$ctx, path:$path, shape:$shape, outcome:$outcome, detail:$detail}')"
  jq ". += [$entry]" "$RESULTS_JSON" > "$RESULTS_JSON.tmp" && mv "$RESULTS_JSON.tmp" "$RESULTS_JSON"
  echo "[$CONTEXT/$path/$shape] $outcome :: $detail"
}

attempt_rest() {
  local sentinel="$1" shape="$2"
  local http_status body
  body="$(GH_TOKEN="$GH_TOKEN" gh api -X POST "repos/$REPO/git/refs" \
    -f "ref=refs/heads/$sentinel" \
    -f "sha=$BASE_SHA" \
    --include 2>&1)" || true
  http_status="$(echo "$body" | awk 'NR==1 {print $2}')"
  local first_msg
  first_msg="$(echo "$body" | tail -n +2 | tr -d '\n' | sed 's/^.*"message":"\([^"]*\)".*$/\1/' | head -c 200)"
  if [[ "$http_status" =~ ^2[0-9][0-9]$ ]]; then
    record_attempt "rest" "$shape" "accepted" "HTTP $http_status :: $first_msg"
  else
    record_attempt "rest" "$shape" "rejected" "HTTP $http_status :: $first_msg"
  fi
}

attempt_rest "$SENTINEL_40" "40-char"
attempt_rest "$SENTINEL_64" "64-char"

attempt_git_push() {
  local sentinel="$1" shape="$2"
  local tmpdir
  tmpdir="$(mktemp -d)"
  local auth_url="https://x-access-token:${GH_TOKEN}@github.com/${REPO}.git"
  local clone_out push_out rc
  clone_out="$(git clone --quiet "$auth_url" "$tmpdir/repo" 2>&1)" && rc=0 || rc=$?
  if [[ "$rc" != "0" ]]; then
    record_attempt "git-push" "$shape" "rejected" "clone failed exit=$rc :: $(echo "$clone_out" | tr '\n' ' ' | head -c 200)"
    rm -rf "$tmpdir"
    return
  fi
  push_out="$(git -C "$tmpdir/repo" push "$auth_url" "HEAD:refs/heads/$sentinel" 2>&1)" && rc=0 || rc=$?
  local one_line
  one_line="$(echo "$push_out" | tr '\n' ' ' | head -c 300)"
  if [[ "$rc" == "0" ]]; then
    record_attempt "git-push" "$shape" "accepted" "exit=0 :: $one_line"
  else
    record_attempt "git-push" "$shape" "rejected" "exit=$rc :: $one_line"
  fi
  rm -rf "$tmpdir"
}

attempt_git_push "$SENTINEL_40" "40-char"
attempt_git_push "$SENTINEL_64" "64-char"

attempt_graphql() {
  local sentinel="$1" shape="$2"
  local repo_id
  repo_id="$(GH_TOKEN="$GH_TOKEN" gh api graphql \
    -f query='query($owner:String!,$name:String!){repository(owner:$owner,name:$name){id}}' \
    -f owner="ornevo" -f name="sha-branch-probe" --jq '.data.repository.id')"
  local response
  response="$(GH_TOKEN="$GH_TOKEN" gh api graphql \
    -f query='mutation($repoId:ID!,$name:String!,$oid:GitObjectID!){createRef(input:{repositoryId:$repoId,name:$name,oid:$oid}){ref{name}}}' \
    -f repoId="$repo_id" \
    -f name="refs/heads/$sentinel" \
    -f oid="$BASE_SHA" \
    2>&1)" || true
  local one_line
  one_line="$(echo "$response" | tr '\n' ' ' | head -c 300)"
  if echo "$response" | jq -e '.data.createRef.ref.name' >/dev/null 2>&1; then
    record_attempt "graphql" "$shape" "accepted" "$one_line"
  else
    record_attempt "graphql" "$shape" "rejected" "$one_line"
  fi
}

attempt_graphql "$SENTINEL_40" "40-char"
attempt_graphql "$SENTINEL_64" "64-char"

# Independent verification: regardless of what each call reported,
# does the ref actually exist on the server right now?
for shape_pair in "40-char:$SENTINEL_40" "64-char:$SENTINEL_64"; do
  shape="${shape_pair%%:*}"
  sentinel="${shape_pair##*:}"
  # Use /branches/{name} for an exact-match lookup. /git/refs/heads/{name} is a prefix match.
  if GH_TOKEN="$GH_TOKEN" gh api "repos/$REPO/branches/$sentinel" >/dev/null 2>&1; then
    record_attempt "independent-check" "$shape" "ref-exists" "branch $sentinel is present on server"
  else
    record_attempt "independent-check" "$shape" "ref-absent" "no branch $sentinel on server"
  fi
done

# Markdown summary
SUMMARY_MD="${SUMMARY_MD:-results/summary-$CONTEXT.md}"
{
  echo "# Probe results ($CONTEXT)"
  echo
  echo "| Path | Shape | Outcome | Detail |"
  echo "|---|---|---|---|"
  jq -r '.[] | "| \(.path) | \(.shape) | \(.outcome) | \(.detail | gsub("\\|"; "\\\\|")) |"' "$RESULTS_JSON"
} > "$SUMMARY_MD"

echo "--- summary written to $SUMMARY_MD ---"
cat "$SUMMARY_MD"
