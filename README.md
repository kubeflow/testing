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

### gh-workflow-stale

Marks issues and pull requests without recent activity with the `lifecycle/stale` label, and closes
them if they stay inactive. The messages and the label are shared, while each calling repository
keeps its own schedule and policy.

Add this workflow to the calling repository as `.github/workflows/gh-workflow-stale.yaml`:

```yaml
name: Mark stale issues and pull requests

permissions:
  actions: write # lets actions/stale update its saved progress between runs
  issues: write
  pull-requests: write

on:
  schedule:
    - cron: "0 */5 * * *"

jobs:
  stale:
    uses: kubeflow/testing/.github/workflows/gh-workflow-stale.yaml@<commit-sha>
    # Optional: override the default policy. Omitted inputs keep their defaults.
    with:
      days-before-stale: 60
      exempt-issue-labels: lifecycle/frozen,good first issue
      exempt-all-milestones: true
```

The called workflow cannot elevate its permissions beyond those granted by the caller, so the calling
workflow must grant all three.

| Input                   | Type    | Default            | Description                                              |
| ----------------------- | ------- | ------------------ | -------------------------------------------------------- |
| `days-before-stale`     | number  | `90`               | Days without activity before marking as stale            |
| `days-before-close`     | number  | `20`               | Days without activity before closing once stale          |
| `exempt-issue-labels`   | string  | `lifecycle/frozen` | Comma-separated labels that exempt an issue              |
| `exempt-pr-labels`      | string  | `lifecycle/frozen` | Comma-separated labels that exempt a pull request        |
| `exempt-all-milestones` | boolean | `false`            | Exempt every issue and pull request that has a milestone |

Overriding `exempt-issue-labels` or `exempt-pr-labels` replaces the default instead of adding to it.
Include `lifecycle/frozen` in the override to retain that exemption.

## Contributing

We welcome contributions to enhance support for common Kubeflow infrastructure! Please see our
[CONTRIBUTING guide](CONTRIBUTING.md) for details.
