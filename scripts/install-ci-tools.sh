#!/usr/bin/env bash
# Installs pinned, checksum-verified tools on Linux x86_64 GitHub runners.
set -euo pipefail

TERRAFORM_VERSION="${TERRAFORM_VERSION:-1.17.2}"
TERRAFORM_SHA256="e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b"
TRIVY_VERSION="0.76.2"
TRIVY_SHA256="bc0fc726e017b8927a62b2d3531d7a84ee01769daf5c99ed866dced54089fdbf"
ACTIONLINT_VERSION="1.7.12"
ACTIONLINT_SHA256="8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8"

[[ "$(uname -s)-$(uname -m)" == "Linux-x86_64" ]] || { echo "ERROR: Linux x86_64 only." >&2; exit 1; }

bin="${RUNNER_TEMP:?}/ci-tools"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$bin"

# fetch URL SHA256 FILE: a version that does not match its checksum fails here.
fetch() {
  curl -fsSL --proto '=https' --retry 3 -o "$tmp/$3" "$1"
  echo "$2  $tmp/$3" | sha256sum -c - >/dev/null
}

fetch "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_amd64.zip" \
  "$TERRAFORM_SHA256" terraform.zip
unzip -qo "$tmp/terraform.zip" terraform -d "$bin"

gh="https://github.com"
fetch "$gh/aquasecurity/trivy/releases/download/v${TRIVY_VERSION}/trivy_${TRIVY_VERSION}_Linux-64bit.tar.gz" \
  "$TRIVY_SHA256" trivy.tgz
tar -xzf "$tmp/trivy.tgz" -C "$bin" trivy
fetch "$gh/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_amd64.tar.gz" \
  "$ACTIONLINT_SHA256" actionlint.tgz
tar -xzf "$tmp/actionlint.tgz" -C "$bin" actionlint

echo "$bin" >>"${GITHUB_PATH:?}"
