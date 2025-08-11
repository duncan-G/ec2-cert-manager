#!/usr/bin/env bash

set -euo pipefail

# Minimal setup for certificate infrastructure only:
# - Creates S3 bucket for certificate storage
# - Creates EBS volume for Let's Encrypt data (tagged, encrypted)

log()  { printf "[cert-setup] %s\n" "$*"; }
err()  { printf "[cert-setup][error] %s\n" "$*" >&2; exit 1; }
need() { command -v "$1" >/dev/null 2>&1 || err "Missing required binary: $1"; }

# Inputs (env or prompt): AWS_PROFILE, AWS_REGION, APP_NAME, BUCKET_SUFFIX(optional)

need aws
need jq

AWS_PROFILE=${AWS_PROFILE:-}
AWS_REGION=${AWS_REGION:-}
APP_NAME=${APP_NAME:-}
BUCKET_SUFFIX=${BUCKET_SUFFIX:-}

prompt() {
  local var=$1; local msg=$2; local def=${3-}
  if [[ -z ${!var-} ]]; then
    read -r -p "$msg${def:+ [$def]}: " input
    printf -v "$var" "%s" "${input:-$def}"
  fi
}

prompt AWS_PROFILE "Enter AWS profile"
prompt AWS_REGION  "Enter AWS region" "us-west-1"
prompt APP_NAME    "Enter application name (for resource naming)"

ACCOUNT_ID=$(aws sts get-caller-identity --profile "$AWS_PROFILE" --query Account --output text) || err "Unable to get AWS account id"

if [[ -z $BUCKET_SUFFIX ]]; then
  # Stable, simple suffix if not provided
  BUCKET_SUFFIX=$(printf "%s" "${ACCOUNT_ID}-${APP_NAME}" | md5sum | cut -c1-8)
fi

CERT_BUCKET="${APP_NAME}-certificate-store-${BUCKET_SUFFIX}"
EBS_NAME="${APP_NAME}-letsencrypt-persistent"

create_cert_bucket() {
  log "Ensuring certificate bucket exists: ${CERT_BUCKET}"
  if ! aws s3api head-bucket --bucket "$CERT_BUCKET" --profile "$AWS_PROFILE" 2>/dev/null; then
    aws s3api create-bucket \
      --bucket "$CERT_BUCKET" \
      --region "$AWS_REGION" \
      --create-bucket-configuration LocationConstraint="$AWS_REGION" \
      --profile "$AWS_PROFILE"
    log "Created bucket: $CERT_BUCKET"
  else
    log "Bucket already exists: $CERT_BUCKET"
  fi

  aws s3api put-bucket-versioning \
    --bucket "$CERT_BUCKET" \
    --versioning-configuration Status=Enabled \
    --profile "$AWS_PROFILE"

  # Apply conservative lifecycle for non-current versions and cleanup
  local lifecycle
  lifecycle='{"Rules":[{"ID":"ssl_certificate_cleanup","Status":"Enabled","Filter":{},"NoncurrentVersionExpiration":{"NoncurrentDays":30},"Expiration":{"Days":365}}]}'
  aws s3api put-bucket-lifecycle-configuration \
    --bucket "$CERT_BUCKET" \
    --lifecycle-configuration "$lifecycle" \
    --profile "$AWS_PROFILE"
}

create_ebs_volume() {
  log "Ensuring EBS volume exists (tag Name=${EBS_NAME})"

  # Lookup existing by Name tag
  existing_id=$(aws ec2 describe-volumes \
    --region "$AWS_REGION" \
    --profile "$AWS_PROFILE" \
    --filters "Name=tag:Name,Values=${EBS_NAME}" \
    --query 'Volumes[0].VolumeId' --output text 2>/dev/null || true)

  if [[ -n ${existing_id:-} && $existing_id != None ]]; then
    log "EBS already exists: $existing_id"
    CERTBOT_EBS_VOLUME_ID="$existing_id"
    return
  fi

  az=$(aws ec2 describe-availability-zones \
    --region "$AWS_REGION" --profile "$AWS_PROFILE" \
    --query 'AvailabilityZones[0].ZoneName' --output text)
  log "Using AZ: $az"

  vol_id=$(aws ec2 create-volume \
    --region "$AWS_REGION" --profile "$AWS_PROFILE" \
    --size 1 --volume-type gp3 --encrypted \
    --availability-zone "$az" \
    --tag-specifications "ResourceType=volume,Tags=[{Key=Name,Value=${EBS_NAME}},{Key=Purpose,Value=Let\'s Encrypt certificates},{Key=Environment,Value=production},{Key=ManagedBy,Value=manual}]" \
    --query 'VolumeId' --output text)

  aws ec2 wait volume-available --region "$AWS_REGION" --profile "$AWS_PROFILE" --volume-ids "$vol_id"
  log "Created EBS volume: $vol_id"
  CERTBOT_EBS_VOLUME_ID="$vol_id"
}

create_cert_bucket
create_ebs_volume

cat <<EOF

Done.

Values to use in your environment/secrets:
- CERTIFICATE_BUCKET: ${CERT_BUCKET}
- CERTBOT_EBS_VOLUME_ID: ${CERTBOT_EBS_VOLUME_ID}
- AWS_REGION: ${AWS_REGION}
- APP_NAME: ${APP_NAME}
- BUCKET_SUFFIX: ${BUCKET_SUFFIX}

Next steps:
- Attach the EBS volume to the public instance as /dev/sdf (Terraform attaches using var.certbot_ebs_volume_id).
- Ensure Terraform is provided TF_VAR_certbot_ebs_volume_id=${CERTBOT_EBS_VOLUME_ID}.
- Run certbot workflow or trigger renewal as needed.
EOF


