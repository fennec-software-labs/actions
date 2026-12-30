# Parts for this repository's own CI (exercised by ./changes and ./part).
# shellcheck shell=sh disable=SC2034
parts="shell"

shell_paths='\.sh$'
shell() {
	sh -n tools/install.sh &&
		sh -n engine/ci-local.sh &&
		sh -n merged/merged.sh &&
		sh tests/part-fails.sh &&
		sh tests/local-runs.sh &&
		sh tests/merged.sh
}
