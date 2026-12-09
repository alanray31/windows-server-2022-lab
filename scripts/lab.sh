#!/usr/bin/env bash
# Builds, checks, or permanently deletes the lab. Build and destroy show the full plan and
# ask for confirmation first. They apply only the plan you reviewed.
#
#   scripts/lab.sh plan      Show what would change. This creates nothing.
#   scripts/lab.sh build     Create or update the lab. AWS charges start.
#   scripts/lab.sh status    Show the lab's servers and check the site.
#   scripts/lab.sh destroy   Delete everything in this lab's Terraform state. Keeps the database.
#   scripts/lab.sh data-plan    Show what would change for the separate database.
#   scripts/lab.sh data-build   Create or update the database. Run this before the first build.
#   scripts/lab.sh state-init  Set up a private S3 backend and migrate local state.
#
# There is no command to delete the database.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

PROJECT="Shasta-UCertify-Windows-Server-Lab"
# Each run has its own plan file, so another run cannot replace the plan you reviewed.
PLAN="lab-$$.tfplan"
trap 'rm -f "$PLAN" "data/$PLAN"' EXIT

usage() {
  echo "Usage: scripts/lab.sh plan | build | status | destroy | data-plan | data-build | state-init" >&2
  exit 2
}

[[ $# -eq 1 ]] || usage
command="$1"
case "$command" in plan | build | status | destroy | data-plan | data-build | state-init) ;; *) usage ;; esac

for tool in terraform aws curl; do
  command -v "$tool" >/dev/null || { echo "ERROR: install $tool first." >&2; exit 1; }
done

if ! account="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"; then
  echo "ERROR: sign in to AWS first." >&2
  exit 1
fi
echo "AWS account ending in ${account: -4}"
state_region="${TF_STATE_REGION:-us-east-1}"
[[ "$state_region" =~ ^[a-z]+(-[a-z]+)+-[0-9]+$ ]] || {
  echo "ERROR: TF_STATE_REGION must be a valid AWS region." >&2
  exit 1
}
state_bucket="shasta-ws22-state-${account}-${state_region}"
root_state_key="terraform/lab/terraform.tfstate"
data_state_key="terraform/lab-data/terraform.tfstate"
backend_config=(
  "-backend-config=bucket=$state_bucket"
  "-backend-config=region=$state_region"
  "-backend-config=encrypt=true"
  "-backend-config=use_lockfile=true"
)

# Confirmation must come from a person at the keyboard.
confirm() {
  local answer
  [[ -t 0 ]] || { echo "ERROR: run this in a terminal so you can confirm." >&2; exit 1; }
  read -r -p "Type $1 to continue: " answer
  [[ "$answer" == "$1" ]] || { echo "Canceled. Nothing changed."; exit 1; }
}

check_local_state_account() {
  local state_file="$1" accounts
  [[ -s "$state_file" ]] || return 0
  command -v python3 >/dev/null || {
    echo "ERROR: install python3 to verify local state account ownership." >&2
    exit 1
  }
  accounts="$(python3 - "$state_file" <<'PY'
import json
import re
import sys

with open(sys.argv[1], encoding="utf-8") as state_file:
    state = json.load(state_file)

accounts = set()
for resource in state.get("resources", []):
    for instance in resource.get("instances", []):
        arn = instance.get("attributes", {}).get("arn")
        if isinstance(arn, str):
            match = re.match(r"^arn:[^:]+:[^:]+:[^:]*:(\d{12}):", arn)
            if match:
                accounts.add(match.group(1))

print("\n".join(sorted(accounts)))
PY
)" || {
    echo "ERROR: could not safely read $state_file; state was not migrated." >&2
    exit 1
  }
  while IFS= read -r state_account; do
    [[ -z "$state_account" || "$state_account" == "$account" ]] && continue
    echo "ERROR: $state_file contains resources from another AWS account. Refusing to migrate state." >&2
    exit 1
  done <<<"$accounts"
}

init_root() {
  terraform init -input=false "${backend_config[@]}" \
    "-backend-config=key=$root_state_key" "$@"
}

init_data() {
  terraform -chdir=data init -input=false "${backend_config[@]}" \
    "-backend-config=key=$data_state_key" "$@"
}

initialize_state_backend() {
  local bucket_policy key

  check_local_state_account terraform.tfstate
  check_local_state_account data/terraform.tfstate

  echo "This will create or secure the versioned Terraform state bucket $state_bucket in AWS account ending in ${account: -4} and migrate local state if present."
  confirm state-init

  if ! aws s3api head-bucket --region "$state_region" --bucket "$state_bucket" \
    --expected-bucket-owner "$account" >/dev/null 2>&1; then
    if [[ "$state_region" == us-east-1 ]]; then
      aws s3api create-bucket --region "$state_region" --bucket "$state_bucket" >/dev/null
    else
      aws s3api create-bucket --region "$state_region" --bucket "$state_bucket" \
        --create-bucket-configuration "LocationConstraint=$state_region" >/dev/null
    fi
  fi

  aws s3api put-public-access-block --region "$state_region" --bucket "$state_bucket" \
    --public-access-block-configuration \
    BlockPublicAcls=true,IgnorePublicAcls=true,BlockPublicPolicy=true,RestrictPublicBuckets=true \
    --expected-bucket-owner "$account"
  aws s3api put-bucket-ownership-controls --region "$state_region" --bucket "$state_bucket" \
    --ownership-controls 'Rules=[{ObjectOwnership=BucketOwnerEnforced}]' \
    --expected-bucket-owner "$account"
  aws s3api put-bucket-encryption --region "$state_region" --bucket "$state_bucket" \
    --server-side-encryption-configuration \
    'Rules=[{ApplyServerSideEncryptionByDefault={SSEAlgorithm=AES256}}]' \
    --expected-bucket-owner "$account"
  aws s3api put-bucket-versioning --region "$state_region" --bucket "$state_bucket" \
    --versioning-configuration Status=Enabled \
    --expected-bucket-owner "$account"
  bucket_policy="$(printf '{"Version":"2012-10-17","Statement":[{"Sid":"DenyInsecureTransport","Effect":"Deny","Principal":"*","Action":"s3:*","Resource":["arn:aws:s3:::%s","arn:aws:s3:::%s/*"],"Condition":{"Bool":{"aws:SecureTransport":"false"}}}]}' "$state_bucket" "$state_bucket")"
  aws s3api put-bucket-policy --region "$state_region" --bucket "$state_bucket" --policy "$bucket_policy" \
    --expected-bucket-owner "$account"
  aws s3api put-bucket-tagging --region "$state_region" --bucket "$state_bucket" \
    --tagging "TagSet=[{Key=Project,Value=$PROJECT},{Key=Purpose,Value=Terraform-State}]" \
    --expected-bucket-owner "$account"

  for key in "$root_state_key" "$data_state_key"; do
    local remote_key
    remote_key="$(aws s3api list-objects-v2 --region "$state_region" \
      --bucket "$state_bucket" --prefix "$key" --max-keys 1 \
      --expected-bucket-owner "$account" \
      --query "Contents[?Key=='$key'].Key | [0]" --output text)" || {
      echo "ERROR: could not safely check remote state at $key." >&2
      exit 1
    }
    if [[ "$remote_key" == "$key" ]]; then
      echo "Using existing remote state at $key."
      if [[ "$key" == "$root_state_key" ]]; then init_root -reconfigure; else init_data -reconfigure; fi
    else
      echo "Migrating any local state to $key."
      if [[ "$key" == "$root_state_key" ]]; then
        init_root -migrate-state -force-copy
      else
        init_data -migrate-state -force-copy
      fi
    fi
  done
  aws s3api get-bucket-versioning --region "$state_region" --bucket "$state_bucket" \
    --expected-bucket-owner "$account" --query Status --output text |
    grep -qx Enabled || {
      echo "ERROR: S3 bucket versioning is not enabled." >&2
      exit 1
    }
  echo "Terraform state is stored in the private, versioned S3 bucket. Keep the local state backup until you verify the remote state."
}

# True if the text lists a resource. Data sources and blank lines do not count.
has_resource() {
  grep -v '^data\.' <<<"$1" | grep -q .
}

has_lab() {
  local resources
  # No state file means no lab. If the file exists but cannot be read, stop.
  if ! resources="$(terraform state list 2>/dev/null)"; then
    [[ ! -e terraform.tfstate ]] && return 1
    echo "ERROR: cannot read terraform.tfstate. The lab may still be running, so check AWS." >&2
    exit 1
  fi
  has_resource "$resources"
}

# Read a setting from the configuration. This works even if there is no state.
setting() {
  terraform console <<<"var.$1" | tr -d '"'
}

# Older labs have no saved region. After a destroy, Terraform prints nothing but still succeeds,
# so check the value too.
lab_region() {
  local region
  region="$(terraform output -raw region 2>/dev/null)" || region=""
  [[ "$region" =~ ^[a-z]+(-[a-z]+)+-[0-9]+$ ]] || region="$(setting aws_region)"
  echo "$region"
}

# Match the exact names this lab uses, so other labs in the account are not included.
find_servers() {
  aws ec2 describe-instances --region "$region" \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Name,Values=$prefix-dc01,$prefix-member01,$prefix-web01" \
    "Name=instance-state-name,Values=pending,running,stopping,stopped" "$@"
}

check_leftovers() {
  local servers networks addresses
  echo "Looking in $region for servers, networks and fixed addresses named $prefix:"
  servers="$(find_servers --query 'Reservations[].Instances[].InstanceId' --output text)"
  networks="$(aws ec2 describe-vpcs --region "$region" \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Name,Values=$prefix-vpc" --query 'Vpcs[].VpcId' --output text)"
  addresses="$(aws ec2 describe-addresses --region "$region" \
    --filters "Name=tag:Project,Values=$PROJECT" "Name=tag:Name,Values=$prefix-web-ip" --query 'Addresses[].AllocationId' --output text)"
  if [[ -n "$servers$networks$addresses" ]]; then
    echo "ERROR: found servers [$servers], networks [$networks], addresses [$addresses]. Check them in AWS." >&2
    exit 1
  fi
  echo "None found. Check AWS Billing over the next day or two."
}

wait_for_site() {
  local url
  url="$(terraform output -raw site_url 2>/dev/null)" || return 0
  [[ "$url" == https://* ]] || return 0
  if [[ "$(terraform output -raw power_state 2>/dev/null)" == stopped ]]; then
    echo "The servers are stopped, so the site is offline."
    return 0
  fi
  echo "Waiting up to 30 minutes for $url"
  for _ in {1..60}; do
    if [[ "$(curl -fsS --max-time 10 "$url/?health=1" 2>/dev/null)" == ok ]]; then
      echo "The site works: $url"
      return 0
    fi
    sleep 20
  done
  echo "ERROR: the site is not ready. Check C:\\Lab\\setup.log on the web server. AWS is still charging for the lab." >&2
  return 1
}

if [[ "$command" == state-init ]]; then
  initialize_state_backend
  exit 0
fi

# The database has its own folder and state, but uses the same region and name settings.
if [[ "$command" == data-* ]]; then
  settings=()
  if [[ -f terraform.tfvars ]]; then settings=(-var-file=../terraform.tfvars); fi
  init_data >/dev/null
  if [[ "$command" == data-plan ]]; then
    terraform -chdir=data plan -input=false ${settings[@]+"${settings[@]}"}
  else
    terraform -chdir=data plan -input=false ${settings[@]+"${settings[@]}"} -out="$PLAN"
    echo
    echo "AWS will charge for this disk even when the lab is destroyed."
    confirm data-build
    terraform -chdir=data apply -input=false "$PLAN"
  fi
  exit 0
fi

init_root >/dev/null

case "$command" in
  plan)
    terraform plan -input=false
    ;;
  build)
    terraform plan -input=false -out="$PLAN"
    echo
    echo "AWS will charge for this lab until you run: scripts/lab.sh destroy"
    confirm build
    terraform apply -input=false "$PLAN"
    wait_for_site
    echo "The domain servers can take up to an hour. Check them with labs/17-health-check.ps1."
    ;;
  status)
    has_lab || { echo "This folder has no lab state. If you built the lab elsewhere, check there."; exit 0; }
    region="$(lab_region)"
    prefix="$(setting name_prefix)"
    terraform output
    find_servers \
      --query "Reservations[].Instances[].[Tags[?Key=='Name']|[0].Value,State.Name,InstanceType]" --output table
    url="$(terraform output -raw site_url 2>/dev/null)" || url=""
    if [[ "$url" == https://* ]]; then
      if [[ "$(curl -fsS --max-time 10 "$url/?health=1" 2>/dev/null)" == ok ]]; then echo "Site: working"; else echo "Site: not responding"; fi
    fi
    ;;
  destroy)
    region="$(lab_region)"
    prefix="$(setting name_prefix)"
    # An earlier destroy may have stopped before this check, so run it even without a lab.
    if ! has_lab; then
      echo "This folder has no lab to delete. If you built the lab elsewhere, run this there."
      check_leftovers
      exit 0
    fi
    terraform plan -destroy -input=false -out="$PLAN"
    echo
    echo "This permanently deletes everything listed above, including the domain. It keeps the separate database."
    confirm destroy
    terraform apply -input=false "$PLAN"
    # If the state cannot be read, do not report that everything was deleted.
    if ! remaining="$(terraform state list)"; then
      echo "ERROR: could not confirm that everything was deleted. Check AWS." >&2
      exit 1
    fi
    if has_resource "$remaining"; then
      echo "ERROR: some resources are still in the state. Run this command again." >&2
      exit 1
    fi
    echo "Terraform deleted everything in the lab."
    check_leftovers
    ;;
esac
