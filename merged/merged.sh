#!/bin/sh
# Decides whether a push needs its checks (action.yml runs it). It writes
# passed=true only when all of these hold:
#
#   1. The push is one commit on top of the branch, or one merge commit: the
#      merge of a pull request into this branch.
#   2. The pull request's head has the same tree as that commit, and
#      contains the commit the branch was at before (it was up to date).
#   3. This same workflow's latest pull_request run on that head passed, and
#      so did every job in it. A skipped job (a draft) isn't a pass.
#
# 2 is what makes the pull request's run count for this code: GitHub tests
# a pull request merged into its base, which is the head's own tree only
# when the head already contains the base.
#
# Anything else, an API error included, writes passed=false.
set -eu

finish() { # true|false reason
	echo "passed=$1" >> "$GITHUB_OUTPUT"
	echo "$2"
	echo "$2" >> "$GITHUB_STEP_SUMMARY"
	exit 0
}
run_all() { finish false "Running every check: $1."; }
get() { gh api "repos/$GITHUB_REPOSITORY/$1"; }

[ "$GITHUB_EVENT_NAME" = push ] || {
	echo "passed=false" >> "$GITHUB_OUTPUT"
	echo "Not a push: the checks run."
	exit 0
}

# 1. The pull request this commit is the merge of.
why="couldn't read the pushed commit"
commit=$(get "git/commits/$GITHUB_SHA") || run_all "$why"
parent=$(printf '%s' "$commit" | jq -r '.parents[0].sha // ""') || run_all "$why"
tree=$(printf '%s' "$commit" | jq -r '.tree.sha // ""') || run_all "$why"
[ -n "$tree" ] || run_all "$why"
[ -n "$parent" ] && [ "$parent" = "${BEFORE:-}" ] ||
	run_all "the push isn't a single squash or merge commit"

why="couldn't look up the pull request (the job needs pull-requests: read)"
pulls=$(get "commits/$GITHUB_SHA/pulls") || run_all "$why"
pull=$(printf '%s' "$pulls" | jq -r --arg sha "$GITHUB_SHA" --arg branch "$GITHUB_REF_NAME" '
	[.[] | select(.merged_at != null and .merge_commit_sha == $sha and .base.ref == $branch)][0]
	| if . then "\(.number) \(.head.sha)" else "" end') || run_all "$why"
[ -n "$pull" ] || run_all "the commit isn't the merge of a pull request"
number=${pull%% *}
head=${pull#* }

# 2. The same tree, and up to date.
why="couldn't compare #$number with the merge"
head_commit=$(get "git/commits/$head") || run_all "$why"
head_tree=$(printf '%s' "$head_commit" | jq -r '.tree.sha // ""') || run_all "$why"
[ "$head_tree" = "$tree" ] || run_all "the merge isn't the same code as #$number's last commit"
compare=$(get "compare/$BEFORE...$head") || run_all "$why"
behind=$(printf '%s' "$compare" | jq -r '.behind_by') || run_all "$why"
[ "$behind" = 0 ] || run_all "#$number was behind $GITHUB_REF_NAME when it merged"

# 3. This workflow passed on it.
why="couldn't read #$number's runs (the job needs actions: read)"
workflow=${GITHUB_WORKFLOW_REF%%@*}
workflow=${workflow#"$GITHUB_REPOSITORY/"}
runs=$(get "actions/runs?head_sha=$head&event=pull_request&per_page=100") || run_all "$why"
run=$(printf '%s' "$runs" | jq -r --arg path "$workflow" --arg head "$head" '
	[.workflow_runs[] | select(.event == "pull_request" and .head_sha == $head
		and (.path | sub("@.*"; "")) == $path)]
	| max_by(.run_number)
	| if . then "\(.id) \(.status) \(.conclusion)" else "" end') || run_all "$why"
[ -n "$run" ] || run_all "this workflow has no run on #$number's last commit"
[ "${run#* }" = "completed success" ] || run_all "this workflow's last run on #$number didn't pass"
run=${run%% *}
jobs=$(get "actions/runs/$run/jobs?per_page=100") || run_all "$why"
all_passed=$(printf '%s' "$jobs" | jq -r '
	(.jobs | length) > 0 and (.jobs | length) == .total_count
	and all(.jobs[]; .conclusion == "success")') || run_all "$why"
[ "$all_passed" = true ] || run_all "a job was skipped or didn't pass in #$number's run"

url=${GITHUB_SERVER_URL:-https://github.com}/$GITHUB_REPOSITORY/actions/runs/$run
finish true "Checks skipped: this exact code already passed on #$number (commit $head, run $url)."
