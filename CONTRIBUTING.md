# Contributing to the Kubeflow Testing

This guide explains how to contribute to the Kubeflow testing infrastructure.

Before reading this guide, please check [the official Kubeflow contributing guidelines](https://www.kubeflow.org/docs/about/contributing/)

## Pull request admission

Pull requests from contributors outside the Kubeflow GitHub organization must close an issue in
this repository that a maintainer has labeled `ready-for-pr`. Otherwise a bot comments on the pull
request and closes it.

1. Open an issue (or find an existing one) that describes the change and discuss it with the
   maintainers.
2. A maintainer comments `/ready` on its own line in the issue, which adds the `ready-for-pr` label.
3. Add `Fixes #<issue-number>` on its own line in your pull request description.

If your pull request was closed before the issue was labeled, update the description and reopen
the pull request; the check runs again on reopen. Members of the Kubeflow GitHub organization are
not gated.
