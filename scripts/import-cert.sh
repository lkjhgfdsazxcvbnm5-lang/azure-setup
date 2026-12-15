#!/usr/bin/env bash
set -euo pipefail

# =============================================================================
# import-cert.sh — Key Vault への TLS 証明書登録スクリプト（manual / auto 共通）
# =============================================================================
# 使い方:
#   1. 手動証明書（tlsMode = 'manual'）の登録・更新:
#      bash scripts/import-cert.sh /path/to/cert.pfx [pfx-password]
#
#   2. 自動更新（tlsMode = 'auto'）の初回ブートストラップ用ダミー自己署名証明書:
#      bash scripts/import-cert.sh --self-signed app.example.com
#
# 補足:
#   ・Key Vault が閉域（publicNetworkAccess=Disabled または defaultAction=Deny）の場合、
#     実行中だけ現在のパブリック IP を一時許可し、完了後（異常終了時含む）に自動復元します。
#   ・実行ユーザーに Key Vault への「Key Vault Certificates Officer」ロールが必要です。
# =============================================================================

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
if [[ -f "${ROOT_DIR}/infra/main.local.bicepparam" ]]; then
  PARAM_FILE="${ROOT_DIR}/infra/main.local.bicepparam"
else
  PARAM_FILE="${ROOT_DIR}/infra/main.bicepparam"
fi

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

usage() {
  cat <<EOF
Usage:
  bash scripts/import-cert.sh <pfx-file> [pfx-password]
  bash scripts/import-cert.sh --self-signed <domain>

Environment overrides (optional):
  NAME_PREFIX   (default: from infra/main.bicepparam)
  ENV_NAME      (default: from infra/main.bicepparam)
  CERT_NAME     (default: from infra/main.bicepparam tlsCertificateName)
EOF
  exit 1
}

if [[ $# -lt 1 ]]; then
  usage
fi

MODE="pfx"
PFX_FILE=""
PFX_PASSWORD=""
SELF_SIGNED_DOMAIN=""

if [[ "$1" == "--self-signed" ]]; then
  if [[ $# -lt 2 || -z "$2" ]]; then
    usage
  fi
  MODE="self-signed"
  SELF_SIGNED_DOMAIN="$2"
else
  PFX_FILE="$1"
  PFX_PASSWORD="${2:-}"
  if [[ ! -f "$PFX_FILE" ]]; then
    echo "Error: PFX ファイルが見つかりません: ${PFX_FILE}" >&2
    exit 1
  fi
fi

if ! az account show >/dev/null 2>&1; then
  echo "Error: Azure CLI にログインしていません。先に 'az login' を実行してください。" >&2
  exit 1
fi

NAME_PREFIX="${NAME_PREFIX:-$(parse_param_string namePrefix azsetup)}"
ENV_NAME="${ENV_NAME:-$(parse_param_string environmentName prod)}"
CERT_NAME="${CERT_NAME:-$(parse_param_string tlsCertificateName appgw-tls-cert)}"
RG_NAME="rg-${NAME_PREFIX}-${ENV_NAME}"

KV_NAME="$(az keyvault list -g "$RG_NAME" --query '[0].name' -o tsv 2>/dev/null || true)"
if [[ -z "$KV_NAME" ]]; then
  echo "Error: Resource Group '${RG_NAME}' に Key Vault が見つかりません。先に tlsMode='none' で初回デプロイしてください。" >&2
  exit 1
fi

echo "Target Key Vault : ${KV_NAME} (RG: ${RG_NAME})"
echo "Certificate Name : ${CERT_NAME}"

# Key Vault のネットワーク設定を一時的に操作者 IP 許可へ変更し、終了時に必ず元へ戻す
ORIG_PUBLIC_ACCESS="$(az keyvault show -n "$KV_NAME" -g "$RG_NAME" --query 'properties.publicNetworkAccess' -o tsv)"
ADDED_IP=""
TMP_DIR=""

cleanup() {
  if [[ -n "$TMP_DIR" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
  if [[ -n "$ADDED_IP" ]]; then
    echo "Removing temporary Key Vault firewall rule (${ADDED_IP})..."
    az keyvault network-rule remove -n "$KV_NAME" -g "$RG_NAME" --ip-address "${ADDED_IP}/32" >/dev/null 2>&1 || true
  fi
  if [[ "$ORIG_PUBLIC_ACCESS" == "Disabled" ]]; then
    echo "Restoring Key Vault publicNetworkAccess to Disabled..."
    az keyvault update -n "$KV_NAME" -g "$RG_NAME" --public-network-access Disabled >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

MY_IP="$(curl -fsS https://api.ipify.org 2>/dev/null || true)"
if [[ -n "$MY_IP" ]]; then
  if [[ "$ORIG_PUBLIC_ACCESS" == "Disabled" ]]; then
    echo "Temporarily enabling Key Vault publicNetworkAccess for certificate import..."
    az keyvault update -n "$KV_NAME" -g "$RG_NAME" --public-network-access Enabled >/dev/null
  fi
  echo "Temporarily allowing current IP (${MY_IP}/32) on Key Vault firewall..."
  az keyvault network-rule add -n "$KV_NAME" -g "$RG_NAME" --ip-address "${MY_IP}/32" >/dev/null
  ADDED_IP="$MY_IP"
  # Key Vault ファイアウォール反映待ち
  sleep 10
fi

if [[ "$MODE" == "self-signed" ]]; then
  TMP_DIR="$(mktemp -d)"
  echo "Generating temporary self-signed bootstrap certificate for '${SELF_SIGNED_DOMAIN}'..."
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "${TMP_DIR}/privkey.pem" \
    -out "${TMP_DIR}/cert.pem" \
    -days 7 \
    -subj "/CN=${SELF_SIGNED_DOMAIN}" >/dev/null 2>&1
  openssl pkcs12 -export \
    -out "${TMP_DIR}/bootstrap.pfx" \
    -inkey "${TMP_DIR}/privkey.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -passout pass:
  PFX_FILE="${TMP_DIR}/bootstrap.pfx"
  PFX_PASSWORD=""
fi

echo "Importing certificate '${CERT_NAME}' into Key Vault '${KV_NAME}'..."
if [[ -n "$PFX_PASSWORD" ]]; then
  az keyvault certificate import \
    --vault-name "$KV_NAME" \
    --name "$CERT_NAME" \
    --file "$PFX_FILE" \
    --password "$PFX_PASSWORD" \
    --output none
else
  az keyvault certificate import \
    --vault-name "$KV_NAME" \
    --name "$CERT_NAME" \
    --file "$PFX_FILE" \
    --output none
fi

echo ""
echo "Certificate '${CERT_NAME}' imported successfully into '${KV_NAME}'."
if [[ "$MODE" == "self-signed" ]]; then
  echo "Next steps for tlsMode = 'auto':"
  echo "  1. infra/main.bicepparam で tlsMode = 'auto', customDomain = '${SELF_SIGNED_DOMAIN}', acmeEmail = '<email>' を設定"
  echo "  2. bash scripts/deploy.sh を実行"
  echo "  3. az containerapp job start -n caj-cert-${NAME_PREFIX}-${ENV_NAME} -g ${RG_NAME} で Let's Encrypt 証明書を初回発行"
else
  echo "Next steps for tlsMode = 'manual':"
  echo "  - 初回設定時: infra/main.bicepparam で tlsMode = 'manual', customDomain = '<ドメイン>' を設定し bash scripts/deploy.sh を実行"
  echo "  - 証明書更新時: AppGW はバージョンレス URI を参照しているため、数時間以内に自動で新証明書へ切り替わります"
fi
