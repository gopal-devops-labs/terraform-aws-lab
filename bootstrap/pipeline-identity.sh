#!/usr/bin/env bash

set -euo pipefail
# One-time setup: gives GitHub Actions access to AWS for Terraform runs.
# Creates the GitHub OIDC identity provider in IAM (one per account) and an IAM role that
# trusts only this repository's pull requests and its main branch, then sets the GitHub secrets.
# Prerequisites:
#   1. signed in with `aws login --profile tflab` and AWS_PROFILE=tflab, with IAM rights
#      (AdministratorAccess: the script creates an identity provider and a role);
#   2. logged in with `gh auth login` with admin rights on the repository (to set secrets).
#      The repository is the one this clone belongs to (your fork, for example). If the clone
#      has several remotes, choose it with GH_REPO=owner/name;
#   3. the state bucket already created and envs/dev/backend.hcl saved:
#           ./bootstrap/state-storage.sh setup us-east-2 dev
#      Or run both scripts in the right order with: ./bootstrap/bootstrap.sh setup
# Usage: ./bootstrap/pipeline-identity.sh setup          # create the provider, role and GitHub secrets
#        ./bootstrap/pipeline-identity.sh cleanup        # remove everything the setup created
#        ./bootstrap/pipeline-identity.sh check-setup    # run setup's checks only; changes nothing
#        ./bootstrap/pipeline-identity.sh check-cleanup  # run cleanup's checks only; changes nothing
# Set BOOTSTRAP_ASSUME_YES=1 to answer yes to the confirmation (bootstrap.sh does this after asking you once).

REPO="" # the GitHub repository of this clone; set by resolve_repo
PROJECT=terraform-aws-lab
ROLE_NAME=gh-terraform-aws-lab
OIDC_HOST=token.actions.githubusercontent.com
PERMISSIONS_POLICY=arn:aws:iam::aws:policy/PowerUserAccess # lab shortcut, like Contributor on Azure
SSH_PUBLIC_KEY=${SSH_PUBLIC_KEY:-$HOME/.ssh/id_ed25519.pub}

# The state bucket comes from the git-ignored backend.hcl, so the real bucket name
# never appears in the repository
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)
BACKEND_FILE="$SCRIPT_DIR/../envs/dev/backend.hcl"

GH_SECRETS=(AWS_ROLE_ARN TFSTATE_BUCKET TF_VAR_admin_ssh_public_key TF_VAR_allowed_ssh_cidr)
GH_VARIABLES=(AWS_REGION)

# Entry point. Called on the last line, once every function below is defined.
main() {
  case "${1:-}" in
    setup)         setup ;;
    cleanup)       cleanup ;;
    check-setup)   check_setup; echo "check-setup passed: nothing was changed" ;;
    check-cleanup) check_cleanup; echo "check-cleanup passed: nothing was changed" ;;
    *)             usage ;;
  esac
}

usage() {
  echo "Usage: $0 {setup|cleanup|check-setup|check-cleanup}" >&2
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

# Reads one value from backend.hcl, e.g. hcl_value bucket
# (quotes, spaces and a missing newline at the end don't matter)
hcl_value() {
  sed -n -E "s/^[[:space:]]*$1[[:space:]]*=[[:space:]]*\"?([^\"]*)\"?[[:space:]]*$/\1/p" "$BACKEND_FILE" | head -1
}

# Reads the state bucket and region from backend.hcl into STATE_BUCKET and STATE_REGION
load_backend() {
  STATE_BUCKET=$(hcl_value bucket)
  STATE_REGION=$(hcl_value region)
  [[ -n "$STATE_BUCKET" && -n "$STATE_REGION" ]] || die "bucket or region missing in $BACKEND_FILE"
}

# Both CLIs installed and signed in; works out the account and the names
check_logins() {
  command -v aws >/dev/null || die "AWS CLI (aws) is not installed"
  command -v gh >/dev/null || die "GitHub CLI (gh) is not installed"
  command -v python3 >/dev/null || die "python3 is not installed"
  ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text 2>/dev/null) \
    || die "Not signed in to AWS. Run: aws login --profile tflab && export AWS_PROFILE=tflab"
  CALLER_ARN=$(aws sts get-caller-identity --query Arn --output text)
  PROVIDER_ARN="arn:aws:iam::${ACCOUNT_ID}:oidc-provider/${OIDC_HOST}"
  gh auth status >/dev/null 2>&1 || die "Not logged in to GitHub. Run: gh auth login"
  resolve_repo
}

# Finds the GitHub repository this clone belongs to, from its git remote, so the script
# works in a fork too. GH_REPO=owner/name overrides it (gh repo view itself ignores GH_REPO).
# Admin rights are checked here, so a wrong repository stops the script before any change.
resolve_repo() {
  REPO=$(cd "$SCRIPT_DIR" && gh repo view ${GH_REPO:+"$GH_REPO"} --json nameWithOwner --jq .nameWithOwner 2>/dev/null) \
    || die "${GH_REPO:+GitHub repository '$GH_REPO' (from GH_REPO) not found. }Could not tell which GitHub repository to use. Set GH_REPO=owner/name and rerun."
  [[ "$REPO" == */* ]] || die "Unexpected GitHub repository name: '$REPO'"
  [[ $(gh api "repos/$REPO" --jq '.permissions.admin' 2>/dev/null) == "true" ]] \
    || die "You need admin rights on $REPO to set its secrets. Use your own fork, or set GH_REPO=owner/name."
}

role_exists() {
  aws iam get-role --role-name "$ROLE_NAME" &>/dev/null
}

provider_exists() {
  aws iam get-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN" &>/dev/null
}

# Checks everything setup needs that doesn't depend on the state storage, so
# bootstrap.sh can run it BEFORE the bucket (and backend.hcl) exists
preflight_tools() {
  check_logins
  [[ -f "$SSH_PUBLIC_KEY" ]] || die "SSH public key not found: $SSH_PUBLIC_KEY (set SSH_PUBLIC_KEY to use another one)"

  # A role with this name that this script didn't create: stop rather than take it over
  if role_exists; then
    local managed_by
    managed_by=$(aws iam list-role-tags --role-name "$ROLE_NAME" \
                   --query "Tags[?Key=='managed_by'].Value | [0]" --output text)
    [[ "$managed_by" == "bootstrap-script" ]] \
      || die "IAM role '$ROLE_NAME' exists but isn't tagged managed_by=bootstrap-script. Rename or delete it first."
  fi

  # Your public IP for the SSH rule. A failed assignment stops the script (set -e),
  # unlike a $(...) used directly as an argument, which would silently give "/32"
  # NOTE: In enterprise environments, ipify may be blocked; use the CIDR your security team allows.
  MY_IP=$(curl -fsS --max-time 10 https://api.ipify.org) || die "Could not get your public IP from api.ipify.org"
  [[ "$MY_IP" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Unexpected public IP value: '$MY_IP'"
}

# setup's checks that work before the state storage exists (bootstrap.sh runs this first).
# If backend.hcl is already there, it must be readable too.
check_setup() {
  preflight_tools
  if [[ -f "$BACKEND_FILE" ]]; then
    load_backend
  fi
}

# Checks everything setup needs BEFORE creating anything, so a missing tool,
# file or value can't leave a half-finished setup behind
preflight() {
  preflight_tools
  [[ -f "$BACKEND_FILE" ]] || die "Not found: $BACKEND_FILE. Run: ./bootstrap/state-storage.sh setup"

  load_backend
  aws s3api head-bucket --bucket "$STATE_BUCKET" --region "$STATE_REGION" &>/dev/null \
    || die "Bucket '$STATE_BUCKET' (from backend.hcl) not found. Run: ./bootstrap/state-storage.sh setup"

  # Show where everything will be created, and ask before going on
  echo "Account:           $ACCOUNT_ID as $CALLER_ARN"
  echo "GitHub repository: $REPO"
  echo "State bucket:      $STATE_BUCKET ($STATE_REGION)"
  echo "Pipeline role:     $ROLE_NAME with $PERMISSIONS_POLICY"
  echo "SSH source:        $MY_IP/32"
  confirm "Create or update the pipeline identity, its permissions and the GitHub secrets?"
}

# The role's trust policy: only GitHub's OIDC tokens, only for this audience, and only
# for these two subjects (StringEquals with a list means "any of these")
trust_policy() {
  python3 -I -c '
import json, sys
provider, host, prefix = sys.argv[1:4]
print(json.dumps({"Version": "2012-10-17", "Statement": [{
    "Effect": "Allow",
    "Principal": {"Federated": provider},
    "Action": "sts:AssumeRoleWithWebIdentity",
    "Condition": {"StringEquals": {
        host + ":aud": "sts.amazonaws.com",
        host + ":sub": [prefix + ":pull_request", prefix + ":ref:refs/heads/main"]}}}]}))
' "$PROVIDER_ARN" "$OIDC_HOST" "$SUB_PREFIX"
}

TAGS=(Key=project,Value=$PROJECT Key=managed_by,Value=bootstrap-script)

# Creates the identity provider, the role and its permissions, and the GitHub secrets
# and variables. Safe to re-run: existing objects are reused.
setup() {
  preflight

  # 1. GitHub's OIDC identity provider. There's one per account for this URL, shared by every
  #    role that trusts GitHub. AWS checks GitHub's certificate itself, so no thumbprint is needed.
  if provider_exists; then
    echo "OIDC identity provider for $OIDC_HOST exists, reusing it"
  else
    aws iam create-open-id-connect-provider --url "https://$OIDC_HOST" \
      --client-id-list sts.amazonaws.com --tags "${TAGS[@]}" >/dev/null
    echo "Created OIDC identity provider for $OIDC_HOST"
  fi

  # 2. The role and who may assume it.
  # Newer repos use immutable subjects (repo:OWNER@OWNER_ID/REPO@REPO_ID:...), so ask
  # GitHub for this repo's prefix; fall back to the old name-only form.
  SUB_PREFIX=$(gh api "repos/$REPO/actions/oidc/customization/sub" --jq '.sub_claim_prefix // empty' 2>/dev/null || true)
  SUB_PREFIX=${SUB_PREFIX:-repo:$REPO}
  if role_exists; then
    # Same name, maybe a different repository (a rename or a fork): set the trust policy again
    aws iam update-assume-role-policy --role-name "$ROLE_NAME" --policy-document "$(trust_policy)"
    echo "Role $ROLE_NAME exists; trust policy set for $SUB_PREFIX (pull requests and main)"
  else
    aws iam create-role --role-name "$ROLE_NAME" \
      --description "GitHub Actions role for $REPO (Terraform plan and apply)" \
      --assume-role-policy-document "$(trust_policy)" \
      --max-session-duration 3600 --tags "${TAGS[@]}" >/dev/null
    echo "Created role $ROLE_NAME, trusted by $SUB_PREFIX (pull requests and main)"
  fi

  # 3. Permissions (attaching an attached policy again is not an error).
  #    PowerUserAccess covers EC2, VPC and S3, so it also covers the state bucket: unlike
  #    Azure, no second grant on the storage is needed. It can't manage IAM.
  aws iam attach-role-policy --role-name "$ROLE_NAME" --policy-arn "$PERMISSIONS_POLICY"
  echo "Attached $PERMISSIONS_POLICY"

  # 4. Check
  ROLE_ARN=$(aws iam get-role --role-name "$ROLE_NAME" --query Role.Arn --output text)
  aws iam get-role --role-name "$ROLE_NAME" \
    --query 'Role.AssumeRolePolicyDocument.Statement[0].Condition.StringEquals' --output json
  aws iam list-attached-role-policies --role-name "$ROLE_NAME" --query 'AttachedPolicies[].PolicyName' --output text

  # 5. GitHub secrets and variables for the repository
  gh secret set AWS_ROLE_ARN               --repo "$REPO" --body "$ROLE_ARN"
  gh secret set TFSTATE_BUCKET             --repo "$REPO" --body "$STATE_BUCKET"
  gh secret set TF_VAR_admin_ssh_public_key --repo "$REPO" < "$SSH_PUBLIC_KEY"
  gh secret set TF_VAR_allowed_ssh_cidr    --repo "$REPO" --body "$MY_IP/32"
  gh variable set AWS_REGION               --repo "$REPO" --body "$STATE_REGION"
  gh secret list --repo "$REPO" && gh variable list --repo "$REPO"
}

# Removes what this script creates: GitHub secrets/variables, the role (with its policies)
# and, if no other role uses it, the OIDC identity provider.
# Leaves the state bucket alone: this script doesn't create it.
# Everything cleanup must know BEFORE it deletes anything; sets DELETE_ROLE and DELETE_PROVIDER
check_cleanup() {
  check_logins
  echo "Account: $ACCOUNT_ID as $CALLER_ARN"
  DELETE_ROLE=0
  DELETE_PROVIDER=0

  if role_exists; then
    local managed_by
    managed_by=$(aws iam list-role-tags --role-name "$ROLE_NAME" \
                   --query "Tags[?Key=='managed_by'].Value | [0]" --output text)
    [[ "$managed_by" == "bootstrap-script" ]] \
      || die "IAM role '$ROLE_NAME' isn't tagged managed_by=bootstrap-script - not deleting it."
    DELETE_ROLE=1
  fi

  if provider_exists; then
    local provider_tag users
    provider_tag=$(aws iam list-open-id-connect-provider-tags --open-id-connect-provider-arn "$PROVIDER_ARN" \
                     --query "Tags[?Key=='project'].Value | [0]" --output text)
    # Other roles that trust the provider (other repos or teams): keep it for them
    users=$(aws iam list-roles --query "Roles[?RoleName!='$ROLE_NAME'].[RoleName, to_string(AssumeRolePolicyDocument)]" \
              --output text | grep -F "$PROVIDER_ARN" | cut -f1 | tr '\n' ' ' || true)
    if [[ "$provider_tag" != "$PROJECT" ]]; then
      echo "Keeping the OIDC identity provider: this script didn't create it"
    elif [[ -n "$users" ]]; then
      echo "Keeping the OIDC identity provider: other roles use it ($users)"
    else
      DELETE_PROVIDER=1
    fi
  fi

  echo "Will delete: GitHub secrets and variables in $REPO$( ((DELETE_ROLE)) && echo "; role $ROLE_NAME and its policies")$( ((DELETE_PROVIDER)) && echo "; the OIDC identity provider for $OIDC_HOST")"
}

cleanup() {
  check_cleanup
  confirm "Delete the pipeline identity and the GitHub secrets in '$REPO'?"

  # 1. GitHub secrets and variables
  for name in "${GH_SECRETS[@]}"; do
    gh secret delete "$name" --repo "$REPO" 2>/dev/null && echo "Deleted secret $name" \
      || echo "Secret $name not found, skipping"
  done
  for name in "${GH_VARIABLES[@]}"; do
    gh variable delete "$name" --repo "$REPO" 2>/dev/null && echo "Deleted variable $name" \
      || echo "Variable $name not found, skipping"
  done

  # 2. The role: an IAM role can't be deleted while policies are attached to it.
  #    NOTE: this removes EVERY policy on the role, also any added by hand.
  if ((DELETE_ROLE)); then
    local arn name
    for arn in $(aws iam list-attached-role-policies --role-name "$ROLE_NAME" --query 'AttachedPolicies[].PolicyArn' --output text); do
      aws iam detach-role-policy --role-name "$ROLE_NAME" --policy-arn "$arn"
      echo "Detached $arn"
    done
    for name in $(aws iam list-role-policies --role-name "$ROLE_NAME" --query 'PolicyNames[]' --output text); do
      aws iam delete-role-policy --role-name "$ROLE_NAME" --policy-name "$name"
      echo "Deleted inline policy $name"
    done
    aws iam delete-role --role-name "$ROLE_NAME"
    echo "Deleted role $ROLE_NAME"
  else
    echo "Role $ROLE_NAME not found, skipping"
  fi

  # 3. The identity provider, only if this script created it and nothing else uses it
  if ((DELETE_PROVIDER)); then
    aws iam delete-open-id-connect-provider --open-id-connect-provider-arn "$PROVIDER_ARN"
    echo "Deleted the OIDC identity provider for $OIDC_HOST"
  fi
}

main "$@"
