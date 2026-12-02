# Fennec Actions

Shared GitHub Actions for security checks and pinned CI tool installation on Linux x86-64 runners (`ubuntu-24.04`).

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
- uses: actions/checkout@v4
  with:
    persist-credentials: false
    fetch-depth: 0
- uses: fennec-software-labs/actions/security@v1
```

## Versioning

Major tags such as `v1` track compatible updates (tool version bumps and bug fixes) within that major version. Breaking changes to inputs or behavior will bump the major tag (`v2`).

## License

Apache-2.0. See [LICENSE](LICENSE).
