# Fennec Actions

Shared GitHub Actions for security checks, pinned CI tool installation, and a single checks engine that runs the same parts locally and in CI on Linux x86-64 runners (`ubuntu-24.04`).

## Actions

### `tools` (`fennec-software-labs/actions/tools@v1`)

Installs pinned, SHA-256-verified binaries (`gitleaks`, `osv-scanner`, `actionlint`, `golangci-lint`) and adds them to `GITHUB_PATH`. Tool versions and checksums live in one place: `tools/install.sh`.

```yaml
- uses: fennec-software-labs/actions/tools@v1
  with:
    tools: golangci-lint
```

### `security` (`fennec-software-labs/actions/security@v1`)

Runs baseline security checks on a repository after a full-history checkout (`fetch-depth: 0`):

- **gitleaks**: checks new commits (or full history on a first push) for secrets.
- **osv-scanner**: checks dependency lockfiles for known vulnerabilities (respects the caller's `osv-scanner.toml`).
- **actionlint + zizmor**: runs on `.github` when workflows change (or always when `workflows: "true"`).

```yaml
- uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
  with:
    persist-credentials: false
    fetch-depth: 0
- uses: fennec-software-labs/actions/security@v1
```

### `changes` (`fennec-software-labs/actions/changes@v1`)

Reads `ci-parts.sh` at the repository root and outputs a JSON map (`parts`) showing which parts the current change touches. A change to `.github/workflows/` or `ci-parts.sh`, or no usable base commit, marks every part `true`.

```yaml
- id: changes
  uses: fennec-software-labs/actions/changes@v1
# In downstream jobs:
# if: fromJSON(needs.changes.outputs.parts).app
```

### `part` (`fennec-software-labs/actions/part@v1`)

Runs one part function from `ci-parts.sh`, matching what runs locally. Set up the language toolchain first (`actions/setup-go`, `actions/setup-node`, etc.).

```yaml
- uses: fennec-software-labs/actions/part@v1
  with:
    part: app
```

## Running the engine locally

Repos with a `ci-parts.sh` at the root can run the exact same checks locally before pushing, with no GitHub CLI auth needed. Fetch `engine/ci-local.sh` from `raw.githubusercontent.com` at `v1`:

```sh
curl -fsSL https://raw.githubusercontent.com/fennec-software-labs/actions/v1/engine/ci-local.sh | sh
```

Or cache it in a `Makefile` target:

```makefile
ci:
	@mkdir -p ~/.cache/fennec-ci
	@curl -fsSL https://raw.githubusercontent.com/fennec-software-labs/actions/v1/engine/ci-local.sh -o ~/.cache/fennec-ci/ci-local.sh
	@sh ~/.cache/fennec-ci/ci-local.sh
```

Set `ALL=1` to run every part regardless of git diff.

## Versioning

Major tags such as `v1` track compatible updates (tool version bumps and bug fixes) within that major version. Breaking changes to inputs or behavior will bump the major tag (`v2`).

## License

Apache-2.0. See [LICENSE](LICENSE).
