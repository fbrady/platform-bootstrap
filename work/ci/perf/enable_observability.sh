#!/usr/bin/env bash
set -euo pipefail

# Enable App Runner Observability (X-Ray) for all services matching -next,
# excluding names that match EXCLUDE_PATTERN. Also ensure the instance role
# has AWSXRayDaemonWriteAccess.

: "${AWS_REGION:=${AWS_DEFAULT_REGION:-eu-west-1}}"
: "${SERVICE_SUFFIX:=-next}"
: "${EXCLUDE_PATTERN:=business}"
: "${OBS_NAME:=lt-next-obs-1}"

echo "Region: $AWS_REGION"
echo "Suffix: *${SERVICE_SUFFIX}"; echo "Exclude: ${EXCLUDE_PATTERN}"

# Create or get ObservabilityConfiguration ARN
obs_arn=$(aws apprunner list-observability-configurations --region "$AWS_REGION" --output json \
  | jq -r --arg n "$OBS_NAME" '.ObservabilityConfigurationSummaryList[]? | select(.ObservabilityConfigurationName==$n) | .ObservabilityConfigurationArn' | head -n1)
if [[ -z "$obs_arn" || "$obs_arn" == null ]]; then
  echo "Creating ObservabilityConfiguration: $OBS_NAME"
  obs_arn=$(aws apprunner create-observability-configuration --region "$AWS_REGION" \
    --observability-configuration-name "$OBS_NAME" \
    --trace-configuration Vendor=AWSXRAY --output json \
    | jq -r '.ObservabilityConfiguration.ObservabilityConfigurationArn')
else
  echo "Using ObservabilityConfiguration: $obs_arn"
fi

# Enumerate services
list_json=$(aws apprunner list-services --region "$AWS_REGION" --output json)
mapfile -t arns < <(jq -r --arg suf "$SERVICE_SUFFIX$" --arg ex "$EXCLUDE_PATTERN" '.ServiceSummaryList[] | select(.ServiceName | test($suf)) | select(.ServiceName | test($ex) | not) | .ServiceArn' <<<"$list_json")

need_wait=()
for svc in "${arns[@]}"; do
  desc=$(aws apprunner describe-service --region "$AWS_REGION" --service-arn "$svc" --output json)
  name=$(jq -r .Service.ServiceName <<<"$desc")
  url=$(jq -r .Service.ServiceUrl <<<"$desc")
  inst_role=$(jq -r .Service.InstanceConfiguration.InstanceRoleArn <<<"$desc")
  echo "Service: $name ($url)"; echo "  InstanceRole: $inst_role"

  # Attach X-Ray policy to instance role if missing
  if [[ -n "$inst_role" && "$inst_role" != null ]]; then
    role_name=$(awk -F'/' '{print $NF}' <<<"$inst_role")
    attached=$(aws iam list-attached-role-policies --role-name "$role_name" --output json \
      | jq -r '.AttachedPolicies[]?.PolicyArn' | grep -c 'AWSXRayDaemonWriteAccess' || true)
    if [[ "$attached" -eq 0 ]]; then
      echo "  Attaching AWSXRayDaemonWriteAccess to $role_name"
      aws iam attach-role-policy --role-name "$role_name" --policy-arn arn:aws:iam::aws:policy/AWSXRayDaemonWriteAccess >/dev/null || true
    else
      echo "  X-Ray policy already attached"
    fi
  else
    echo "  No instance role configured; skipping IAM attach"
  fi

  # Update service with observability config
  echo "  Enabling ObservabilityConfiguration"
  aws apprunner update-service --region "$AWS_REGION" --service-arn "$svc" \
    --observability-configuration ObservabilityEnabled=true,ObservabilityConfigurationArn="$obs_arn" >/dev/null
  need_wait+=("$svc")
done

# Wait for all updates to complete
if ((${#need_wait[@]} > 0)); then
  echo "Waiting for services to be RUNNING after update..."
  while true; do
    all_up=1
    for svc in "${need_wait[@]}"; do
      st=$(aws apprunner describe-service --region "$AWS_REGION" --service-arn "$svc" --query 'Service.Status' --output text || echo "UNKNOWN")
      nm=$(aws apprunner describe-service --region "$AWS_REGION" --service-arn "$svc" --query 'Service.ServiceName' --output text || echo "?")
      echo "  $nm: $st"
      [[ "$st" == RUNNING ]] || all_up=0
    done
    [[ "$all_up" == 1 ]] && break
    sleep 10
  done
fi

echo "Observability enabled for ${#arns[@]} services."

