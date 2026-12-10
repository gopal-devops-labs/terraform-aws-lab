#!/bin/bash
# Creates (setup) or deletes (cleanup) the S3 bucket that holds the Terraform state.
# Safe to run more than once: each step checks whether its resource exists.
#
# Usage: ./bootstrap/state-storage.sh {setup|cleanup|check-setup|check-cleanup} [region] [env]
#   setup          create the bucket (versioned, encrypted, private, HTTPS only) and a
#                  resource group that lists it, and write envs/<env>/backend.hcl (git-ignored)
#   cleanup        delete all of that again; refuses while the state still tracks resources
#   check-setup    run setup's checks only; changes nothing
#   check-cleanup  run cleanup's checks only; changes nothing
#   region         AWS region: us-east-1, us-east-2 or us-west-2 (default: us-east-2)
#   env            environment: dev or prod (default: dev)
#
# Sign in first: aws login --profile tflab && export AWS_PROFILE=tflab
# Set BOOTSTRAP_ASSUME_YES=1 to answer yes to the confirmation (bootstrap.sh does this
# after asking you once).
#
# Exit immediately on error, unset variable, or a failed command in a pipe
set -euo pipefail

SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
PROJECT=terraform-aws-lab
NONCURRENT_DAYS=90 # old state versions are kept this long, then deleted

usage() {
  echo "Usage: $0 {setup|cleanup|check-setup|check-cleanup} [us-east-1|us-east-2|us-west-2] [dev|prod]" >&2
  exit 1
}

die() {
  echo "ERROR: $*" >&2
  exit 1
}

# Asks a yes/no question; anything but y or Y stops the script
confirm() {
  if [[ "${BOOTSTRAP_ASSUME_YES:-}" == 1 ]]; then
    echo "$1 [y/N] y (BOOTSTRAP_ASSUME_YES=1)"
    return
  fi
  local answer=""
  read -r -p "$1 [y/N] " answer || true
  [[ "$answer" =~ ^[Yy]$ ]] || { echo "Aborted"; exit 1; }
}

main() {
  local cmd=${1:-}
  AWS_REGION_NAME=${2:-us-east-2}
  ENV=${3:-dev}
  case "$cmd" in
    setup|cleanup|check-setup|check-cleanup) ;;
    *) usage ;;
  esac
  init
  case "$cmd" in
    check-setup)   check_setup; echo "check-setup passed: nothing was changed" ;;
    check-cleanup) check_cleanup; echo "check-cleanup passed: nothing was changed" ;;
    setup)         setup ;;
    cleanup)       cleanup ;;
  esac
}

# Validates the inputs, checks the AWS sign-in and works out the names.
# Changes nothing.
init() {
  # Only known values: each maps to a name used in the resource names
  case "$ENV" in
    dev|prod) ;;
    *) echo "Unknown environment: $ENV (allowed: dev, prod)" >&2; usage ;;
  esac
  case "$AWS_REGION_NAME" in
    us-east-1) REGION=use1 ;;
    us-east-2) REGION=use2 ;;
    us-west-2) REGION=usw2 ;;
    *) echo "Unknown region: $AWS_REGION_NAME (allowed: us-east-1, us-east-2, us-west-2)" >&2; usage ;;
  esac
  export AWS_REGION=$AWS_REGION_NAME # every aws command below uses this region

  command -v aws >/dev/null || die "AWS CLI (aws) is not installed"
  command -v python3 >/dev/null || die "python3 is not installed"
  ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
    || die "Not signed in to AWS. Run: aws login --profile tflab && export AWS_PROFILE=tflab"
  CALLER_ARN=$(aws sts get-caller-identity --query Arn --output text)

  # Same name on every run: a short hash of the account ID (the ID itself stays out of the name)
  ACCOUNT_HASH=$(printf '%s' "$ACCOUNT_ID" | shasum | cut -c1-6)
  STATE_GROUP="rg-tfstate-${ENV}-${REGION}"
  BUCKET="tflab-tfstate-${ENV}-${REGION}-${ACCOUNT_HASH}" # globally unique: 3-63 lowercase letters, digits, hyphens
  (( ${#BUCKET} <= 63 )) || die "Bucket name too long: $BUCKET"
  STATE_KEY="${ENV}/${PROJECT}.tfstate"

  BACKEND_DIR="$SCRIPT_DIR/../envs/$ENV"
  BACKEND_FILE="$BACKEND_DIR/backend.hcl"
}

# The backend.hcl that matches these names
backend_content() {
  cat <<EOF
bucket       = "$BUCKET"
key          = "$STATE_KEY"
region       = "$AWS_REGION_NAME"
encrypt      = true
use_lockfile = true
EOF
}

# Reads one value from the existing backend.hcl, e.g. file_value bucket
# (quotes, spaces and a missing newline at the end don't matter)
file_value() {
  sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$BACKEND_FILE" | head -1
}

# True if the existing backend.hcl has the same five values setup would write
backend_matches() {
  [[ "$(file_value bucket)" == "$BUCKET" &&
     "$(file_value key)" == "$STATE_KEY" &&
     "$(file_value region)" == "$AWS_REGION_NAME" &&
     "$(file_value encrypt)" == "true" &&
     "$(file_value use_lockfile)" == "true" ]]
}

bucket_exists() {
  aws s3api head-bucket --bucket "$BUCKET" &>/dev/null
}

group_exists() {
  aws resource-groups get-group --group "$STATE_GROUP" &>/dev/null
}

# ---------- setup ----------

# Stops if envs/<env>/backend.hcl already points to a DIFFERENT state bucket,
# so setup never silently re-points Terraform at another state
check_setup() {
  if [[ -f "$BACKEND_FILE" ]] && ! backend_matches; then
    echo "envs/$ENV/backend.hcl has different values from what setup would write." >&2
    echo "Setup would write:" >&2
    backend_content | sed 's/^/    /' >&2
    echo "The file has:" >&2
    sed 's/^/    /' "$BACKEND_FILE" >&2
    echo >&2
    die "Move or delete envs/$ENV/backend.hcl first (if it points to an old state bucket, clean that up)."
  fi
  # A bucket name is global: someone else's bucket with this name would answer 403
  if ! bucket_exists && aws s3api head-bucket --bucket "$BUCKET" 2>&1 | grep -q 403; then
    die "Bucket name $BUCKET belongs to another account. Change the name pattern in this script."
  fi
  echo "Account: $ACCOUNT_ID as $CALLER_ARN"
  echo "State storage: s3://$BUCKET ($AWS_REGION_NAME), state file $STATE_KEY"
}

setup() {
  check_setup
  confirm "Create or update the state storage for '$ENV'?"

  # 1. Bucket. Outside us-east-1, AWS needs the region again as a "location constraint".
  if bucket_exists; then
    echo "Bucket $BUCKET exists"
  else
    if [[ "$AWS_REGION_NAME" == us-east-1 ]]; then
      aws s3api create-bucket --bucket "$BUCKET" --object-ownership BucketOwnerEnforced >/dev/null
    else
      aws s3api create-bucket --bucket "$BUCKET" --object-ownership BucketOwnerEnforced \
        --create-bucket-configuration "LocationConstraint=$AWS_REGION_NAME" >/dev/null
    fi
    aws s3api wait bucket-exists --bucket "$BUCKET"
    echo "Bucket $BUCKET created"
  fi

  # 2. No public access, ever (all four Block Public Access settings)
  aws s3api put-public-access-block --bucket "$BUCKET" --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true
  echo "Public access blocked"

  # 3. Keep old versions of the state (recovery after a bad apply)
  aws s3api put-bucket-versioning --bucket "$BUCKET" --versioning-configuration Status=Enabled
  echo "Versioning enabled"

  # 4. Encryption at rest with S3-managed keys (the default for new buckets; set explicitly)
  aws s3api put-bucket-encryption --bucket "$BUCKET" --server-side-encryption-configuration \
    '{"Rules":[{"ApplyServerSideEncryptionByDefault":{"SSEAlgorithm":"AES256"},"BucketKeyEnabled":true}]}'
  echo "Encryption at rest set (SSE-S3)"

  # 5. HTTPS only: refuse any request that doesn't use TLS
  aws s3api put-bucket-policy --bucket "$BUCKET" --policy "$(cat <<EOF
{"Version":"2012-10-17","Statement":[{"Sid":"DenyInsecureTransport","Effect":"Deny","Principal":"*",
 "Action":"s3:*","Resource":["arn:aws:s3:::$BUCKET","arn:aws:s3:::$BUCKET/*"],
 "Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}
EOF
)"
  echo "Bucket policy set: HTTPS only"

  # 6. Delete old state versions after $NONCURRENT_DAYS days, and unfinished uploads after 7
  aws s3api put-bucket-lifecycle-configuration --bucket "$BUCKET" --lifecycle-configuration "$(cat <<EOF
{"Rules":[{"ID":"expire-old-state-versions","Status":"Enabled","Filter":{},
 "NoncurrentVersionExpiration":{"NoncurrentDays":$NONCURRENT_DAYS},
 "AbortIncompleteMultipartUpload":{"DaysAfterInitiation":7}}]}
EOF
)"
  echo "Lifecycle rule set: old versions kept $NONCURRENT_DAYS days"

  # 7. Tags (the resource group below finds the bucket by them)
  aws s3api put-bucket-tagging --bucket "$BUCKET" --tagging "$(printf \
    '{"TagSet":[{"Key":"project","Value":"%s"},{"Key":"managed_by","Value":"bootstrap-script"},{"Key":"environment","Value":"%s"}]}' \
    "$PROJECT" "$ENV")"
  echo "Tags set"

  # 8. Resource group: the counterpart of Azure's rg-tfstate-*. It lists the bucket in the
  #    console but doesn't own it.
  if group_exists; then
    echo "Resource group $STATE_GROUP exists"
  else
    aws resource-groups create-group --name "$STATE_GROUP" \
      --description "Terraform state storage of $PROJECT in $ENV" \
      --resource-query "$(group_query)" \
      --tags "project=$PROJECT,managed_by=bootstrap-script,environment=$ENV" >/dev/null
    echo "Resource group $STATE_GROUP created"
  fi

  # 9. Access: your IAM user already has it through its own policy (AdministratorAccess).
  #    Azure needed a data role on the storage account; S3 doesn't.

  # 10. backend.hcl for Terraform (and for pipeline-identity.sh, which reads it)
  write_backend_file
}

# Tag query for the resource group: everything this script created for this project and env.
# The query is JSON inside a JSON string, so python builds it.
group_query() {
  python3 -I -c '
import json, sys
project, env = sys.argv[1], sys.argv[2]
query = {"ResourceTypeFilters": ["AWS::AllSupported"],
         "TagFilters": [{"Key": "project", "Values": [project]},
                        {"Key": "managed_by", "Values": ["bootstrap-script"]},
                        {"Key": "environment", "Values": [env]}]}
print(json.dumps({"Type": "TAG_FILTERS_1_0", "Query": json.dumps(query)}))' "$PROJECT" "$ENV"
}

write_backend_file() {
  if [[ ! -d "$BACKEND_DIR" ]]; then
    echo "There's no envs/$ENV folder yet. Save these lines as envs/$ENV/backend.hcl when you create it:"
    echo
    backend_content
    return
  fi
  if [[ -f "$BACKEND_FILE" ]]; then
    echo "envs/$ENV/backend.hcl is up to date"   # check_setup has made sure it matches
  else
    backend_content > "$BACKEND_FILE"
    echo "Wrote envs/$ENV/backend.hcl (git-ignored):"
    sed 's/^/    /' "$BACKEND_FILE"
  fi
}

# ---------- cleanup ----------

# Everything cleanup must know BEFORE it deletes anything. Sets NOTHING_TO_DELETE=1
# when neither the bucket nor the group exists. Stops if deleting would lose track of
# real resources or hit something this script didn't create.
check_cleanup() {
  NOTHING_TO_DELETE=0
  echo "Account: $ACCOUNT_ID as $CALLER_ARN"
  if ! bucket_exists && ! group_exists; then
    echo "Bucket $BUCKET and resource group $STATE_GROUP don't exist: no state storage to delete"
    NOTHING_TO_DELETE=1
    return
  fi

  if bucket_exists; then
    # Only a bucket this script created (tagged managed_by=bootstrap-script)
    local managed_by
    managed_by=$(aws s3api get-bucket-tagging --bucket "$BUCKET" \
                   --query "TagSet[?Key=='managed_by'].Value | [0]" --output text 2>/dev/null || true)
    [[ "$managed_by" == "bootstrap-script" ]] \
      || die "Bucket $BUCKET isn't tagged managed_by=bootstrap-script - not deleting it."
    check_state_is_empty
  fi
  echo "Will delete: bucket $BUCKET (every state file and old version in it) and resource group $STATE_GROUP"
}

# Refuses while any state file still tracks resources, or is locked by a running Terraform,
# or the bucket holds anything else. Deleting a state that still tracks resources would leave
# those resources running in AWS with nothing that knows about them.
check_state_is_empty() {
  local keys key count
  keys=$(aws s3api list-objects-v2 --bucket "$BUCKET" --query 'Contents[].Key' --output text) \
    || die "Could not list the objects in $BUCKET."
  [[ "$keys" == "None" ]] && keys=""

  TMP_DIR=$(mktemp -d)
  trap 'rm -rf "$TMP_DIR"' EXIT
  for key in $keys; do
    case "$key" in
      *.tfstate.tflock) die "State file '${key%.tflock}' is locked: a Terraform run is in progress. Wait for it to finish." ;;
      *.tfstate) ;;
      *) die "Bucket $BUCKET also contains '$key', which isn't a state file - not deleting it." ;;
    esac
    aws s3 cp "s3://$BUCKET/$key" "$TMP_DIR/state.json" --only-show-errors
    count=$(python3 -I -c 'import json, sys; print(len(json.load(open(sys.argv[1])).get("resources", [])))' \
              "$TMP_DIR/state.json") || die "State file '$key' isn't valid Terraform state JSON; check it by hand."
    (( count == 0 )) \
      || die "State file '$key' still tracks $count resource(s). Run 'terraform destroy' in envs/$ENV first."
    echo "State file '$key' is empty"
  done
}

# Deletes every object version and delete marker, 1000 at a time (a versioned bucket
# must be completely empty before it can be deleted)
empty_bucket() {
  local batch
  while :; do
    batch=$(aws s3api list-object-versions --bucket "$BUCKET" --max-items 1000 --output json \
      | python3 -I -c '
import json, sys
d = json.load(sys.stdin)
objs = [{"Key": v["Key"], "VersionId": v["VersionId"]}
        for v in (d.get("Versions") or []) + (d.get("DeleteMarkers") or [])]
print(json.dumps({"Objects": objs, "Quiet": True}) if objs else "")')
    [[ -n "$batch" ]] || break
    aws s3api delete-objects --bucket "$BUCKET" --delete "$batch" >/dev/null
  done
  echo "Emptied bucket $BUCKET (all versions)"
}

cleanup() {
  check_cleanup
  if [[ "$NOTHING_TO_DELETE" == 1 ]]; then
    remove_backend_file
    return
  fi
  confirm "Delete the state storage for '$ENV' for good?"

  # 1. The bucket: all versions first, then the bucket itself
  if bucket_exists; then
    empty_bucket
    aws s3api delete-bucket --bucket "$BUCKET"
    echo "Deleted bucket $BUCKET"
  fi

  # 2. The resource group (only a tag query; deleting it deletes nothing else)
  if group_exists; then
    aws resource-groups delete-group --group "$STATE_GROUP" >/dev/null
    echo "Deleted resource group $STATE_GROUP"
  fi

  # 3. The local backend.hcl that points to it
  remove_backend_file
  echo
  echo "Note: envs/$ENV/.terraform still remembers the old backend. After a new setup the names are"
  echo "the same, so 'terraform init -backend-config=backend.hcl' works; if it complains, add -reconfigure."
}

# Deletes envs/<env>/backend.hcl only if it points to THIS bucket
remove_backend_file() {
  [[ -f "$BACKEND_FILE" ]] || return 0
  if [[ "$(file_value bucket)" == "$BUCKET" ]]; then
    rm -f "$BACKEND_FILE"
    echo "Deleted envs/$ENV/backend.hcl"
  else
    echo "Kept envs/$ENV/backend.hcl: it points to another bucket ($(file_value bucket))"
  fi
}

main "$@"
