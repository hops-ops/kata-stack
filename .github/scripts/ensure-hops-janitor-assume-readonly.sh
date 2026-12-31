#!/usr/bin/env bash
# Ensure the existing test-account user hops-janitor can assume the production
# hops-bot-readonly role. A customer-managed policy is used because IAM user
# inline policies are capped at 2048 bytes in aggregate.
# The script is idempotent: it creates or updates the managed policy when
# needed, attaches it if missing, and never deletes the user or the policy.
set -euo pipefail

USER_NAME="${HOPS_JANITOR_USER:-hops-janitor}"
POLICY_NAME="${HOPS_JANITOR_POLICY:-hops-bot-readonly-assume}"
ACCOUNT_ID="${AWS_ACCOUNT_ID:-034489662075}"
ROLE_ARN="arn:aws:iam::855126226571:role/hops-bot-readonly"
POLICY_ARN="arn:aws:iam::${ACCOUNT_ID}:policy/${POLICY_NAME}"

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

if aws iam get-policy --policy-arn "${POLICY_ARN}" >/dev/null 2>&1; then
  CURRENT_VERSION="$(aws iam get-policy --policy-arn "${POLICY_ARN}" --query 'Policy.DefaultVersionId' --output text)"
  CURRENT_DOC="$(aws iam get-policy-version --policy-arn "${POLICY_ARN}" --version-id "${CURRENT_VERSION}" --query 'PolicyVersion.Document' --output json)"
  if ! POLICY_DOC="${POLICY_DOC}" CURRENT_DOC="${CURRENT_DOC}" python3 - <<'PY'
import json, os, sys
desired = json.loads(os.environ["POLICY_DOC"])
current = json.loads(os.environ["CURRENT_DOC"])
sys.exit(0 if desired == current else 1)
PY
  then
    echo "Updating managed policy ${POLICY_ARN} to the desired AssumeRole document"
    aws iam create-policy-version \
      --policy-arn "${POLICY_ARN}" \
      --policy-document "${POLICY_DOC}" \
      --set-as-default >/dev/null
  else
    echo "Managed policy ${POLICY_ARN} already matches the desired document"
  fi
else
  echo "Creating managed policy ${POLICY_ARN}"
  aws iam create-policy \
    --policy-name "${POLICY_NAME}" \
    --policy-document "${POLICY_DOC}" \
    --description "Allow hops-janitor to assume production hops-bot-readonly" >/dev/null
fi

ATTACHED="$(aws iam list-attached-user-policies --user-name "${USER_NAME}" --query "AttachedPolicies[?PolicyArn=='${POLICY_ARN}'].PolicyArn" --output text)"
if [[ -z "${ATTACHED}" || "${ATTACHED}" == "None" ]]; then
  echo "Attaching ${POLICY_ARN} to ${USER_NAME}"
  aws iam attach-user-policy --user-name "${USER_NAME}" --policy-arn "${POLICY_ARN}"
else
  echo "Managed policy ${POLICY_ARN} is already attached to ${USER_NAME}"
fi

aws iam get-policy --policy-arn "${POLICY_ARN}" >/dev/null
echo "Ensured managed policy ${POLICY_NAME} on ${USER_NAME} for ${ROLE_ARN}"
