#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# generate-docs.sh — デプロイ後のシステム構成 & CI/CD 接続情報ドキュメント生成
# =============================================================================
# 出力先（.gitignore 済み・ローカル確認専用）:
#   - generated/system-overview.md   : システム構成図・実リソース一覧・非機密 CI/CD 変数
#   - generated/cicd-credentials.md  : CI/CD Secrets 登録用認証情報 & Laravel .env（chmod 600）
#
# 使い方:
#   bash scripts/generate-docs.sh                   # infra/main.bicepparam から自動判別
#   bash scripts/generate-docs.sh azsetup prod      # prefix / env を明示指定
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "${ROOT_DIR}/infra/main.local.bicepparam" ]]; then
  PARAM_FILE="${ROOT_DIR}/infra/main.local.bicepparam"
else
  PARAM_FILE="${ROOT_DIR}/infra/main.bicepparam"
fi
OUT_DIR="${ROOT_DIR}/generated"

parse_param_string() {
  local key="$1"
  local fallback="$2"
  if [[ -f "$PARAM_FILE" ]]; then
    local val
    val="$(grep -E "^param[[:space:]]+${key}[[:space:]]*=" "$PARAM_FILE" \
      | head -n 1 \
      | sed -E "s/^[^=]+=[[:space:]]*'([^']*)'.*/\1/" || true)"
    if [[ -n "$val" ]]; then
      echo "$val"
      return
    fi
  fi
  echo "$fallback"
}

parse_param_bool() {
  local key="$1"
  local fallback="$2"
  if [[ -f "$PARAM_FILE" ]]; then
    local val
    val="$(grep -E "^param[[:space:]]+${key}[[:space:]]*=" "$PARAM_FILE" \
      | head -n 1 \
      | sed -E "s/^[^=]+=[[:space:]]*(true|false).*/\1/" || true)"
    if [[ "$val" == "true" || "$val" == "false" ]]; then
      echo "$val"
      return
    fi
  fi
  echo "$fallback"
}

parse_container_paths() {
  if [[ -f "$PARAM_FILE" ]]; then
    awk '
      /^param[[:space:]]+containerAppPaths[[:space:]]*=/ { in_arr=1; next }
      in_arr && /^\]/ { in_arr=0 }
      in_arr {
        if (match($0, /\x27[^\x27]+\x27/)) {
          print substr($0, RSTART+1, RLENGTH-2)
        }
      }
    ' "$PARAM_FILE"
  fi
}

NAME_PREFIX="${1:-$(parse_param_string namePrefix azsetup)}"
ENV_NAME="${2:-$(parse_param_string environmentName prod)}"
LOCATION="$(parse_param_string location japaneast)"
ENABLE_SWA_PARAM="$(parse_param_bool enableStaticWebApp true)"
TLS_MODE_PARAM="$(parse_param_string tlsMode none)"
CUSTOM_DOMAIN_PARAM="$(parse_param_string customDomain '')"
RG_NAME="rg-${NAME_PREFIX}-${ENV_NAME}"
GENERATED_AT="$(date '+%Y-%m-%d %H:%M:%S %Z')"

if ! az account show >/dev/null 2>&1; then
  echo "Error: Azure CLI にログインしていません。先に 'az login' を実行してください。" >&2
  exit 1
fi

if ! az group exists --name "$RG_NAME" | grep -qi '^true$'; then
  echo "Error: Resource Group '${RG_NAME}' が見つかりません。先にデプロイを実行してください。" >&2
  exit 1
fi

echo "Fetching deployed Azure resources from ${RG_NAME}..."

# --- Account metadata ---
SUBSCRIPTION_ID="$(az account show --query 'id' -o tsv 2>/dev/null || true)"
SUBSCRIPTION_NAME="$(az account show --query 'name' -o tsv 2>/dev/null || true)"
TENANT_ID="$(az account show --query 'tenantId' -o tsv 2>/dev/null || true)"

# --- Core resources ---
ID_NAME="$(az identity show -n "id-${NAME_PREFIX}-${ENV_NAME}" -g "$RG_NAME" --query 'name' -o tsv 2>/dev/null || az identity list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
ID_CLIENT_ID="$(az identity show -n "id-${NAME_PREFIX}-${ENV_NAME}" -g "$RG_NAME" --query 'clientId' -o tsv 2>/dev/null || az identity list -g "$RG_NAME" --query '[0].clientId' -o tsv 2>/dev/null || true)"

LOG_NAME="$(az monitor log-analytics workspace list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
LOG_RETENTION="$(az monitor log-analytics workspace list -g "$RG_NAME" --query '[0].retentionInDays' -o tsv 2>/dev/null || true)"

VNET_NAME="$(az network vnet list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
VNET_CIDR="$(az network vnet list -g "$RG_NAME" --query '[0].addressSpace.addressPrefixes[0]' -o tsv 2>/dev/null || true)"
PE_LIST="$(az network private-endpoint list -g "$RG_NAME" --query '[].name' -o tsv 2>/dev/null | paste -sd ', ' - || true)"

AGW_NAME="$(az network application-gateway list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
AGW_SKU="$(az network application-gateway list -g "$RG_NAME" --query '[0].sku.name' -o tsv 2>/dev/null || true)"
AGW_IP="$(az network public-ip list -g "$RG_NAME" --query '[0].ipAddress' -o tsv 2>/dev/null || true)"

ACA_NAME="$(az containerapp list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
ACA_FQDN="$(az containerapp list -g "$RG_NAME" --query '[0].properties.configuration.ingress.fqdn' -o tsv 2>/dev/null || true)"
ACA_CPU="$(az containerapp list -g "$RG_NAME" --query '[0].properties.template.containers[0].resources.cpu' -o tsv 2>/dev/null || true)"
ACA_MEM="$(az containerapp list -g "$RG_NAME" --query '[0].properties.template.containers[0].resources.memory' -o tsv 2>/dev/null || true)"
ACA_MIN="$(az containerapp list -g "$RG_NAME" --query '[0].properties.template.scale.minReplicas' -o tsv 2>/dev/null || true)"
ACA_MAX="$(az containerapp list -g "$RG_NAME" --query '[0].properties.template.scale.maxReplicas' -o tsv 2>/dev/null || true)"
DB_BACKUP_JOB="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-dbbackup-')].name | [0]" -o tsv 2>/dev/null || true)"
DB_BACKUP_CRON="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-dbbackup-')].properties.configuration.scheduleTriggerConfig.cronExpression | [0]" -o tsv 2>/dev/null || true)"
TLS_CERT_JOB="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-cert-')].name | [0]" -o tsv 2>/dev/null || true)"
TLS_CERT_CRON="$(az containerapp job list -g "$RG_NAME" --query "[?starts_with(name, 'caj-cert-')].properties.configuration.scheduleTriggerConfig.cronExpression | [0]" -o tsv 2>/dev/null || true)"

SWA_NAME="$(az staticwebapp list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
SWA_HOST="$(az staticwebapp list -g "$RG_NAME" --query '[0].defaultHostname' -o tsv 2>/dev/null || true)"
SWA_SKU="$(az staticwebapp list -g "$RG_NAME" --query '[0].sku.name' -o tsv 2>/dev/null || true)"
SWA_TOKEN=""
if [[ -n "$SWA_NAME" ]]; then
  SWA_TOKEN="$(az staticwebapp secrets list -n "$SWA_NAME" -g "$RG_NAME" --query 'properties.apiKey' -o tsv 2>/dev/null || true)"
fi

ACR_NAME="$(az acr list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
ACR_SKU="$(az acr list -g "$RG_NAME" --query '[0].sku.name' -o tsv 2>/dev/null || true)"
ACR_SERVER=""
ACR_USER=""
ACR_PASS=""
if [[ -n "$ACR_NAME" ]]; then
  ACR_SERVER="$(az acr show -n "$ACR_NAME" -g "$RG_NAME" --query 'loginServer' -o tsv 2>/dev/null || true)"
  ACR_USER="$(az acr credential show -n "$ACR_NAME" -g "$RG_NAME" --query 'username' -o tsv 2>/dev/null || true)"
  ACR_PASS="$(az acr credential show -n "$ACR_NAME" -g "$RG_NAME" --query 'passwords[0].value' -o tsv 2>/dev/null || true)"
fi

PG_NAME="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
PG_HOST="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].fullyQualifiedDomainName' -o tsv 2>/dev/null || true)"
PG_SKU="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].sku.name' -o tsv 2>/dev/null || true)"
PG_TIER="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].sku.tier' -o tsv 2>/dev/null || true)"
PG_STORAGE="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].storage.storageSizeGb' -o tsv 2>/dev/null || true)"
PG_HA="$(az postgres flexible-server list -g "$RG_NAME" --query '[0].highAvailability.mode' -o tsv 2>/dev/null || true)"

REDIS_NAME="$(az redisenterprise list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
REDIS_HOST=""
REDIS_PORT="10000"
REDIS_SKU=""
REDIS_KEY=""
if [[ -n "$REDIS_NAME" ]]; then
  REDIS_HOST="$(az redisenterprise show -n "$REDIS_NAME" -g "$RG_NAME" --query 'hostName' -o tsv 2>/dev/null || true)"
  REDIS_PORT="$(az redisenterprise database show --cluster-name "$REDIS_NAME" -g "$RG_NAME" --database-name default --query 'port' -o tsv 2>/dev/null || echo '10000')"
  REDIS_SKU="$(az redisenterprise show -n "$REDIS_NAME" -g "$RG_NAME" --query 'sku.name' -o tsv 2>/dev/null || true)"
  REDIS_KEY="$(az redisenterprise database list-keys --cluster-name "$REDIS_NAME" -g "$RG_NAME" --database-name default --query 'primaryKey' -o tsv 2>/dev/null || true)"
fi

ST_NAME="$(az storage account list -g "$RG_NAME" --query "[? !starts_with(name, 'stacme')].name | [0]" -o tsv 2>/dev/null || true)"
ST_SKU="$(az storage account list -g "$RG_NAME" --query "[? !starts_with(name, 'stacme')].sku.name | [0]" -o tsv 2>/dev/null || true)"
ST_KEY=""
ST_CONN=""
ST_BLOB_URL=""
if [[ -n "$ST_NAME" ]]; then
  ST_KEY="$(az storage account keys list -n "$ST_NAME" -g "$RG_NAME" --query '[0].value' -o tsv 2>/dev/null || true)"
  ST_CONN="$(az storage account show-connection-string -n "$ST_NAME" -g "$RG_NAME" --query 'connectionString' -o tsv 2>/dev/null || true)"
  ST_BLOB_URL="$(az storage account show -n "$ST_NAME" -g "$RG_NAME" --query 'primaryEndpoints.blob' -o tsv 2>/dev/null || true)"
fi

KV_NAME="$(az keyvault list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
KV_URI="$(az keyvault list -g "$RG_NAME" --query '[0].properties.vaultUri' -o tsv 2>/dev/null || true)"
ALERT_AG="$(az monitor action-group list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"

# Determine effective SWA status from actual deployed resource (fallback to param)
if [[ -n "$SWA_NAME" ]]; then
  SWA_ENABLED="true"
else
  SWA_ENABLED="false"
fi

CONTAINER_PATHS_CSV="$(parse_container_paths | paste -sd ', ' - || true)"
CONTAINER_PATHS_CSV="${CONTAINER_PATHS_CSV:-/api/*, /app/*}"

mkdir -p "$OUT_DIR"

OVERVIEW_FILE="${OUT_DIR}/system-overview.md"
CREDS_FILE="${OUT_DIR}/cicd-credentials.md"

if [[ "$TLS_MODE_PARAM" != "none" && -n "$CUSTOM_DOMAIN_PARAM" ]]; then
  PUBLIC_ENDPOINT="https://${CUSTOM_DOMAIN_PARAM} (IP: ${AGW_IP:-<pending>})"
else
  PUBLIC_ENDPOINT="http://${AGW_IP:-<pending>}"
fi

# =============================================================================
# 1. generated/system-overview.md（システム構成・非機密）
# =============================================================================
{
  cat <<EOF
# システム構成ドキュメント (${RG_NAME})

- **生成日時**: ${GENERATED_AT}
- **Resource Group**: \`${RG_NAME}\`
- **リージョン**: \`${LOCATION}\`
- **環境**: \`${ENV_NAME}\`
- **TLS モード**: \`${TLS_MODE_PARAM}\`（独自ドメイン: \`${CUSTOM_DOMAIN_PARAM:-<未設定>}\`）
- **Static Web Apps**: \`${SWA_ENABLED}\`（パラメータ設定: \`${ENABLE_SWA_PARAM}\`）
- **公開エンドポイント**: ${PUBLIC_ENDPOINT}

> このファイルは \`scripts/generate-docs.sh\` により自動生成されたローカル確認用ドキュメントです（\`.gitignore\` 対象）。

## システム構成図

\`\`\`text
[ユーザー]
   └─► Application Gateway (${AGW_NAME:-<none>} / ${AGW_SKU:-<none>} / IP: ${AGW_IP:-<pending>})
          └─► [VNet: ${VNET_NAME:-<none>} (${VNET_CIDR:-10.0.0.0/16})]
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    cat <<EOF
                ├─► (/* ルート)             Static Web Apps (${SWA_NAME} / Private Endpoint)
                └─► (${CONTAINER_PATHS_CSV}) Container Apps (${ACA_NAME:-<none>} / 内部限定)
EOF
  else
    cat <<EOF
                └─► (/* 全リクエスト)        Container Apps (${ACA_NAME:-<none>} / 内部限定)
EOF
  fi
  cat <<EOF
                      ├─► ACR (${ACR_NAME:-<none>} / ${ACR_SKU:-<none>})
                      ├─► Key Vault (${KV_NAME:-<none>} / Private Endpoint)
                      ├─► PostgreSQL (${PG_NAME:-<none>} / ${PG_SKU:-<none>} / Private Endpoint + 固定IP制限)
                      ├─► Redis (${REDIS_NAME:-<none>} / ${REDIS_SKU:-<none>} / Private Endpoint)
                      ├─► Blob Storage (${ST_NAME:-<none>} / ${ST_SKU:-<none>} / VNet Service Endpoint)
                      ├─► DB Backup Job (${DB_BACKUP_JOB:-<disabled>} / Cron: ${DB_BACKUP_CRON:-none} → db-backups)
                      └─► Log Analytics (${LOG_NAME:-<none>} / ${LOG_RETENTION:-<none>}日保持)
\`\`\`

## ルーティング設計

| パス | 転送先 | バックエンド |
| :--- | :--- | :--- |
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    cat <<EOF
| \`/*\`（デフォルト） | Static Web Apps（静的 Web App） | \`https://${SWA_HOST:-<pending>}\`（Private Endpoint 経由） |
| \`${CONTAINER_PATHS_CSV}\` | Container Apps (Laravel) | \`https://${ACA_FQDN:-<pending>}\`（VNet 内部 E2E TLS） |
EOF
  else
    cat <<EOF
| \`/*\`（全リクエスト） | Container Apps (Laravel) | \`https://${ACA_FQDN:-<pending>}\`（VNet 内部 E2E TLS・Basic ルーティング） |
EOF
  fi

  cat <<EOF

## デプロイ済みリソース一覧

| カテゴリ | リソース名 | SKU / スペック | エンドポイント / 備考 |
| :--- | :--- | :--- | :--- |
| Application Gateway | \`${AGW_NAME:-<none>}\` | \`${AGW_SKU:-<none>}\` | \`${PUBLIC_ENDPOINT}\` |
| Container Apps | \`${ACA_NAME:-<none>}\` | \`${ACA_CPU:-?} vCPU / ${ACA_MEM:-?} / ${ACA_MIN:-?}-${ACA_MAX:-?} replicas\` | \`${ACA_FQDN:-<pending>}\`（内部限定） |
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    echo "| Static Web Apps | \`${SWA_NAME}\` | \`${SWA_SKU:-Standard}\` | \`https://${SWA_HOST:-<pending>}\`（公開遮断） |"
  else
    echo "| Static Web Apps | *(無効)* | - | \`enableStaticWebApp = false\` |"
  fi
  cat <<EOF
| Container Registry | \`${ACR_NAME:-<none>}\` | \`${ACR_SKU:-<none>}\` | \`${ACR_SERVER:-<pending>}\` |
| PostgreSQL | \`${PG_NAME:-<none>}\` | \`${PG_SKU:-<none>} (${PG_TIER:-<none>}) / ${PG_STORAGE:-?}GB / HA: ${PG_HA:-<none>}\` | \`${PG_HOST:-<pending>}\`（DB: \`appdb\`） |
| Redis | \`${REDIS_NAME:-<none>}\` | \`${REDIS_SKU:-<none>}\` | \`${REDIS_HOST:-<pending>}:${REDIS_PORT}\`（TLS） |
| Blob Storage | \`${ST_NAME:-<none>}\` | \`${ST_SKU:-<none>}\` | \`${ST_BLOB_URL:-<pending>}\`（コンテナ: \`uploads\`, \`db-backups\`） |
| DB Backup Job | \`${DB_BACKUP_JOB:-<disabled>}\` | Cron \`${DB_BACKUP_CRON:-none}\` | \`az containerapp job start -n ${DB_BACKUP_JOB:-<job>} -g ${RG_NAME}\` |
| TLS Cert Job | \`${TLS_CERT_JOB:-<disabled>}\` | Cron \`${TLS_CERT_CRON:-none}\` | \`az containerapp job start -n ${TLS_CERT_JOB:-<job>} -g ${RG_NAME}\` |
| Key Vault | \`${KV_NAME:-<none>}\` | \`Standard (RBAC)\` | \`${KV_URI:-<pending>}\` |
| Managed Identity | \`${ID_NAME:-<none>}\` | User-Assigned | Client ID: \`${ID_CLIENT_ID:-<none>}\` |
| Log Analytics | \`${LOG_NAME:-<none>}\` | \`PerGB2018 / ${LOG_RETENTION:-?}日\` | アプリ＆AppGW ログ集約 |
| Azure Monitor アラート | \`${ALERT_AG:-<disabled>}\` | Metric + Resource Health | 異常時のメール通知（Action Group） |
| VNet / Private Endpoints | \`${VNET_NAME:-<none>}\` | \`${VNET_CIDR:-10.0.0.0/16}\` | PE: \`${PE_LIST:-<none>}\` |

## CI/CD 向け非機密変数一覧

機密値（パスワード・トークン等）は \`generated/cicd-credentials.md\` を参照してください。

| 変数名 | 値 | 用途 |
| :--- | :--- | :--- |
| \`AZURE_RESOURCE_GROUP\` | \`${RG_NAME}\` | デプロイ先 Resource Group |
| \`AZURE_LOCATION\` | \`${LOCATION}\` | リージョン |
| \`ACR_LOGIN_SERVER\` | \`${ACR_SERVER:-<pending>}\` | Docker イメージの Push / Pull 先 |
| \`CONTAINER_APP_NAME\` | \`${ACA_NAME:-<none>}\` | Container Apps 更新対象 |
| \`APP_GATEWAY_PUBLIC_IP\` | \`${AGW_IP:-<pending>}\` | 動作確認・DNS A レコード設定先 |
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    echo "| \`STATIC_WEB_APP_NAME\` | \`${SWA_NAME}\` | Static Web Apps デプロイ対象 |"
  fi
  cat <<EOF

## デプロイ手順（CI/CD 共通）

### 1. Laravel コンテナのビルド＆デプロイ
\`\`\`bash
docker build -t ${ACR_SERVER:-<ACR_LOGIN_SERVER>}/laravel-app:\${IMAGE_TAG} .
docker push ${ACR_SERVER:-<ACR_LOGIN_SERVER>}/laravel-app:\${IMAGE_TAG}
az containerapp update \\
  --name ${ACA_NAME:-<CONTAINER_APP_NAME>} \\
  --resource-group ${RG_NAME} \\
  --image ${ACR_SERVER:-<ACR_LOGIN_SERVER>}/laravel-app:\${IMAGE_TAG}
\`\`\`
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    cat <<EOF

### 2. 静的 Web App (Static Web Apps) のデプロイ
\`\`\`bash
npx @azure/static-web-apps-cli deploy ./build \\
  --deployment-token "\${SWA_DEPLOYMENT_TOKEN}" \\
  --env production
\`\`\`
EOF
  fi
} > "$OVERVIEW_FILE"

# =============================================================================
# 2. generated/cicd-credentials.md（CI/CD 接続情報・機密あり・chmod 600）
# =============================================================================
umask 077
{
  cat <<EOF
# CI/CD 接続情報・シークレット一覧 (${RG_NAME})

- **生成日時**: ${GENERATED_AT}
- **注意**: このファイルにはパスワード・アクセスキー・デプロイトークンが含まれます。**Git にコミットせず**、ローカル確認および CI/CD の Secrets 登録のみに使用してください（\`.gitignore\` 対象・パーミッション \`600\`）。

## Azure アカウント情報

| 項目 | 値 |
| :--- | :--- |
| \`AZURE_SUBSCRIPTION_ID\` | \`${SUBSCRIPTION_ID:-<unknown>}\` |
| \`AZURE_SUBSCRIPTION_NAME\` | \`${SUBSCRIPTION_NAME:-<unknown>}\` |
| \`AZURE_TENANT_ID\` | \`${TENANT_ID:-<unknown>}\` |
| \`AZURE_RESOURCE_GROUP\` | \`${RG_NAME}\` |

## CI/CD Secrets 登録用一覧

| Secret 名 | 値 | 用途 |
| :--- | :--- | :--- |
| \`ACR_LOGIN_SERVER\` | \`${ACR_SERVER:-<pending>}\` | Docker レジストリホスト |
| \`ACR_USERNAME\` | \`${ACR_USER:-<pending>}\` | \`docker login\` ユーザー名 |
| \`ACR_PASSWORD\` | \`${ACR_PASS:-<pending>}\` | \`docker login\` パスワード |
EOF
  if [[ "$SWA_ENABLED" == "true" ]]; then
    echo "| \`SWA_DEPLOYMENT_TOKEN\` | \`${SWA_TOKEN:-<pending>}\` | Static Web Apps デプロイトークン |"
  fi
  cat <<EOF

## Docker ログイン＆プッシュ（そのまま実行可能）

\`\`\`bash
docker login ${ACR_SERVER:-<pending>} -u ${ACR_USER:-<pending>} -p '${ACR_PASS:-<pending>}'
docker build -t ${ACR_SERVER:-<pending>}/laravel-app:latest .
docker push ${ACR_SERVER:-<pending>}/laravel-app:latest
az containerapp update -n ${ACA_NAME:-<none>} -g ${RG_NAME} --image ${ACR_SERVER:-<pending>}/laravel-app:latest
\`\`\`

## Laravel \`.env\` 接続情報

※ Container Apps 本体へは Key Vault 経由で自動注入済みです。ローカル確認や移行作業時に参照してください。

\`\`\`dotenv
APP_ENV=${ENV_NAME}
APP_URL=${CUSTOM_DOMAIN_PARAM:+https://${CUSTOM_DOMAIN_PARAM}}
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
\`\`\`
EOF
} > "$CREDS_FILE"
chmod 600 "$CREDS_FILE"

echo ""
echo "Documents generated (gitignored, local only):"
echo "  - ${OVERVIEW_FILE}"
echo "  - ${CREDS_FILE} (chmod 600)"
