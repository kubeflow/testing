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

from __future__ import annotations

import json
import os
import subprocess
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import kubeflow_membership as membership

ACL = """
orgs:
    kubeflow:
        admins:
        - OrgAdmin
        billing_email: admin@example.com
        members:
        - JerT33
        - AnotherMember # inline comment
        teams:
            team-a:
                members:
                - TeamOnlyUser
    another-org:
        admins:
        - OtherOrgAdmin
        members:
        - OtherOrgMember
"""

OWNERS_DOC = """
approvers:
  - OrgAdmin
reviewers:
  - JerT33
"""


class KubeflowMembershipTest(unittest.TestCase):
    def test_lookup_uses_authoritative_admins_and_members_case_insensitively(
        self,
    ):
        cases = {
            'OrgAdmin': True,
            'orgadmin': True,
            'JerT33': True,
            'jErT33': True,
            'AnotherMember': True,
            'JerT3': False,
            'external': False,
            'TeamOnlyUser': False,
            'OtherOrgAdmin': False,
            'OtherOrgMember': False,
        }
        for username, expected in cases.items():
            with (
                self.subTest(username=username),
                mock.patch.object(membership.subprocess, 'run') as request,
            ):
                request.return_value.stdout = ACL
                self.assertEqual(
                    membership.is_kubeflow_member(username), expected
                )
                request.assert_called_once_with(
                    [
                        'gh',
                        'api',
                        'repos/kubeflow/internal-acls/contents/github-orgs/kubeflow/org.yaml?ref=master',
                        '--header',
                        'Accept: application/vnd.github.raw+json',
                    ],
                    check=True,
                    capture_output=True,
                    text=True,
                    timeout=30,
                )

    def test_lookup_accepts_equivalent_yaml_representations(self):
        documents = [
            ACL.split('        teams:', 1)[0],
            """orgs:
  kubeflow:
    teams: {}
    members:
      - "JerT33" # quoted username
      - 'AnotherMember'
    admins: [OrgAdmin]
""",
            'orgs: {kubeflow: {admins: [OrgAdmin], members: [JerT33]}}',
        ]
        for document in documents:
            with (
                self.subTest(document=document),
                mock.patch.object(membership.subprocess, 'run') as request,
            ):
                request.return_value.stdout = document
                self.assertTrue(membership.is_kubeflow_member('jert33'))
                self.assertTrue(membership.is_kubeflow_member('orgadmin'))
                self.assertFalse(membership.is_kubeflow_member('external'))

    def test_lookup_rejects_invalid_yaml_or_membership_schema(self):
        invalid_documents = [
            '',
            'not YAML',
            'orgs: [',
            'orgs: []',
            'orgs: {kubeflow: null}',
            'orgs: {kubeflow: {admins: [], members: []}}',
            '!!python/object/apply:os.system ["echo unsafe"]',
            ACL.replace('orgs:', 'something-else:', 1),
            ACL.replace('    kubeflow:', '    wrong-org:'),
            ACL.replace('        members:\n', '', 1),
            ACL.replace(
                '        admins:\n        - OrgAdmin', '        admins: null'
            ),
            ACL.replace(
                '        admins:\n        - OrgAdmin',
                '        admins: OrgAdmin',
            ),
            ACL.replace('        - JerT33', '        - [JerT33]'),
            ACL.replace('        - JerT33', '        - {name: JerT33}'),
            ACL.replace('        - JerT33', '        - 123'),
            ACL.replace('        - JerT33', '        - true'),
            ACL.replace('        - JerT33', '        - "invalid user"'),
        ]
        for document in invalid_documents:
            with (
                self.subTest(document=document),
                mock.patch.object(membership.subprocess, 'run') as request,
            ):
                request.return_value.stdout = document
                with self.assertRaises(RuntimeError):
                    membership.is_kubeflow_member('JerT33')

    def test_duplicate_mapping_keys_fail_without_membership_output(self):
        documents = [
            'orgs:\n  kubeflow:\n    admins: [OrgAdmin]\n    admins: [RevokedUser]\n    members: [JerT33]\n',
            'orgs:\n  kubeflow:\n    admins: [OrgAdmin]\n    members: [JerT33]\n    members: [RevokedUser]\n',
            'orgs:\n  kubeflow:\n    admins: [OrgAdmin]\n    members: [RevokedUser]\n    members: [JerT33]\n',
            'orgs:\n  kubeflow:\n    admins: [OrgAdmin]\n    members: [JerT33]\n    "members": [JerT33]\n',
            'orgs:\n  kubeflow: {admins: [OrgAdmin], members: [JerT33]}\n  kubeflow: {admins: [OrgAdmin], members: [RevokedUser]}\n',
            'orgs: {kubeflow: {admins: [OrgAdmin], members: [JerT33]}}\norgs: {kubeflow: {admins: [OrgAdmin], members: [RevokedUser]}}\n',
            'orgs:\n  kubeflow:\n    <<: {admins: [OrgAdmin], members: [RevokedUser]}\n    members: [JerT33]\n',
        ]
        for document in documents:
            with (
                self.subTest(document=document),
                tempfile.TemporaryDirectory() as directory,
            ):
                output = Path(directory) / 'output'
                with (
                    mock.patch.dict(
                        os.environ,
                        {
                            'PR_AUTHOR': 'RevokedUser',
                            'GITHUB_OUTPUT': str(output),
                        },
                    ),
                    mock.patch.object(membership.subprocess, 'run') as request,
                ):
                    request.return_value.stdout = document
                    with self.assertRaisesRegex(
                        RuntimeError, 'Invalid Kubeflow ACL'
                    ):
                        membership.main()
                self.assertFalse(output.exists())

    def test_cli_ignores_author_association(self):
        cases = [
            ('JerT33', 'CONTRIBUTOR', True),
            ('jert33', 'NONE', True),
            ('external', 'MEMBER', False),
            ('external', 'OWNER', False),
            ('external', 'COLLABORATOR', False),
        ]
        for author, association, expected in cases:
            with (
                self.subTest(author=author, association=association),
                tempfile.TemporaryDirectory() as directory,
            ):
                output = Path(directory) / 'output'
                with (
                    mock.patch.dict(
                        os.environ,
                        {
                            'PR_AUTHOR': author,
                            'AUTHOR_ASSOCIATION': association,
                            'GITHUB_OUTPUT': str(output),
                        },
                    ),
                    mock.patch.object(membership.subprocess, 'run') as request,
                    mock.patch('builtins.print'),
                ):
                    request.return_value.stdout = ACL
                    self.assertEqual(membership.main(), 0)
                self.assertEqual(
                    output.read_text(), f'is_member={str(expected).lower()}\n'
                )

    def test_cli_emits_no_membership_result_on_lookup_failure(self):
        failures = [
            subprocess.CalledProcessError(1, ['gh'], stderr='HTTP 403'),
            subprocess.CalledProcessError(1, ['gh'], stderr='HTTP 404'),
            subprocess.TimeoutExpired(['gh'], 30),
            FileNotFoundError('gh'),
            None,  # Empty successful response is not evidence of non-membership.
        ]
        for error in failures:
            with (
                self.subTest(error=error),
                tempfile.TemporaryDirectory() as directory,
            ):
                output = Path(directory) / 'output'
                with (
                    mock.patch.dict(
                        os.environ,
                        {
                            'PR_AUTHOR': 'JerT33',
                            'GITHUB_OUTPUT': str(output),
                        },
                    ),
                    mock.patch.object(
                        membership.subprocess, 'run', side_effect=error
                    ) as request,
                ):
                    request.return_value.stdout = ''
                    with self.assertRaises(RuntimeError):
                        membership.main()
                self.assertFalse(output.exists())

    def test_invalid_username_is_not_treated_as_external(self):
        for username in ('', 'invalid user', '$(echo injected)'):
            with self.subTest(username=username):
                with self.assertRaises(ValueError):
                    membership.is_kubeflow_member(username)

    def test_parse_owners(self):
        owners = membership.parse_owners(OWNERS_DOC)
        self.assertEqual(owners, {'orgadmin', 'jert33'})

    def test_parse_owners_rejects_invalid_yaml_or_format(self):
        invalid_docs = [
            '',
            'not yaml',
            'approvers: "not a list"',
            'approvers: [123]',
            'approvers: ["invalid user!"]',
            'reviewers: [true]',
            'other_key: [validuser]',
            'approvers:\n  - user1\n  - user2\napprovers:\n  - user3\n',
        ]
        for doc in invalid_docs:
            with self.subTest(doc=doc):
                with self.assertRaises(RuntimeError):
                    membership.parse_owners(doc)

    def test_fetch_repo_owners_uses_default_branch_api(self):
        # A workspace OWNERS file is untrusted input and must never be checked.
        with (
            mock.patch.object(
                membership.os.path,
                'isfile',
                side_effect=AssertionError('must not inspect workspace files'),
            ),
            mock.patch.object(membership.subprocess, 'run') as request,
        ):
            request.return_value.stdout = OWNERS_DOC
            owners = membership.fetch_repo_owners('kubeflow/testing', 'main')
            self.assertEqual(owners, {'orgadmin', 'jert33'})
            request.assert_called_once_with(
                [
                    'gh',
                    'api',
                    '--method',
                    'GET',
                    'repos/kubeflow/testing/contents/OWNERS',
                    '--raw-field',
                    'ref=main',
                    '--header',
                    'Accept: application/vnd.github.raw+json',
                ],
                check=True,
                capture_output=True,
                text=True,
                timeout=30,
            )

    def test_fetch_repo_owners_requires_default_branch(self):
        with mock.patch.object(membership.subprocess, 'run') as request:
            with self.assertRaisesRegex(ValueError, 'default branch'):
                membership.fetch_repo_owners('kubeflow/testing', '')
            request.assert_not_called()

    def test_find_reopened_by_owner(self):
        owners = {'orgadmin', 'jert33'}
        cases = [
            (
                'auto-closed and reopened by approver',
                [
                    {'event': 'labeled', 'actor': {'login': 'prow[bot]'}},
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'OrgAdmin'}},
                ],
                'OrgAdmin',
            ),
            (
                'auto-closed and reopened by reviewer',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'jert33'}},
                ],
                'jert33',
            ),
            (
                'auto-closed and reopened by non-owner member',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'AnotherMember'}},
                ],
                None,
            ),
            (
                'auto-closed and reopened by external author',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'external'}},
                ],
                None,
            ),
            (
                'never closed or reopened',
                [
                    {'event': 'labeled', 'actor': {'login': 'prow[bot]'}},
                    {'event': 'review_requested', 'actor': {'login': 'prow[bot]'}},
                ],
                None,
            ),
            (
                'reopened by owner then subsequently closed',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'OrgAdmin'}},
                    {'event': 'closed', 'actor': {'login': 'OtherAdmin'}},
                ],
                None,
            ),
            (
                'multiple reopen cycles with owner last',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'external'}},
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'JerT33'}},
                ],
                'JerT33',
            ),
            (
                'multiple reopen cycles with external last',
                [
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'JerT33'}},
                    {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
                    {'event': 'reopened', 'actor': {'login': 'external'}},
                ],
                None,
            ),
        ]
        for name, events, expected in cases:
            with self.subTest(name=name):
                self.assertEqual(
                    membership.find_reopened_by_owner(events, owners),
                    expected,
                )

    def test_check_reopened_by_owner_sender_shortcut(self):
        owners = {'orgadmin', 'jert33'}
        with mock.patch.object(membership.subprocess, 'run') as request:
            result = membership.check_reopened_by_owner(
                'kubeflow/testing',
                123,
                owners,
                action='reopened',
                sender='OrgAdmin',
            )
            self.assertEqual(result, 'OrgAdmin')
            request.assert_not_called()

    def test_check_reopened_by_owner_reraises_on_api_error(self):
        owners = {'orgadmin', 'jert33'}
        failures = [
            subprocess.CalledProcessError(1, ['gh'], stderr='HTTP 500'),
            subprocess.TimeoutExpired(['gh'], 30),
            OSError('Network unreachable'),
            mock.Mock(stdout='not valid json'),
            mock.Mock(stdout='{"not": "a list"}'),
        ]
        for failure in failures:
            with (
                self.subTest(failure=failure),
                mock.patch.object(membership.subprocess, 'run') as request,
            ):
                if isinstance(failure, Exception):
                    request.side_effect = failure
                else:
                    request.return_value = failure
                with self.assertRaises(RuntimeError):
                    membership.check_reopened_by_owner(
                        'kubeflow/testing',
                        123,
                        owners,
                        action='synchronize',
                        sender='external',
                    )

    def test_cli_outputs_reopened_by_owner_for_external_author(self):
        events = json.dumps([
            {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
            {'event': 'reopened', 'actor': {'login': 'OrgAdmin'}},
        ])
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with (
                mock.patch.dict(
                    os.environ,
                    {
                        'PR_AUTHOR': 'external',
                        'GH_REPO': 'kubeflow/testing',
                        'PR_NUMBER': '1099',
                        'DEFAULT_BRANCH': 'main',
                        'GITHUB_OUTPUT': str(output),
                    },
                ),
                mock.patch.object(membership.subprocess, 'run') as request,
                mock.patch('builtins.print'),
            ):
                request.side_effect = [
                    mock.Mock(stdout=ACL),
                    mock.Mock(stdout=OWNERS_DOC),
                    mock.Mock(stdout=events),
                ]
                self.assertEqual(membership.main(), 0)
            self.assertEqual(
                output.read_text(),
                'is_member=false\nreopened_by_owner=OrgAdmin\n',
            )

    def test_cli_ignores_reopen_by_org_member_not_in_owners(self):
        # AnotherMember is in ACL, but NOT in OWNERS_DOC
        events = json.dumps([
            {'event': 'closed', 'actor': {'login': 'github-actions[bot]'}},
            {'event': 'reopened', 'actor': {'login': 'AnotherMember'}},
        ])
        with tempfile.TemporaryDirectory() as directory:
            output = Path(directory) / 'output'
            with (
                mock.patch.dict(
                    os.environ,
                    {
                        'PR_AUTHOR': 'external',
                        'GH_REPO': 'kubeflow/testing',
                        'PR_NUMBER': '1099',
                        'DEFAULT_BRANCH': 'main',
                        'GITHUB_OUTPUT': str(output),
                    },
                ),
                mock.patch.object(membership.subprocess, 'run') as request,
                mock.patch('builtins.print'),
            ):
                request.side_effect = [
                    mock.Mock(stdout=ACL),
                    mock.Mock(stdout=OWNERS_DOC),
                    mock.Mock(stdout=events),
                ]
                self.assertEqual(membership.main(), 0)
            self.assertEqual(
                output.read_text(),
                'is_member=false\n',
            )


if __name__ == '__main__':
    unittest.main()
