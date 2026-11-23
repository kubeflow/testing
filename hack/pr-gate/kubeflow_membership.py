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

"""Look up Kubeflow GitHub org membership and repository OWNERS permissions."""

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from typing import Any

import yaml

ACL_PATH = 'repos/kubeflow/internal-acls/contents/github-orgs/kubeflow/org.yaml?ref=master'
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


def _parse_members(yaml_text: str) -> set[str]:
    try:
        org = yaml.load(yaml_text, Loader=_UniqueKeySafeLoader)['orgs'][
            'kubeflow'
        ]
        groups = [org['admins'], org['members']]
    except (yaml.YAMLError, KeyError, TypeError) as error:
        raise RuntimeError(
            'Invalid Kubeflow ACL membership data. Verify org.yaml contains Kubeflow admins and members before retrying.'
        ) from error

    if any(not isinstance(group, list) for group in groups) or any(
        not isinstance(login, str) or not re.fullmatch(LOGIN_PATTERN, login)
        for group in groups
        for login in group
    ):
        raise RuntimeError(
            'Invalid Kubeflow ACL member lists. Expected lists of GitHub usernames; verify org.yaml before retrying.'
        )
    members = {login.lower() for group in groups for login in group}
    if not members:
        raise RuntimeError(
            'Empty Kubeflow ACL membership data. Verify org.yaml before retrying.'
        )
    return members


def parse_owners(yaml_text: str) -> set[str]:
    """Parse approvers and reviewers from an OWNERS file."""
    try:
        data = yaml.load(yaml_text, Loader=_UniqueKeySafeLoader)
    except (yaml.YAMLError, KeyError, TypeError) as error:
        raise RuntimeError(
            'Invalid OWNERS data. Verify the OWNERS file contains valid YAML before retrying.'
        ) from error

    if not isinstance(data, dict):
        raise RuntimeError('Invalid OWNERS format: expected mapping.')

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
                f'Invalid {key} list in OWNERS file. Expected list of GitHub usernames.'
            )
        for login in group:
            owners.add(login.lower())

    if not owners:
        raise RuntimeError(
            'Empty or invalid OWNERS file. Verify approvers or reviewers are specified.'
        )
    return owners


def fetch_kubeflow_members() -> set[str]:
    """Fetch and parse member logins from kubeflow/internal-acls org.yaml."""
    try:
        result = subprocess.run(
            [
                'gh',
                'api',
                ACL_PATH,
                '--header',
                'Accept: application/vnd.github.raw+json',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(
            'Could not fetch Kubeflow internal-acls membership. Check GitHub access and rerun the workflow.'
        ) from error
    return _parse_members(result.stdout)


def fetch_repo_owners(repo: str, owners_path: str = '') -> set[str]:
    """Fetch and parse member logins from repository OWNERS file."""
    candidate_paths = [owners_path] if owners_path else ['OWNERS']
    for path in candidate_paths:
        if path and os.path.isfile(path):
            try:
                with open(path, 'r', encoding='utf-8') as f:
                    return parse_owners(f.read())
            except OSError as error:
                raise RuntimeError(
                    f'Could not read local OWNERS file at {path}.'
                ) from error

    try:
        result = subprocess.run(
            [
                'gh',
                'api',
                f'repos/{repo}/contents/OWNERS',
                '--header',
                'Accept: application/vnd.github.raw+json',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise RuntimeError(
            f'Could not fetch OWNERS file for {repo}. Check repository access and rerun the workflow.'
        ) from error
    return parse_owners(result.stdout)


def is_kubeflow_member(
    username: str, members: set[str] | None = None
) -> bool:
    """Check the authoritative ACL, raising on lookup errors.

    Requires gh authenticated through GH_TOKEN or GITHUB_TOKEN.
    """
    if not re.fullmatch(LOGIN_PATTERN, username):
        raise ValueError(
            'Provide a valid GitHub username for membership lookup.'
        )
    if members is None:
        members = fetch_kubeflow_members()
    return username.lower() in members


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


find_reopened_by_maintainer = find_reopened_by_owner


def check_reopened_by_owner(
    repo: str,
    pr_number: int,
    owners: set[str],
    action: str = '',
    sender: str = '',
) -> str | None:
    """Check if the pull request was reopened by an owner."""
    if action == 'reopened' and sender and sender.lower() in owners:
        return sender

    try:
        result = subprocess.run(
            [
                'gh',
                'api',
                f'repos/{repo}/issues/{pr_number}/events',
                '--paginate',
            ],
            check=True,
            capture_output=True,
            text=True,
            timeout=30,
        )
        events = json.loads(result.stdout)
        if not isinstance(events, list):
            raise RuntimeError(
                f'Expected a list of events for PR #{pr_number} in {repo}.'
            )
        return find_reopened_by_owner(events, owners)
    except (OSError, subprocess.SubprocessError, json.JSONDecodeError) as error:
        raise RuntimeError(
            f'Could not fetch events for PR #{pr_number} in {repo}. '
            'Check GitHub access and rerun the workflow.'
        ) from error


check_reopened_by_maintainer = check_reopened_by_owner


def main() -> int:
    pr_author = os.environ['PR_AUTHOR']
    members = fetch_kubeflow_members()
    is_member = is_kubeflow_member(pr_author, members=members)

    reopened_by: str | None = None
    if not is_member:
        repo = os.environ.get('GH_REPO', '')
        pr_number_str = os.environ.get('PR_NUMBER', '')
        action = os.environ.get('PR_ACTION', '')
        sender = os.environ.get('PR_SENDER', '')
        owners_path = os.environ.get('OWNERS_PATH', '')
        if repo and pr_number_str:
            try:
                pr_number = int(pr_number_str)
            except ValueError as error:
                raise ValueError(
                    f'Invalid PR_NUMBER: {pr_number_str}'
                ) from error
            owners = fetch_repo_owners(repo, owners_path=owners_path)
            reopened_by = check_reopened_by_owner(
                repo, pr_number, owners, action=action, sender=sender
            )

    # Do not emit a negative result when fetching or parsing the ACL fails.
    with open(os.environ['GITHUB_OUTPUT'], 'a', encoding='utf-8') as output:
        output.write(f'is_member={str(is_member).lower()}\n')
        if reopened_by:
            output.write(f'reopened_by_maintainer={reopened_by}\n')
            output.write(f'reopened_by_owner={reopened_by}\n')
    print(f'Kubeflow internal-acls membership: {is_member}')
    if reopened_by:
        print(f'PR reopened by owner: {reopened_by}')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except Exception as error:
        print(f'Membership lookup failed: {error}', file=sys.stderr)
        raise SystemExit(1)
