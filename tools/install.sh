#!/bin/sh
# Installs CI security tools at pinned versions, checking each one's
# SHA-256 against the value recorded here before it runs (the project's
# published checksum, verified when the version was set). Linux x86-64
# runners only. The tools action (action.yml) and the security action run
# it; nothing else should hold these versions.
#
#   sh install.sh gitleaks|osv-scanner|actionlint|golangci-lint ...
#
# To update one: change its version and checksum together, from the
# release's own checksums file, and say so in the PR.
set -eu
bin=${RUNNER_TEMP:-/tmp}/ci-tools
mkdir -p "$bin"
for tool in "$@"; do
case "$tool" in
gitleaks)
	url=https://github.com/gitleaks/gitleaks/releases/download/v8.28.0/gitleaks_8.28.0_linux_x64.tar.gz
	sum=a65b5253807a68ac0cafa4414031fd740aeb55f54fb7e55f386acb52e6a840eb ;;
osv-scanner)
	url=https://github.com/google/osv-scanner/releases/download/v2.2.4/osv-scanner_linux_amd64
	sum=7702cd1e5d9f5059dd9570f4ad967f27d3c5f5391b371ec937b384c238177f55 ;;
actionlint)
	url=https://github.com/rhysd/actionlint/releases/download/v1.7.8/actionlint_1.7.8_linux_amd64.tar.gz
	sum=be92c2652ab7b6d08425428797ceabeb16e31a781c07bc388456b4e592f3e36a ;;
golangci-lint)
	url=https://github.com/golangci/golangci-lint/releases/download/v2.15.0/golangci-lint-2.15.0-linux-amd64.tar.gz
	sum=9b7fe6a6bf6334b98decf8d86b11415ea7889afdabdd1959fdce23af2a9ebcea ;;
*)
	echo "unknown tool: $tool" >&2
	exit 2 ;;
esac
file="$bin/$(basename "$url")"
curl -fsSL --retry 3 -o "$file" "$url"
echo "$sum  $file" | sha256sum -c -
case "$file" in
*.tar.gz)
	tar -xzf "$file" -C "$bin"
	# golangci-lint unpacks into a folder of its own.
	find "$bin" -type f -name "$tool" -exec mv {} "$bin/$tool" \; 2>/dev/null || true ;;
*)
	mv "$file" "$bin/$tool" ;;
esac
chmod +x "$bin/$tool"
"$bin/$tool" --version 2>/dev/null || "$bin/$tool" version
done
# Later steps find them on the PATH; a caller using them in the same step
# adds "$RUNNER_TEMP/ci-tools" itself.
echo "$bin" >> "${GITHUB_PATH:-/dev/null}"
