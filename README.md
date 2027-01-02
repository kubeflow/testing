# Kubeflow Testing

This repository hosts shared CI building blocks for the Kubeflow community: reusable GitHub Actions
and scripts that any Kubeflow Subproject can consume from its own `.github/workflows` or `Makefile`.
The goal is to reduce duplication across Kubeflow repositories and to give the maintainers one place
to align on CI best practices.

## Common Scripts

The following scripts are available.

### Checking license headers

Every source file needs the Apache 2.0 header from `hack/boilerplate/`. New files must use the
year-less header (`Copyright The Kubeflow Authors.`). The verifier rejects a hardcoded year on
files added relative to the base branch.

Run this script as follows:

```bash
python hack/boilerplate/boilerplate.py --base-ref master
```

Vendored third-party code that must keep its upstream license header can be skipped with
`--exclude`, which takes a Python regular expression matched (with `re.search`) against each
file's repository-relative path. Repeat the flag for multiple patterns:

```bash
python hack/boilerplate/boilerplate.py --base-ref main \
  --exclude '^third_party/' \
  --exclude '^internal/starrocks/mysqldriver/'
```

## Common GitHub Actions

The following GitHub actions are available.

### verify-boilerplate

Runs the license header check above against the calling repository. Check out the repository
with `fetch-depth: 0` first so the base branch can be resolved:

```yaml
- uses: actions/checkout@v5
  with:
    fetch-depth: 0
- uses: kubeflow/testing/.github/actions/verify-boilerplate@<commit-sha>
  with:
    base-ref: main
    # Optional: one regular expression per line; blank lines and # comments are ignored.
    exclude: |
      ^third_party/
      # Vendored go-sql-driver/mysql (MPL-2.0); keeps its upstream header.
      ^internal/starrocks/mysqldriver/
```

### contributor-report

Posts a comment on a pull request summarizing its author: Kubeflow org membership (from
[kubeflow/internal-acls](https://github.com/kubeflow/internal-acls)), GitHub account age, and the
issues and merged pull requests they have in the calling repository. If a report is already on the
pull request, it is edited in place rather than posted again.

The action runs its script from `kubeflow/testing`, so it does not need a checkout and never runs
pull-request code. Use the `pull_request_target` event so the report also works for pull requests
from forks. The report is about the author, which does not change between pushes, so run it only
when the pull request is opened:

```yaml
name: Contributor Report

on:
  pull_request_target:
    types: [opened]

permissions:
  contents: read
  issues: read
  pull-requests: write

jobs:
  contributor-report:
    if: github.event.pull_request.user.login != 'dependabot[bot]'
    runs-on: ubuntu-latest
    steps:
      - uses: kubeflow/testing/.github/actions/contributor-report@<tag>
        with:
          github-token: ${{ secrets.GITHUB_TOKEN }}
          # Optional: print the report to the job log instead of commenting.
          # dry-run: "true"
```

Replace `<tag>` with a release tag of `kubeflow/testing`, such as `v0.1.0`, so the action only
changes when you move to a newer tag.

To preview a report locally, run the script against a saved pull-request event payload:

```bash
pip install -r hack/contributor-report/requirements.txt
GITHUB_TOKEN="$(gh auth token)" GITHUB_REPOSITORY=kubeflow/pipelines \
  GITHUB_EVENT_PATH=event.json CONTRIBUTOR_REPORT_DRY_RUN=true \
  python hack/contributor-report/contributor_report.py
```

### pr-gate

Gates pull requests from contributors not listed in `OWNERS` on a maintainer-triaged issue:

1. Checks the PR author against the repository's `OWNERS` files (root and subdirectories; `approvers` and `reviewers`) on the default branch; listed owners pass without further checks. Dependabot, GitHub Actions (`github-actions[bot]`), and Renovate are exempt by default.
2. Requires non-owner PRs to target the default branch and reference a same-repository closing issue (`Fixes #N` in the PR description) that carries the maintainer admission label (`ready-for-pr` by default). PRs targeting other branches are closed because GitHub does not link their closing issues.
3. If the requirement is not met, the gate comments with guidance and closes the PR. If a maintainer in `OWNERS` reopens an auto-closed PR, it remains open.

For consuming repositories, the default pattern is a split `pull_request` + `workflow_run` workflow:

1. A minimal `pull_request` signal workflow runs with no token permissions and does not check out or execute PR code.
2. A privileged `workflow_run` workflow listens for the signal workflow's `requested` event, resolves the open PR from trusted workflow-run metadata, and invokes the composite action with that PR's number. A Kubeflow org member approves the PR's workflow runs separately.

This repository's [signal workflow](.github/workflows/pr-gate-trigger.yaml) and [privileged workflow](.github/workflows/pr-gate.yaml) are complete examples of this pattern. In the privileged job, invoke the action with the resolver outputs:

```yaml
- uses: kubeflow/testing/.github/actions/pr-gate@<commit-sha>
  with:
    pull-request-number: ${{ needs.resolve-pr.outputs.number }}
```

Repositories that opt in to `pull_request_target` can invoke the action directly without passing `pull-request-number` (it defaults to `github.event.pull_request.number`):

```yaml
- uses: kubeflow/testing/.github/actions/pr-gate@<commit-sha>
```

### ready-for-pr

Adds the `ready-for-pr` label to an issue when a user listed in the repository's `OWNERS` files
comments `/ready-for-pr` on a line of its own. This is the label that the [pr-gate](#pr-gate) action
requires on the linked issue. The command is ignored on pull requests and for users not in `OWNERS`.

Add this workflow to the calling repository as `.github/workflows/ready-for-pr.yaml`:

```yaml
name: Ready for PR

on:
  issue_comment: # zizmor: ignore[dangerous-triggers] no pull request code is checked out or run
    types:
      - created

permissions: {}

jobs:
  ready-for-pr:
    if: ${{ !github.event.issue.pull_request && contains(github.event.comment.body, '/ready-for-pr') }}
    runs-on: ubuntu-latest
    timeout-minutes: 5
    permissions:
      contents: read
      issues: write
    steps:
      - uses: kubeflow/testing/.github/actions/ready-for-pr@<commit-sha>
```

## Common GitHub Workflows

The following reusable workflows are available.

### gh-workflow-approve

Approves the waiting workflow runs of a fork pull request when a member of the Kubeflow GitHub
organization comments `/ok-to-test` on a line of its own, as Prow does. It approves the runs of
the pull request's current commit. The workflow never checks out or runs pull request code.

Add this workflow to the calling repository as `.github/workflows/gh-workflow-approve.yaml`:

```yaml
name: Approve Workflow Runs

permissions:
  actions: write
  contents: read
  pull-requests: read

on:
  issue_comment: # zizmor: ignore[dangerous-triggers] no pull request code is checked out or run
    types:
      - created

concurrency:
  group: ${{ github.workflow }}-${{ github.event.issue.number }}
  cancel-in-progress: true

jobs:
  ok-to-test:
    uses: kubeflow/testing/.github/workflows/gh-workflow-approve.yaml@<commit-sha>
```

## Contributing

We welcome contributions to enhance support for common Kubeflow infrastructure! Please see our
[CONTRIBUTING guide](CONTRIBUTING.md) for details.
