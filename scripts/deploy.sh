#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

LOCATION="${LOCATION:-japaneast}"
DEPLOYMENT_NAME="azure-setup-$(date +%Y%m%d%H%M%S)"

bash scripts/validate.sh

az deployment sub create \
  --location "$LOCATION" \
  --template-file infra/main.bicep \
  --parameters infra/main.bicepparam \
  --name "$DEPLOYMENT_NAME" \
  --confirm-with-what-if
