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

### Create a Kind cluster

The `create-cluster` action provisions a Kind cluster for Kubernetes integration tests. It follows
the setup used by Kubeflow Pipelines CI: it frees runner disk space when needed, configures the
Docker Hub mirror, caches the Kind node image, retries image pulls and cluster creation, and removes
the kindnet CPU limit. It exports an absolute `KUBECONFIG` path for subsequent steps and also exposes
that path as an action output.

```yaml
jobs:
  e2e:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1

      - name: Create Kind cluster
        id: kind
        uses: kubeflow/testing/.github/actions/create-cluster@f6dc12513635cb4c24d56cb4c69bde7223381bcd # create-cluster action
        with:
          k8s_version: v1.36.4
          cluster_name: kubeflow

      - name: Inspect cluster
        run: kubectl get nodes
```

`cluster_name` and `kind_version` are optional. The Kubernetes version should match the version in
the selected Kind node image. The action is tested with Kubernetes v1.35.8, v1.36.4, and v1.37.0. GPU cluster
support is outside this action's current scope. Keep cluster creation separate from installing
Kubeflow subprojects or other test dependencies so callers can compose the setup they need.
The action accepts these optional inputs:

- `node_image`: defaults to `kindest/node:<k8s_version>`; pass an image digest when reproducibility is required.
- `cluster_name`: defaults to `kind`.
- `kind_version`: defaults to `v0.33.0`.
- `free_disk_space`: defaults to `true`; set to `false` to preserve runner images and disk state.
- `configure_docker_mirror`: defaults to `true`; set to `false` to skip Docker mirror setup.
- `config`: optional path to a Kind configuration file, including multi-node cluster configurations.

The action resolves a relative `KUBECONFIG` to an absolute path before cluster creation. If the caller provides a colon-separated `KUBECONFIG` list, the action uses an isolated file under `RUNNER_TEMP` so its output remains a single path.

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

## Contributing

We welcome contributions to enhance support for common Kubeflow infrastructure! Please see our
[CONTRIBUTING guide](CONTRIBUTING.md) for details.
