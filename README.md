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

Gates pull requests from external contributors on a maintainer-triaged issue:

1. Looks up the PR author in [`kubeflow/internal-acls` `org.yaml`](https://github.com/kubeflow/internal-acls/blob/master/github-orgs/kubeflow/org.yaml); Kubeflow org admins and members pass without further checks.
2. Exempts configured bot accounts (`dependabot[bot]` and `renovate[bot]` by default).
3. Treats external PRs already carrying the approval label (`ok-to-test` by default) as admitted; otherwise requires external contributors to reference a same-repository closing issue (`Fixes #N` on its own line in the PR description, including for PRs targeting release branches) that carries the maintainer admission label (`ready` by default).
4. When admitted, adds `ok-to-test` and removes `needs-ok-to-test`. Approval of pending `action_required` fork workflow runs is opt-in (`approve-workflows: "true"`; default: `false`) and requires the `actions: write` permission when enabled. Otherwise, the gate comments with admission guidance and closes the PR. If maintainers in `OWNERS` reopen an auto-closed PR, the PR remains open and is admitted without auto-closing again.

For consuming repositories, use a split workflow pattern:

1. A minimal `pull_request` signal workflow runs with no token permissions and does not check out or execute PR code.
2. A privileged `workflow_run` workflow listens for the signal workflow's `requested` event, resolves the open PR from trusted workflow-run metadata, and invokes the composite action with that PR's number and head SHA.

Fork PRs may have an empty `workflow_run.pull_requests` array. Resolve the PR by matching the workflow run's head repository, branch, and SHA against open PRs, and continue only when exactly one PR matches. Do not use artifacts from the signal run or check out the PR head in the privileged workflow.

This repository's [signal workflow](.github/workflows/pr-gate-trigger.yaml) and [privileged workflow](.github/workflows/pr-gate.yaml) are complete examples of this pattern. In the privileged job, invoke the action with the resolver outputs:

```yaml
- uses: kubeflow/testing/.github/actions/pr-gate@<commit-sha>
  with:
    admission-label: ready
    pull-request-number: ${{ needs.resolve-pr.outputs.number }}
    pull-request-head-sha: ${{ needs.resolve-pr.outputs.head-sha }}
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
