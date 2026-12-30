#!/bin/sh
# A merge skips its checks only when the same code already passed on its
# pull request. gh is a stand-in that answers from files; no network.
set -eu
script=$(cd "$(dirname "$0")/.." && pwd)/merged/merged.sh
dir=$(mktemp -d)
trap 'rm -rf "${dir:?}"' EXIT
mkdir "$dir/bin" "$dir/api"
cat > "$dir/bin/gh" <<'STUB'
#!/bin/sh
# gh api PATH: the matching file, or an error when it's empty.
case "$2" in
repos/o/r/git/commits/merge) f=commit ;;
repos/o/r/commits/merge/pulls) f=pulls ;;
repos/o/r/git/commits/head) f=head ;;
repos/o/r/compare/old...head) f=compare ;;
"repos/o/r/actions/runs?head_sha=head&event=pull_request&per_page=100") f=runs ;;
"repos/o/r/actions/runs/7/jobs?per_page=100") f=jobs ;;
*) echo "unexpected call: $*" >> "$API/unexpected"; exit 1 ;;
esac
[ -s "$API/$f" ] || { echo "HTTP 403" >&2; exit 1; }
cat "$API/$f"
STUB
chmod +x "$dir/bin/gh"
PATH=$dir/bin:$PATH
export PATH API="$dir/api"
export GITHUB_REPOSITORY=o/r GITHUB_SHA=merge GITHUB_REF_NAME=main
export GITHUB_WORKFLOW_REF=o/r/.github/workflows/ci.yml@refs/heads/main
export GITHUB_OUTPUT="$dir/output" GITHUB_STEP_SUMMARY="$dir/summary"

put() { printf '%s\n' "$2" > "$API/$1"; }
run() { # id number conclusion [path]
	printf '{"id":%s,"run_number":%s,"status":"completed","conclusion":"%s","event":"pull_request","head_sha":"head","path":"%s"}' \
		"$1" "$2" "$3" "${4:-.github/workflows/ci.yml}"
}
pull() { # merged_at base
	printf '[{"number":5,"merged_at":%s,"merge_commit_sha":"merge","base":{"ref":"%s"},"head":{"sha":"head"}}]' "$1" "$2"
}
# An up-to-date pull request, squashed, whose run passed.
reset() {
	event=push
	before=old
	put commit '{"tree":{"sha":"tree"},"parents":[{"sha":"old"}]}'
	put pulls "$(pull '"2026-01-01T00:00:00Z"' main)"
	put head '{"tree":{"sha":"tree"}}'
	put compare '{"behind_by":0}'
	put runs "{\"workflow_runs\":[$(run 7 1 success)]}"
	put jobs '{"total_count":1,"jobs":[{"conclusion":"success"}]}'
	: > "$API/unexpected"
}
bad() { cat "$dir/log" "$API/unexpected" >&2; echo "FAIL: $*" >&2; exit 1; }
expect() { # true|false what
	: > "$GITHUB_OUTPUT"
	: > "$GITHUB_STEP_SUMMARY"
	GITHUB_EVENT_NAME=$event BEFORE=$before sh "$script" > "$dir/log" 2>&1 || bad "$2: the step failed"
	[ "$(cat "$GITHUB_OUTPUT")" = "passed=$1" ] || bad "$2: expected passed=$1"
	[ ! -s "$API/unexpected" ] || bad "$2: a call the test doesn't know"
	[ "$event" != push ] || [ -s "$GITHUB_STEP_SUMMARY" ] || bad "$2: no reason in the summary"
	reset
}

reset
expect true "a squash of an up-to-date pull request that passed"
put commit '{"tree":{"sha":"tree"},"parents":[{"sha":"old"},{"sha":"head"}]}'
expect true "a merge commit of an up-to-date pull request that passed"
put runs "{\"workflow_runs\":[$(run 7 2 success),$(run 6 1 skipped)]}"
expect true "a draft's skipped run, then a pass once ready"

put head '{"tree":{"sha":"other"}}'
put compare '{"behind_by":1}'
expect false "a behind branch"
put compare '{"behind_by":1}'
expect false "a behind branch that ends in the same tree"
put head '{"tree":{"sha":"other"}}'
expect false "a tree that differs"

put runs "{\"workflow_runs\":[$(run 7 1 failure)]}"
expect false "a failed run"
put runs "{\"workflow_runs\":[$(run 7 1 skipped)]}"
expect false "a skipped run"
put runs "{\"workflow_runs\":[$(run 8 2 failure),$(run 7 1 success)]}"
expect false "a pass, then a failure on the same commit"
put runs "{\"workflow_runs\":[$(run 7 1 success .github/workflows/other.yml)]}"
expect false "only another workflow passed"
put runs '{"workflow_runs":[]}'
expect false "no run"
put jobs '{"total_count":2,"jobs":[{"conclusion":"success"},{"conclusion":"skipped"}]}'
expect false "a job skipped in a run that passed"
put jobs '{"total_count":101,"jobs":[{"conclusion":"success"}]}'
expect false "more jobs than one page shows"
put jobs '{"total_count":0,"jobs":[]}'
expect false "a run with no jobs"

put pulls '[]'
expect false "a direct push"
put pulls "$(pull null main)"
expect false "a pull request that isn't merged"
put pulls "$(pull '"2026-01-01T00:00:00Z"' dev)"
expect false "a pull request into another branch"
before=older
expect false "a push of several commits"
event=pull_request before=""
expect false "a pull request's own run"

for f in commit pulls head compare runs jobs; do
	: > "$API/$f"
	expect false "no answer for $f"
	put "$f" 'not json'
	expect false "a broken answer for $f"
done
echo "merged: ok"
