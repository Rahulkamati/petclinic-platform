#!/usr/bin/env bash
# Authenticate Docker to the private ECR registry (PETPLAT-21).
#
# Usage: scripts/ecr-login.sh [--region <region>] [--profile <aws-profile>]
#   --region   AWS region (default: ap-southeast-2, the only allowed region)
#   --profile  AWS CLI profile (default: current credentials)
#
# The registry account is resolved from the active credentials, so nothing
# account-specific is hard-coded. Works on macOS, Linux and Git Bash.
set -euo pipefail

REGION="ap-southeast-2"
PROFILE_ARGS=()

usage() { sed -n '2,9p' "$0" | sed 's/^# \{0,1\}//'; }

while [[ $# -gt 0 ]]; do
  case "$1" in
    --region)  REGION="${2:?--region needs a value}"; shift 2 ;;
    --profile) PROFILE_ARGS=(--profile "${2:?--profile needs a value}"); shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [[ "$REGION" != "ap-southeast-2" ]]; then
  echo "WARNING: region '$REGION' — this account only allows ap-southeast-2 (SCP); expect AccessDenied." >&2
fi

for cmd in aws docker; do
  command -v "$cmd" >/dev/null 2>&1 || { echo "ERROR: '$cmd' not found on PATH." >&2; exit 1; }
done

ACCOUNT_ID="$(aws sts get-caller-identity ${PROFILE_ARGS[@]+"${PROFILE_ARGS[@]}"} --region "$REGION" --query Account --output text)"
REGISTRY="${ACCOUNT_ID}.dkr.ecr.${REGION}.amazonaws.com"

aws ecr get-login-password ${PROFILE_ARGS[@]+"${PROFILE_ARGS[@]}"} --region "$REGION" \
  | docker login --username AWS --password-stdin "$REGISTRY"

echo "Logged in to ${REGISTRY} (token valid for 12 hours)."
