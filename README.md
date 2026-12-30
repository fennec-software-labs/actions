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
# On the part's steps, later in the same job:
# if: fromJSON(steps.changes.outputs.parts).app
```

Run it as a step, not as a job of its own: see [One job, not three](#one-job-not-three).

### `part` (`fennec-software-labs/actions/part@v1`)

Runs one part function from `ci-parts.sh`, matching what runs locally. Set up the language toolchain first (`actions/setup-go`, `actions/setup-node`, etc.).

```yaml
- uses: fennec-software-labs/actions/part@v1
  with:
    part: app
```

### `merged` (`fennec-software-labs/actions/merged@v1`)

On a push to `main`, says whether this exact code already passed on its pull request, so the job can skip its checks. `passed` is `true` for a squash or merge commit of a pull request that was up to date with `main`, when this same workflow passed on its last commit. For a branch that was behind, a direct push, or when it can't tell, `passed` is `false` and everything runs. The run's summary says which, and why. See [Don't check a merge twice](#dont-check-a-merge-twice).

## One job, not three

On a private repo, GitHub rounds every job up to a whole minute. A job that only works out the changed parts takes seconds and bills a minute, and so does one that only runs the security checks. Put them in one job, with each part as steps:

```yaml
jobs:
  security:
    if: github.event.pull_request.draft != true
    runs-on: ubuntu-24.04
    timeout-minutes: 15
    steps:
      - id: checkout
        uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
        with:
          persist-credentials: false
          fetch-depth: 0
      - name: Security
        uses: fennec-software-labs/actions/security@v1
      - id: changes
        if: ${{ !cancelled() && steps.checkout.outcome == 'success' }}
        uses: fennec-software-labs/actions/changes@v1
      - name: "Part: app (Node)"
        if: ${{ !cancelled() && steps.changes.outcome == 'success' && fromJSON(steps.changes.outputs.parts).app }}
        uses: actions/setup-node@49933ea5288caeca8642d1e84afbd3f7d6820020 # v4
        with:
          node-version-file: .nvmrc
          cache: npm
      - name: "Part: app"
        if: ${{ !cancelled() && steps.changes.outcome == 'success' && fromJSON(steps.changes.outputs.parts).app }}
        uses: fennec-software-labs/actions/part@v1
        with:
          part: app
```

- **Security comes first, before `changes` too.** `changes` loads the change's own `ci-parts.sh`, and a part runs its code (`npm ci`, tests). Either could tamper with checks that run after it in the same job.
- **`!cancelled()`** still runs `changes` and the parts when security fails, so one run shows both results.
- **The job stays named `security`**, so a ruleset that requires that check keeps working, and now requires the parts too.
- **What's lost:** a part no longer has its own check on the pull request. The pull request shows one check, `security`; the failing step inside it says which part. The parts also wait for security (about 10 seconds) instead of running beside it.
- **Keep a separate job** for a part that needs another runner (a Mac), or one slow enough that running beside the rest is worth its own minutes. Give the first job `outputs: parts: ${{ steps.changes.outputs.parts }}`, and the second `needs: security` and this condition, which runs it even when security fails and skips it on a draft:

  ```yaml
  if: ${{ !cancelled() && needs.security.outputs.parts != '' && fromJSON(needs.security.outputs.parts).flutter }}
  ```

## Don't check a merge twice

A repo that keeps CI on pushes to `main` checks each merge again, to catch two pull requests that pass alone but not together. When the pull request was up to date with `main`, the merge is the same code that already passed. In the job above, make `merged` the first step and add a condition to the checkout and security steps:

```yaml
permissions:
  contents: read
  pull-requests: read # merged: which pull request the commit came from
  actions: read # merged: whether its checks passed

jobs:
  security:
    # ...
    steps:
      - id: merged
        uses: fennec-software-labs/actions/merged@v1
      - id: checkout
        if: steps.merged.outputs.passed != 'true'
        uses: actions/checkout@11d5960a326750d5838078e36cf38b85af677262 # v4
        with:
          persist-credentials: false
          fetch-depth: 0
      - name: Security
        if: steps.merged.outputs.passed != 'true'
        uses: fennec-software-labs/actions/security@v1
      # changes and the parts stay as they are: they already need the checkout.
```

A skipped run costs one billed minute. What to know:

- **Without `pull-requests: read` or `actions: read`** on a private repo, nothing breaks, but every check runs.
- **Every job in the pull request's run must have passed.** A job skipped on the pull request, such as a separate job for a part the change didn't touch, counts as not passed, and everything runs.
- **Only this workflow's run counts,** not other workflows or other apps' checks.
- **Not caught:** a vulnerability published between the pull request's run and the merge (the next run finds it), and a pull request moved to `main` from another base branch after its last run, whose run tested it with the old base.
- **Caches:** a cache saved on `main` is the one new pull requests can use. A skipped run saves none, so after a lockfile change new pull requests may install from scratch until a full run on `main`.
- **Not for deploys.** Use it on checks only.

## Running the engine locally

Repos with a `ci-parts.sh` at the root can run the exact same checks locally before pushing, with no GitHub CLI auth needed. Download `engine/ci-local.sh` from `raw.githubusercontent.com` at `v1` in a `Makefile` target:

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
