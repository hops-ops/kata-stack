#!/usr/bin/env bash
# Ensure the existing test-account user hops-janitor can assume the production
# hops-bot-readonly role. put-user-policy is idempotent: it creates the inline
# policy when missing and replaces it with the same document otherwise.
# This script never deletes the user or the policy.
set -euo pipefail

USER_NAME="${HOPS_JANITOR_USER:-hops-janitor}"
POLICY_NAME="${HOPS_JANITOR_POLICY:-hops-bot-readonly-assume}"
ROLE_ARN="arn:aws:iam::855126226571:role/hops-bot-readonly"

if ! aws iam get-user --user-name "${USER_NAME}" >/dev/null; then
  echo "IAM user ${USER_NAME} was not found in the test account" >&2
  exit 1
fi

POLICY_DOC="$(cat <<EOF
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "AssumeHopsBotReadonly",
      "Effect": "Allow",
      "Action": "sts:AssumeRole",
      "Resource": "${ROLE_ARN}"
    }
  ]
}
EOF
)"

aws iam put-user-policy \
  --user-name "${USER_NAME}" \
  --policy-name "${POLICY_NAME}" \
  --policy-document "${POLICY_DOC}"

aws iam get-user-policy \
  --user-name "${USER_NAME}" \
  --policy-name "${POLICY_NAME}" >/dev/null

echo "Ensured inline policy ${POLICY_NAME} on ${USER_NAME} for ${ROLE_ARN}"
