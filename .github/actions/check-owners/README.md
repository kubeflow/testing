# Check OWNERS approvers

Check each file's active, top-level approvers against one team in the
[public Kubeflow ACL](https://github.com/kubeflow/internal-acls/blob/master/github-orgs/kubeflow/org.yaml).
Invoke the action separately for each team. It respects inline
`# noqa(kubeflow-hub-team)` exclusions for the named team, compares names
case-insensitively and counts each missing username once per file. Missing
or empty approver lists are allowed. Reviewers and emeritus approvers are ignored.

## Consumer workflow

Replace both placeholders with reviewed full commit SHAs. Check out the
consumer repository at the workspace root first. The action uses its own
pinned validator and requires no PAT, organization API token or write access.

```yaml
name: Check approvers
on: pull_request
permissions:
  contents: read
jobs:
  check:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@<full-checkout-commit-sha>
        with:
          persist-credentials: false
      - uses: kubeflow/testing/.github/actions/check-owners@<full-commit-sha>
        id: owners
        with:
          owners-file: |
            OWNERS
            components/example/OWNERS
          team: kubeflow-hub-team
```

Both inputs are required. Supply one repository-relative path per line in
`owners-file`. Blank lines and duplicate resolved paths are skipped. Paths
must stay inside the consumer workspace. Set `team` to the exact ACL team name.

## Results

A mismatch emits a warning for each affected file and succeeds. Invalid inputs,
ACL failures, setup errors and unexpected validator failures fail the step.

| Output | Meaning |
| --- | --- |
| `result` | `pass`, `mismatch`, `invalid` or `blocked` |
| `files-checked` | Number of file results, including invalid and blocked files |
| `files-with-mismatches` | Number of files with missing memberships |
| `missing-count` | Total missing memberships across files |
| `missing-approvers` | Single-line JSON, e.g. `[{"file":"OWNERS","approvers":["Guest"]}]`, or `[]` |
| `validator-exit-code` | Original code before advisory handling (0 pass, 1 mismatch, 2 invalid, 3 blocked) |

Setup failures have no validator outputs. Unexpected exits and incomplete or
contradictory reports produce a hard failure with `result=invalid` and the
observed code. Report counts and their totals use canonical decimal integers
from 0 through 9223372036854775807 (the signed 64-bit maximum).
Treat paths and outputs as untrusted data. Pass them through environment
variables when using them in later shell steps.

## Runner and local tests

Use Linux x86_64 or aarch64 with Bash 4.4+, curl, GNU-compatible coreutils
(`realpath`, `stat`, `date`, `mktemp`, `chmod`, `sha256sum`, `uname`, `cat`,
`rm`, `sleep`) and an executable runner temporary directory. Allow HTTPS
to GitHub's release assets and raw content host. Each run downloads
[Mike Farah yq v4.55.1](https://github.com/mikefarah/yq/releases/tag/v4.55.1),
checks its architecture-specific SHA-256 before execution and verifies its
exact version. The binary, captured diagnostics and structured report stay
in a private temporary directory and are removed on exit. No jq is required.

From the Testing checkout root, with a verified native `.tools/yq` v4.55.1,
run the same offline suites as the integration workflow.

```bash
PATH="$PWD/.tools:$PATH" hack/check-owners/check-owners_test.sh
hack/check-owners/report_test.sh
.github/actions/check-owners/action_test.sh
```

## SDK and Hub migration

The external reference becomes usable after a reviewed Testing commit
containing both the action and validator is published. Replace
`<full-testing-commit-sha>` with that commit's full SHA before applying
either proposal. The local integration workflow exercises the checkout
directly and does not require a published version.

In SDK's `.github/workflows/check-owners.yaml`, keep the existing comparison
with `kubeflow/model-registry` in its own step. Use the following step for
team membership after checkout.

```yaml
- uses: kubeflow/testing/.github/actions/check-owners@<full-testing-commit-sha>
  with:
    owners-file: kubeflow/hub/OWNERS
    team: kubeflow-hub-team
```

In Hub's `.github/workflows/check-owners.yml`, check the root file directly.
Leave the team-specific inline exclusions in that file.

```yaml
- uses: kubeflow/testing/.github/actions/check-owners@<full-testing-commit-sha>
  with:
    owners-file: OWNERS
    team: kubeflow-hub-team
```

Keep the existing pull request path filters and manual triggers. Use
`contents: read` and disable checkout credential persistence as above.
Let the action handle advisory mismatches so configuration and ACL errors
still fail the job.
