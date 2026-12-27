#!/usr/bin/env python3

# Copyright The Kubeflow Authors.
#
# Licensed under the Apache License, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# You may obtain a copy of the License at
#
#     http://www.apache.org/licenses/LICENSE-2.0
#
# Unless required by applicable law or agreed to in writing, software
# distributed under the License is distributed on an "AS IS" BASIS,
# WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
# See the License for the specific language governing permissions and
# limitations under the License.

"""Look up repository OWNERS permissions for the PR admission gate."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
import urllib.parse
from typing import Any

import yaml

LOGIN_PATTERN = r'[A-Za-z0-9][A-Za-z0-9-]{0,38}'


class _UniqueKeySafeLoader(yaml.SafeLoader):
    def construct_mapping(self, node, deep=False):
        mapping = super().construct_mapping(node, deep=deep)
        # SafeLoader flattens YAML merges before construction; reject overrides too.
        if len(mapping) != len(node.value):
            raise yaml.constructor.ConstructorError(
                None,
                None,
                'Duplicate YAML mapping keys are not allowed',
                node.start_mark,
            )
        return mapping


def parse_owners(yaml_text: str, path: str = 'OWNERS') -> set[str]:
    """Parse approvers and reviewers from an OWNERS file."""
    try:
        data = yaml.load(yaml_text, Loader=_UniqueKeySafeLoader)
    except (yaml.YAMLError, KeyError, TypeError) as error:
        raise RuntimeError(
            f'Invalid OWNERS data in {path}. Verify the file contains valid YAML before retrying.'
        ) from error

    if data is None:
        return set()
    if not isinstance(data, dict):
        raise RuntimeError(f'Invalid OWNERS format in {path}: expected mapping.')

    owners: set[str] = set()
    for key in ('approvers', 'reviewers'):
        group = data.get(key)
        if group is None:
            continue
        if not isinstance(group, list) or any(
            not isinstance(login, str) or not re.fullmatch(LOGIN_PATTERN, login)
            for login in group
        ):
            raise RuntimeError(
                f'Invalid {key} list in {path}. Expected list of GitHub usernames.'
            )
        for login in group:
            owners.add(login.lower())
    return owners


def _list_owners_blobs(repo: str, default_branch: str) -> list[tuple[str, str]]:
    """List (path, sha) for all regular OWNERS files on the default branch."""
    branch_ref = urllib.parse.quote(default_branch, safe='')
    try:
        result = subprocess.run(
            [
                'gh',
                'api',
                '--method',
                'GET',
                f'repos/{repo}/git/trees/{branch_ref}',
                '--raw-field',
                'recursive=1',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
        tree_data = json.loads(result.stdout)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        raise RuntimeError(
            f'Could not list OWNERS files for {repo} on {default_branch}. '
            'Check repository access and rerun the workflow.'
        ) from error

    if not isinstance(tree_data, dict) or not isinstance(
        tree_data.get('tree'), list
    ):
        raise RuntimeError(
            f'Unexpected git tree response for {repo} on {default_branch}.'
        )
    if tree_data.get('truncated'):
        raise RuntimeError(
            f'Git tree response for {repo} on {default_branch} was truncated; '
            'cannot reliably enumerate all OWNERS files.'
        )

    blobs: list[tuple[str, str]] = []
    for entry in tree_data['tree']:
        if (
            not isinstance(entry, dict)
            or entry.get('type') != 'blob'
            or entry.get('mode') == '120000'
        ):
            continue
        path = entry.get('path')
        if not isinstance(path, str) or not (
            path == 'OWNERS' or path.endswith('/OWNERS')
        ):
            continue
        sha = entry.get('sha')
        if not isinstance(sha, str) or not sha:
            raise RuntimeError(f'Missing blob SHA for {path} in {repo}.')
        blobs.append((path, sha))

    if not blobs:
        raise RuntimeError(
            f'No OWNERS files found for {repo} on {default_branch}.'
        )
    return blobs


def fetch_repo_owners(repo: str, default_branch: str) -> set[str]:
    """Fetch all OWNERS files (root and subdirectories) from the default branch."""
    if not default_branch:
        raise ValueError('A repository default branch is required to fetch OWNERS.')

    owners: set[str] = set()
    seen_shas: set[str] = set()
    for path, sha in _list_owners_blobs(repo, default_branch):
        if sha in seen_shas:
            continue
        seen_shas.add(sha)
        try:
            result = subprocess.run(
                [
                    'gh',
                    'api',
                    '--method',
                    'GET',
                    f'repos/{repo}/git/blobs/{sha}',
                    '--header',
                    'Accept: application/vnd.github.raw',
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )
        except (OSError, subprocess.SubprocessError) as error:
            raise RuntimeError(
                f'Could not fetch {path} for {repo}. Check repository access and rerun the workflow.'
            ) from error
        owners.update(parse_owners(result.stdout, path=path))

    if not owners:
        raise RuntimeError(
            f'Empty or invalid OWNERS files in {repo}. Verify approvers or reviewers are specified.'
        )
    return owners


def is_repo_owner(username: str, owners: set[str]) -> bool:
    """Check whether the GitHub username is listed in OWNERS."""
    if not re.fullmatch(LOGIN_PATTERN, username):
        raise ValueError(
            'Provide a valid GitHub username for OWNERS lookup.'
        )
    return username.lower() in owners


def find_reopened_by_owner(
    events: list[dict[str, Any]], owners: set[str]
) -> str | None:
    """Return the owner login who reopened the PR, if any."""
    last_reopen_actor: str | None = None
    was_closed = False
    for event in events:
        evt = event.get('event')
        if evt == 'closed':
            was_closed = True
            last_reopen_actor = None
        elif evt == 'reopened' and was_closed:
            actor = (event.get('actor') or {}).get('login')
            if actor:
                last_reopen_actor = actor

    if last_reopen_actor and last_reopen_actor.lower() in owners:
        return last_reopen_actor
    return None


def check_reopened_by_owner(
    repo: str,
    pr_number: int,
    owners: set[str],
) -> str | None:
    """Check if the pull request was reopened by an owner."""
    try:
        result = subprocess.run(
            [
                'gh',
                'api',
                f'repos/{repo}/issues/{pr_number}/events?per_page=100',
                '--paginate',
                '--slurp',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
        pages = json.loads(result.stdout)
        if not isinstance(pages, list) or not all(
            isinstance(page, list) for page in pages
        ):
            raise RuntimeError(
                f'Expected a list of events for PR #{pr_number} in {repo}.'
            )
        events = [event for page in pages for event in page]
        return find_reopened_by_owner(events, owners)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        raise RuntimeError(
            f'Could not fetch events for PR #{pr_number} in {repo}. '
            'Check GitHub access and rerun the workflow.'
        ) from error


def main() -> int:
    pr_author = os.environ['PR_AUTHOR']
    repo = os.environ['GH_REPO']
    default_branch = os.environ['DEFAULT_BRANCH']
    owners = fetch_repo_owners(repo, default_branch)
    is_owner = is_repo_owner(pr_author, owners)

    reopened_by: str | None = None
    if not is_owner:
        pr_number_str = os.environ.get('PR_NUMBER', '')
        if pr_number_str:
            try:
                pr_number = int(pr_number_str)
            except ValueError as error:
                raise ValueError(
                    f'Invalid PR_NUMBER: {pr_number_str}'
                ) from error
            reopened_by = check_reopened_by_owner(repo, pr_number, owners)

    # Do not emit a negative result when fetching or parsing OWNERS fails.
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        output.write(f'is_owner={str(is_owner).lower()}\n')
        if reopened_by:
            output.write(f'reopened_by_owner={reopened_by}\n')
    print(f'Repository OWNERS membership: {is_owner}')
    if reopened_by:
        print(f'PR reopened by owner: {reopened_by}')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f'OWNERS lookup failed: {error}', file=sys.stderr)
        raise SystemExit(1)
