#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT_DIR"

echo "[1/3] Linting infra/main.bicep..."
bicep lint infra/main.bicep

echo "[2/3] Building infra/main.bicep..."
bicep build infra/main.bicep --stdout > /dev/null

echo "[3/3] Building infra/main.bicepparam..."
bicep build-params infra/main.bicepparam --stdout > /dev/null

echo "Validation succeeded."
