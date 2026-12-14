#!/bin/sh
# A part fails when any of its commands fails, not only its last.
set -eu
engine=$(cd "$(dirname "$0")/.." && pwd)/engine/ci-local.sh
dir=$(mktemp -d)
trap 'rm -rf "$dir"' EXIT
cat > "$dir/ci-parts.sh" <<'PARTS'
parts="early ok"
early_paths='.'
early() {
	false
	true
}
ok_paths='.'
ok() {
	true
	true
}
PARTS
cd "$dir"
git init -q .
if sh "$engine" --part early > /dev/null 2>&1; then
	echo "FAIL: a part whose first command fails passed" >&2
	exit 1
fi
sh "$engine" --part ok > /dev/null 2>&1 || { echo "FAIL: a passing part failed" >&2; exit 1; }
echo "part-fails: ok"
