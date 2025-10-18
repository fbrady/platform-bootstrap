#!/usr/bin/env bash
set -euo pipefail

# Attach X-Ray and CloudWatch read permissions to a given IAM role.
# Usage: ROLE_NAME=<role> AWS_REGION=eu-west-1 ./ci/perf/attach_xray_read.sh

ROLE_NAME=${ROLE_NAME:-}
REGION=${AWS_REGION:-${AWS_DEFAULT_REGION:-eu-west-1}}
if [[ -z "$ROLE_NAME" ]]; then
  echo "ROLE_NAME is required" >&2
  exit 2
fi

POLICY_NAME=LT-XRay-Read
POLICY_DOC=$(cat <<'JSON'
{
  "Version": "2012-10-17",
  "Statement": [
    {
      "Sid": "XRayRead",
      "Effect": "Allow",
      "Action": [
        "xray:GetServiceGraph",
        "xray:GetTraceSummaries",
        "xray:BatchGetTraces"
      ],
      "Resource": "*"
    },
    {
      "Sid": "CWRead",
      "Effect": "Allow",
      "Action": [
        "cloudwatch:GetMetricData",
        "cloudwatch:ListMetrics"
      ],
      "Resource": "*"
    }
  ]
}
JSON
)

echo "Region: $REGION"
echo "Role: $ROLE_NAME"

# Create managed policy if missing
ARN=$(aws iam list-policies --scope Local --output json \
  | jq -r --arg n "$POLICY_NAME" '.Policies[]? | select(.PolicyName==$n) | .Arn' | head -n1)
if [[ -z "$ARN" || "$ARN" == null ]]; then
  echo "Creating managed policy $POLICY_NAME"
  ARN=$(aws iam create-policy --policy-name "$POLICY_NAME" --policy-document "$POLICY_DOC" --output json \
    | jq -r '.Policy.Arn')
else
  echo "Using existing policy $ARN"
fi

echo "Attaching policy to role $ROLE_NAME"
aws iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn "$ARN" >/dev/null
echo "Done."
