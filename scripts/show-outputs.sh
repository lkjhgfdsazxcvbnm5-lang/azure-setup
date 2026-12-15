#!/usr/bin/env bash
set -euo pipefail

NAME_PREFIX="${1:-azsetup}"
ENV_NAME="${2:-prod}"
RG_NAME="rg-${NAME_PREFIX}-${ENV_NAME}"

echo "=== Resource Group: ${RG_NAME} ==="

LATEST_DEPLOYMENT="$(az deployment sub list \
  --query "sort_by([?starts_with(name, 'azure-setup-') && properties.provisioningState=='Succeeded'], &properties.timestamp)[-1].name" \
  -o tsv 2>/dev/null || true)"

if [[ -n "$LATEST_DEPLOYMENT" ]]; then
  echo "--- Bicep Deployment Outputs (${LATEST_DEPLOYMENT}) ---"
  az deployment sub show \
    --name "$LATEST_DEPLOYMENT" \
    --query "properties.outputs" \
    -o table
else
  echo "(No succeeded subscription deployment named 'azure-setup-*' found; querying resource group directly.)"
fi

ACR_NAME="$(az acr list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
ST_NAME="$(az storage account list -g "$RG_NAME" --query "[? !starts_with(name, 'stacme')].name | [0]" -o tsv 2>/dev/null || true)"
REDIS_NAME="$(az redisenterprise list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
PG_HOST="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].fullyQualifiedDomainName' -o tsv 2>/dev/null || true)"
ACA_NAME="$(az containerapp list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
DB_BACKUP_JOB="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-dbbackup-')].name | [0]" -o tsv 2>/dev/null || true)"
TLS_CERT_JOB="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-cert-')].name | [0]" -o tsv 2>/dev/null || true)"
AGW_IP="$(az network public-ip list -g "$RG_NAME" --query '[0].ipAddress' -o tsv 2>/dev/null || true)"
AGW_HAS_HTTPS="$(az network application-gateway list -g "$RG_NAME" --query "[0].httpListeners[?protocol=='Https'] | length(@)" -o tsv 2>/dev/null || echo '0')"
SWA_HOST="$(az staticwebapp list -g "$RG_NAME" --query '[0].defaultHostname' -o tsv 2>/dev/null || true)"
ALERT_AG="$(az monitor action-group list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"

echo ""
echo "=== Endpoints ==="
echo "App Gateway IP  : ${AGW_IP:-<pending>}"
if [[ "${AGW_HAS_HTTPS:-0}" -gt 0 ]]; then
  echo "App Gateway TLS : Enabled (HTTPS:443 + HTTP->HTTPS redirect)"
else
  echo "App Gateway URL : http://${AGW_IP:-<pending>} (HTTP only / tlsMode=none)"
fi
if [[ -n "$SWA_HOST" ]]; then
  echo "Static Web App  : https://${SWA_HOST}"
else
  echo "Static Web App  : <disabled or pending>"
fi
echo "Container App   : ${ACA_NAME:-<none>}"
echo "DB Backup Job   : ${DB_BACKUP_JOB:-<disabled or none>}"
if [[ -n "$DB_BACKUP_JOB" ]]; then
  echo "  -> Manual run : az containerapp job start -n ${DB_BACKUP_JOB} -g ${RG_NAME}"
fi
echo "TLS Cert Job    : ${TLS_CERT_JOB:-<disabled or none>}"
if [[ -n "$TLS_CERT_JOB" ]]; then
  echo "  -> Manual run : az containerapp job start -n ${TLS_CERT_JOB} -g ${RG_NAME}"
fi
echo "Alert ActionGrp : ${ALERT_AG:-<disabled or none>}"

if [[ -n "$ACR_NAME" ]]; then
  ACR_SERVER="$(az acr show -n "$ACR_NAME" -g "$RG_NAME" --query 'loginServer' -o tsv)"
  ACR_USER="$(az acr credential show -n "$ACR_NAME" -g "$RG_NAME" --query 'username' -o tsv)"
  ACR_PASS="$(az acr credential show -n "$ACR_NAME" -g "$RG_NAME" --query 'passwords[0].value' -o tsv)"
  echo ""
  echo "=== Docker Registry (ACR) ==="
  echo "ACR_LOGIN_SERVER=${ACR_SERVER}"
  echo "ACR_USERNAME=${ACR_USER}"
  echo "ACR_PASSWORD=${ACR_PASS}"
  echo ""
  echo "# Docker login / build / push example:"
  echo "docker login ${ACR_SERVER} -u ${ACR_USER} -p '${ACR_PASS}'"
  echo "docker build -t ${ACR_SERVER}/laravel-app:latest ."
  echo "docker push ${ACR_SERVER}/laravel-app:latest"
  echo "az containerapp update -n ${ACA_NAME:-ca-${NAME_PREFIX}-${ENV_NAME}} -g ${RG_NAME} --image ${ACR_SERVER}/laravel-app:latest"
fi

ST_KEY=""
ST_CONN=""
ST_BLOB_URL=""
if [[ -n "$ST_NAME" ]]; then
  ST_KEY="$(az storage account keys list -n "$ST_NAME" -g "$RG_NAME" --query '[0].value' -o tsv)"
  ST_CONN="$(az storage account show-connection-string -n "$ST_NAME" -g "$RG_NAME" --query 'connectionString' -o tsv)"
  ST_BLOB_URL="$(az storage account show -n "$ST_NAME" -g "$RG_NAME" --query 'primaryEndpoints.blob' -o tsv)"
fi

REDIS_HOST=""
REDIS_PORT="10000"
REDIS_KEY=""
if [[ -n "$REDIS_NAME" ]]; then
  REDIS_HOST="$(az redisenterprise show -n "$REDIS_NAME" -g "$RG_NAME" --query 'hostName' -o tsv 2>/dev/null || true)"
  REDIS_PORT="$(az redisenterprise database show --cluster-name "$REDIS_NAME" -g "$RG_NAME" --database-name default --query 'port' -o tsv 2>/dev/null || echo '10000')"
  REDIS_KEY="$(az redisenterprise database list-keys --cluster-name "$REDIS_NAME" -g "$RG_NAME" --database-name default --query 'primaryKey' -o tsv 2>/dev/null || true)"
fi

echo ""
echo "=== Laravel .env Snippet ==="
cat <<EOF
APP_ENV=${ENV_NAME}
LOG_CHANNEL=stderr

DB_CONNECTION=pgsql
DB_HOST=${PG_HOST:-<pending>}
DB_PORT=5432
DB_DATABASE=appdb
DB_USERNAME=pgadmin
DB_PASSWORD=<POSTGRES_ADMIN_PASSWORD>
DB_SSLMODE=require

REDIS_HOST=${REDIS_HOST:-<pending>}
REDIS_PORT=${REDIS_PORT}
REDIS_PASSWORD=${REDIS_KEY:-<pending>}
REDIS_SCHEME=tls

AZURE_STORAGE_NAME=${ST_NAME:-<pending>}
AZURE_STORAGE_KEY=${ST_KEY:-<pending>}
AZURE_STORAGE_CONNECTION_STRING=${ST_CONN:-<pending>}
AZURE_STORAGE_CONTAINER=uploads
AZURE_STORAGE_URL=${ST_BLOB_URL:-<pending>}
EOF
