# CI Passed Publisher

A reusable GitHub Actions workflow that aggregates CI check statuses and publishes a single `ci-passed` status check for Prow Tide integration.

## Purpose

GitHub Actions workflows execute independently without a built-in mechanism to create a unified status check. This workflow addresses that limitation by:

1. Reading a CI workflow inventory that defines required workflows for a repository
2. Querying the GitHub API to retrieve the execution status of each required workflow
3. Publishing an aggregated `ci-passed` status check that reflects the collective state

This enables Prow Tide to auto-merge pull requests when all required continuous integration checks pass.

## Usage

### Basic Configuration

Reference this workflow from your repository's workflow directory:

```yaml
name: CI Passed Publisher

on:
  pull_request:
    types: [opened, synchronize, reopened, ready_for_review]
  workflow_dispatch:

jobs:
  ci-passed:
    name: Publish CI Passed Status
    if: github.event.pull_request.draft == false
    uses: kubeflow/testing/.github/workflows/ci-passed-publisher.yml@master
    secrets: inherit
```

### Advanced Configuration

For repositories with custom inventory locations or non-standard base branches:

```yaml
jobs:
  ci-passed:
    uses: kubeflow/testing/.github/workflows/ci-passed-publisher.yml@master
    with:
      inventory_path: '.github/ci-workflows.json'
      base_branch: 'main'
      eligible_authors: 'dependabot[bot],renovate[bot]'
    secrets: inherit
```

## Workflow Inputs

| Parameter | Description | Required | Default |
|-----------|-------------|----------|---------|
| `inventory_path` | Path to CI workflow inventory JSON within the calling repository | No | `.github/resources/ci-workflow-inventory.json` |
| `base_branch` | Base branch name used for pull request comparisons | No | `master` |
| `eligible_authors` | Comma-separated list of authors eligible for status publishing | No | `dependabot[bot]` |

## CI Workflow Inventory

The inventory defines which continuous integration workflows are required to pass before the aggregated status check succeeds. The workflow supports two modes:

1. Automatic generation when no inventory file exists
2. Pre-generated inventory committed to the repository

### Manual Inventory Generation

```bash
python scripts/ci-passed/generate_ci_workflow_inventory.py \
  --repo-path /path/to/your/repo \
  --workflows-dir .github/workflows \
  --output .github/resources/ci-workflow-inventory.json
```

### Inventory Format

```json
{
  "version": 1,
  "workflows": [
    {
      "path": ".github/workflows/test-go.yaml",
      "name": "Test Go",
      "header_sha256": "abc123...",
      "pull_request": {
        "branches": ["master", "release-*"],
        "paths": ["**.go", "go.mod", "go.sum"]
      }
    }
  ]
}
```

## Workflow Execution

The workflow executes the following steps for each pull request:

1. **Eligibility Verification:** Validates that the pull request originates from an allowed author or has the required approval label
2. **Workflow Discovery:** Parses the inventory to determine which CI workflows apply to the modified files
3. **Status Aggregation:** Queries the GitHub API to retrieve the execution status of applicable workflows
4. **Status Publication:** Creates or updates a `ci-passed` check with one of three states:
   - **Success:** All required workflows completed successfully
   - **Failure:** One or more required workflows failed or did not execute
   - **Pending:** Required workflows are still executing

## Prow Tide Integration

Configure Prow Tide to require the `ci-passed` status check before merging. Update the Tide configuration in the `GoogleCloudPlatform/oss-test-infra` repository:

```yaml
tide:
  queries:
  - repos:
    - kubeflow/trainer
    author: dependabot[bot]
    labels:
    - lgtm
    - approved
    missingLabels:
    - do-not-merge/hold
    contexts:
    - ci-passed
  
  trusted_apps:
  - dependabot
```

## Implementation Notes

This workflow is derived from the Kubeflow Pipelines implementation ([commit 610a06339](https://github.com/kubeflow/pipelines/commit/610a06339)) with the following modifications:

- Removed project-specific logic for stale heads, base retargets, and release branch handling
- Implemented reusability through the `workflow_call` trigger mechanism
- Added automatic inventory generation as a fallback
- Made eligibility rules configurable through workflow inputs

## References

- Original issue: [kubeflow/trainer#4347](https://github.com/kubeflow/trainer/issues/4347)
- Upstream implementation: [kubeflow/pipelines](https://github.com/kubeflow/pipelines)

## License

Licensed under the Apache License, Version 2.0. See [LICENSE](../../LICENSE) for details.
