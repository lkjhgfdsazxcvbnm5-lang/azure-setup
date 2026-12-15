#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "[1/3] Linting infra/main.bicep..."
bicep lint infra/main.bicep

echo "[2/3] Building infra/main.bicep..."
bicep build infra/main.bicep --stdout > /dev/null

echo "[3/3] Building infra/main.bicepparam..."
POSTGRES_ADMIN_PASSWORD="${POSTGRES_ADMIN_PASSWORD:-dummy-validate-password}" \
  bicep build-params infra/main.bicepparam --stdout > /dev/null

if [[ -f "infra/main.local.bicepparam" ]]; then
  echo "[extra] Building infra/main.local.bicepparam..."
  POSTGRES_ADMIN_PASSWORD="${POSTGRES_ADMIN_PASSWORD:-dummy-validate-password}" \
    bicep build-params infra/main.local.bicepparam --stdout > /dev/null
fi

echo "Validation succeeded."
