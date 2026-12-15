#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

LOCATION="${LOCATION:-japaneast}"
DEPLOYMENT_NAME="azure-setup-$(date +%Y%m%d%H%M%S)"
if [[ -f "infra/main.local.bicepparam" ]]; then
  PARAM_FILE="infra/main.local.bicepparam"
else
  PARAM_FILE="infra/main.bicepparam"
fi

bash scripts/validate.sh

echo "Using parameter file: ${PARAM_FILE}"
az deployment sub what-if \
  --location "$LOCATION" \
  --template-file infra/main.bicep \
  --parameters "$PARAM_FILE" \
  --name "$DEPLOYMENT_NAME"
