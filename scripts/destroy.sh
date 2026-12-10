#!/usr/bin/env bash
set -euo pipefail

NAME_PREFIX="${1:-azsetup}"
ENV_NAME="${2:-prod}"
RG_NAME="rg-${NAME_PREFIX}-${ENV_NAME}"

read -r -p "Delete resource group '${RG_NAME}' and all resources in it? [y/N]: " CONFIRM
if [[ ! "$CONFIRM" =~ ^[Yy]$ ]]; then
  echo "Aborted."
  exit 0
fi

az group delete --name "$RG_NAME" --yes --no-wait
echo "Deletion requested for resource group: ${RG_NAME}"
