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
#
# There is no command to delete the database.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."

PROJECT="Shasta-UCertify-Windows-Server-Lab"
# Each run has its own plan file, so another run cannot replace the plan you reviewed.
PLAN="lab-$$.tfplan"
trap 'rm -f "$PLAN" "data/$PLAN"' EXIT

usage() {
  echo "Usage: scripts/lab.sh plan | build | status | destroy | data-plan | data-build" >&2
  exit 2
}

[[ $# -eq 1 ]] || usage
command="$1"
case "$command" in plan | build | status | destroy | data-plan | data-build) ;; *) usage ;; esac

for tool in terraform aws curl; do
  command -v "$tool" >/dev/null || { echo "ERROR: install $tool first." >&2; exit 1; }
done

if ! account="$(aws sts get-caller-identity --query Account --output text 2>/dev/null)"; then
  echo "ERROR: sign in to AWS first." >&2
  exit 1
fi
echo "AWS account ending in ${account: -4}"

# Confirmation must come from a person at the keyboard.
confirm() {
  local answer
  [[ -t 0 ]] || { echo "ERROR: run this in a terminal so you can confirm." >&2; exit 1; }
  read -r -p "Type $1 to continue: " answer
  [[ "$answer" == "$1" ]] || { echo "Canceled. Nothing changed."; exit 1; }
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

# The database has its own folder and state, but uses the same region and name settings.
if [[ "$command" == data-* ]]; then
  settings=()
  if [[ -f terraform.tfvars ]]; then settings=(-var-file=../terraform.tfvars); fi
  terraform -chdir=data init -input=false >/dev/null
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

terraform init -input=false >/dev/null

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
