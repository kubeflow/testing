# CI Passed Publisher

A reusable GitHub Actions workflow that publishes a `ci-passed` status check for automated dependency PRs.

## Purpose

Enables auto-merge of Dependabot PRs when all CI checks pass, as part of [kubeflow/trainer#4347](https://github.com/kubeflow/trainer/issues/4347).

## Features

- Publishes `ci-passed` status as `success` only when:
  - At least one `pull_request` workflow run exists for the head commit
  - All workflow runs either passed or were skipped
- Limited to PRs authored by `dependabot[bot]`
- Uses GitHub CLI (`gh`) only - no custom scripts

## Usage

Add to your repository's workflow:

```yaml
name: CI Checks

on:
  pull_request:
    # your triggers

jobs:
  # your existing jobs
  
  ci-passed:
    needs: [test, lint, build]  # list your required jobs
    uses: kubeflow/testing/.github/workflows/ci-passed-publisher.yml@master
    secrets: inherit
```

## How It Works

1. Triggers on `pull_request_target` and `workflow_run` events
2. Checks if PR author is `dependabot[bot]`
3. Queries all `pull_request` workflow runs for the head commit
4. Publishes status:
   - `success`: All runs passed or skipped
   - `pending`: Runs still in progress
   - `failure`: One or more runs failed

## Permissions

- `actions: read` - to query workflow runs
- `pull-requests: read` - to check PR author
- `statuses: write` - to publish ci-passed status

## Implementation

Uses GitHub CLI (`gh`) for all API interactions. No external dependencies or custom scripts.
