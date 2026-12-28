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
