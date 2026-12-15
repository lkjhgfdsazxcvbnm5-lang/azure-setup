// =============================================================================
// tls-cert-job.bicep — Let's Encrypt HTTP-01 自動証明書取得・更新セット
// =============================================================================
// 【このファイルで作るもの】（tlsMode = 'auto' のときだけ作成）
//   1. ACME HTTP-01 チャレンジ専用の極小 Storage Account（acme-challenge コンテナ）
//      ※ メインの Blob Storage（uploads / db-backups）の閉域設定を緩めないため専用分離
//   2. 定期実行の Container Apps Job（caj-cert-...）
//      Let's Encrypt（certbot）で証明書を取得・更新し、Managed Identity 経由で
//      Key Vault へ自動インポートします（AppGW は自動で新証明書へ切り替えます）。
//
// 【前提条件】
//   ・相手先 DNS に A レコード（AppGW の固定 IP）が設定されていること
//   ・有効期限が 30 日以上残っている正規証明書がある場合は自動スキップ（レート制限対策）
//   ・自己署名ダミー証明書や期限残り 30 日未満の場合は自動で新規発行・更新を実行
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/key-vault-certs
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/jobs
// =============================================================================

@description('リソースの配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('関連リソースに付与するタグ。')
param tags object

@description('ジョブを配置する既存の Container Apps 環境のリソース ID。')
param managedEnvironmentId string

@description('ユーザー割り当てマネージド ID のリソース ID。')
param managedIdentityId string

@description('ユーザー割り当てマネージド ID のプリンシパル ID（ACME ストレージ権限付与用）。')
param managedIdentityPrincipalId string

@description('ユーザー割り当てマネージド ID のクライアント ID。')
param managedIdentityClientId string

@description('証明書を発行・更新する対象ドメイン名（例: app.example.com）。')
param customDomain string

@description('Let\'s Encrypt 登録・期限通知用のメールアドレス。')
param acmeEmail string

@description('Let\'s Encrypt ステージング環境（テスト用）を使用するかどうか。')
param acmeUseStaging bool = false

@description('証明書の保存先となる Key Vault の URI（例: https://kv-xxx.vault.azure.net/）。')
param keyVaultUri string

@description('Key Vault 上の証明書名（AppGW の参照先と一致させる）。')
param tlsCertificateName string = 'appgw-tls-cert'

@description('証明書更新チェックを実行する Cron スケジュール式（UTC。例: 0 19 * * 0 = 毎週日曜 JST 04:00）。')
param cronExpression string = '0 19 * * 0'

@description('証明書更新ジョブで使用するコンテナイメージ。')
param containerImage string = 'certbot/certbot:latest'

var acmeStorageName = take('stacme${toLower(namePrefix)}${uniqueString(resourceGroup().id)}', 24)
var acmeContainerName = 'acme-challenge'
var jobName = take('caj-cert-${namePrefix}-${environmentName}', 32)
var keyVaultResourceUrl = 'https://${substring(environment().suffixes.keyvaultDns, 1)}'

// Azure 組み込みロール「Storage Blob Data Contributor」（ACME チャレンジ用トークンの PUT / DELETE のみ）
var blobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// -----------------------------------------------------------------------------
// 1. ACME HTTP-01 チャレンジ専用の極小 Storage Account
//    検証時の数秒間だけランダムなチャレンジトークンを配置し、完了後すぐ削除する
// -----------------------------------------------------------------------------
resource acmeStorageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' = {
  name: acmeStorageName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    // 一時的な検証トークンのみ保管するため最安の Standard_LRS を使用
    name: 'Standard_LRS'
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'
    supportsHttpsTrafficOnly: true
    allowBlobPublicAccess: true
    publicNetworkAccess: 'Enabled'
  }
}

resource acmeBlobService 'Microsoft.Storage/storageAccounts/blobServices@2025-01-01' = {
  parent: acmeStorageAccount
  name: 'default'
}

resource acmeContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: acmeBlobService
  name: acmeContainerName
  properties: {
    // AppGW 経由で Let's Encrypt 検証サーバーがトークンを GET できるよう Blob 単位で公開（一覧表示は不可）
    publicAccess: 'Blob'
  }
}

// Container Apps Job の Managed Identity へこの専用ストレージのみの書き込み権限を付与
resource acmeBlobRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(acmeStorageAccount.id, managedIdentityPrincipalId, blobDataContributorRoleId)
  scope: acmeStorageAccount
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributorRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// -----------------------------------------------------------------------------
// 2. Let's Encrypt 証明書自動取得・更新用 Container Apps Job
// -----------------------------------------------------------------------------
var certRenewScript = '''
set -eu

if [ -z "${CUSTOM_DOMAIN:-}" ] || [ -z "${ACME_EMAIL:-}" ]; then
  echo "[tls-cert] Error: CUSTOM_DOMAIN and ACME_EMAIL must be set." >&2
  exit 1
fi

command -v curl >/dev/null 2>&1 || apk add --no-cache curl >/dev/null

get_token() {
  RESOURCE="$1"
  curl -fsS -G "${IDENTITY_ENDPOINT}" \
    --data-urlencode "resource=${RESOURCE}" \
    --data-urlencode "api-version=2019-08-01" \
    --data-urlencode "client_id=${AZURE_CLIENT_ID}" \
    -H "X-IDENTITY-HEADER: ${IDENTITY_HEADER}" \
    | python3 -c "import sys, json; print(json.load(sys.stdin)['access_token'])"
}

KV_TOKEN="$(get_token "${KEY_VAULT_RESOURCE}")"
CERT_URL="${KEY_VAULT_URI%/}/certificates/${TLS_CERT_NAME}?api-version=7.4"

# Key Vault 上の既存証明書を確認（正規証明書で残日数が 30 日以上あればスキップ）
HTTP_CODE="$(curl -sS -o /tmp/kv_cert.json -w '%{http_code}' -H "Authorization: Bearer ${KV_TOKEN}" "${CERT_URL}")"
if [ "${HTTP_CODE}" = "200" ]; then
  NEED_RENEW="$(python3 - <<'PY'
import base64, json, os, subprocess, time

with open('/tmp/kv_cert.json') as f:
    data = json.load(f)

exp = data.get('attributes', {}).get('exp', 0)
remaining_days = (exp - time.time()) / 86400.0
cer_b64 = data.get('cer', '')
is_self_signed = False
if cer_b64:
    der = base64.b64decode(cer_b64)
    p = subprocess.run(['openssl', 'x509', '-inform', 'DER', '-noout', '-issuer', '-subject'],
                       input=der, capture_output=True, check=True)
    lines = [l.strip() for l in p.stdout.decode().splitlines()]
    issuer = next((l.split('=', 1)[1].strip() for l in lines if l.startswith('issuer=')), '')
    subject = next((l.split('=', 1)[1].strip() for l in lines if l.startswith('subject=')), '')
    if issuer and subject and issuer == subject:
        is_self_signed = True

if is_self_signed:
    print('yes:self-signed')
elif remaining_days < 30:
    print(f'yes:expiring({remaining_days:.1f}d)')
else:
    print(f'no:{remaining_days:.1f}d')
PY
)"
  case "${NEED_RENEW}" in
    no:*)
      echo "[tls-cert] Certificate '${TLS_CERT_NAME}' is valid (${NEED_RENEW#no:} remaining). Skipping renewal."
      exit 0
      ;;
    yes:*)
      echo "[tls-cert] Renewal required (${NEED_RENEW#yes:}). Proceeding with Let's Encrypt HTTP-01..."
      ;;
  esac
else
  echo "[tls-cert] No existing certificate found (HTTP ${HTTP_CODE}). Issuing new certificate..."
fi

# HTTP-01 認証用フック（Blob Storage へチャレンジトークンを配置）
cat <<'HOOK' > /tmp/acme-auth.sh
#!/bin/sh
set -eu
TOKEN="$(curl -fsS -G "${IDENTITY_ENDPOINT}" \
  --data-urlencode "resource=https://storage.azure.com/" \
  --data-urlencode "api-version=2019-08-01" \
  --data-urlencode "client_id=${AZURE_CLIENT_ID}" \
  -H "X-IDENTITY-HEADER: ${IDENTITY_HEADER}" \
  | python3 -c "import sys, json; print(json.load(sys.stdin)['access_token'])")"
UPLOAD_URL="${ACME_STORAGE_URL%/}/${ACME_CONTAINER_NAME}/${CERTBOT_TOKEN}"
curl --fail-with-body -sS -X PUT "${UPLOAD_URL}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "x-ms-version: 2023-11-03" \
  -H "x-ms-date: $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')" \
  -H "x-ms-blob-type: BlockBlob" \
  -H "Content-Type: text/plain" \
  --data-binary "${CERTBOT_VALIDATION}"
HOOK

# 認証完了後のクリーンアップフック（トークンを即削除）
cat <<'HOOK' > /tmp/acme-cleanup.sh
#!/bin/sh
set -eu
TOKEN="$(curl -fsS -G "${IDENTITY_ENDPOINT}" \
  --data-urlencode "resource=https://storage.azure.com/" \
  --data-urlencode "api-version=2019-08-01" \
  --data-urlencode "client_id=${AZURE_CLIENT_ID}" \
  -H "X-IDENTITY-HEADER: ${IDENTITY_HEADER}" \
  | python3 -c "import sys, json; print(json.load(sys.stdin)['access_token'])")"
DELETE_URL="${ACME_STORAGE_URL%/}/${ACME_CONTAINER_NAME}/${CERTBOT_TOKEN}"
curl -sS -X DELETE "${DELETE_URL}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "x-ms-version: 2023-11-03" \
  -H "x-ms-date: $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')" || true
HOOK

chmod +x /tmp/acme-auth.sh /tmp/acme-cleanup.sh

STAGING_FLAG=""
if [ "${ACME_USE_STAGING:-false}" = "true" ]; then
  STAGING_FLAG="--staging"
  echo "[tls-cert] Using Let's Encrypt STAGING environment."
fi

echo "[tls-cert] Requesting certificate for ${CUSTOM_DOMAIN}..."
certbot certonly \
  --manual \
  --preferred-challenges http \
  --manual-auth-hook /tmp/acme-auth.sh \
  --manual-cleanup-hook /tmp/acme-cleanup.sh \
  --non-interactive \
  --agree-tos \
  --email "${ACME_EMAIL}" \
  -d "${CUSTOM_DOMAIN}" \
  ${STAGING_FLAG}

CERT_DIR="/etc/letsencrypt/live/${CUSTOM_DOMAIN}"
openssl pkcs12 -export \
  -out /tmp/cert.pfx \
  -inkey "${CERT_DIR}/privkey.pem" \
  -in "${CERT_DIR}/fullchain.pem" \
  -passout pass:

python3 - <<'PY' > /tmp/import_payload.json
import base64, json
with open('/tmp/cert.pfx', 'rb') as f:
    b64 = base64.b64encode(f.read()).decode('ascii')
print(json.dumps({
    'value': b64,
    'policy': {
        'contentType': 'application/x-pkcs12'
    }
}))
PY

KV_TOKEN="$(get_token "${KEY_VAULT_RESOURCE}")"
IMPORT_URL="${KEY_VAULT_URI%/}/certificates/${TLS_CERT_NAME}/import?api-version=7.4"
echo "[tls-cert] Importing renewed certificate into Key Vault (${TLS_CERT_NAME})..."
curl --fail-with-body -sS -X POST "${IMPORT_URL}" \
  -H "Authorization: Bearer ${KV_TOKEN}" \
  -H "Content-Type: application/json" \
  --data-binary @/tmp/import_payload.json > /dev/null

rm -f /tmp/cert.pfx /tmp/import_payload.json /tmp/kv_cert.json
echo "[tls-cert] Certificate '${TLS_CERT_NAME}' imported successfully."
'''

resource tlsCertJob 'Microsoft.App/jobs@2025-01-01' = {
  name: jobName
  location: location
  tags: tags
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${managedIdentityId}': {}
    }
  }
  properties: {
    environmentId: managedEnvironmentId
    configuration: {
      triggerType: 'Schedule'
      replicaTimeout: 600
      replicaRetryLimit: 1
      scheduleTriggerConfig: {
        cronExpression: cronExpression
        parallelism: 1
        replicaCompletionCount: 1
      }
    }
    template: {
      containers: [
        {
          name: 'tls-cert-renew'
          image: containerImage
          command: [
            '/bin/sh'
            '-c'
          ]
          args: [
            certRenewScript
          ]
          resources: {
            cpu: json('0.25')
            memory: '0.5Gi'
          }
          env: [
            {
              name: 'CUSTOM_DOMAIN'
              value: customDomain
            }
            {
              name: 'ACME_EMAIL'
              value: acmeEmail
            }
            {
              name: 'ACME_USE_STAGING'
              value: string(acmeUseStaging)
            }
            {
              name: 'KEY_VAULT_URI'
              value: keyVaultUri
            }
            {
              name: 'KEY_VAULT_RESOURCE'
              value: keyVaultResourceUrl
            }
            {
              name: 'TLS_CERT_NAME'
              value: tlsCertificateName
            }
            {
              name: 'AZURE_CLIENT_ID'
              value: managedIdentityClientId
            }
            {
              name: 'ACME_STORAGE_URL'
              value: acmeStorageAccount.properties.primaryEndpoints.blob
            }
            {
              name: 'ACME_CONTAINER_NAME'
              value: acmeContainerName
            }
          ]
        }
      ]
    }
  }
  dependsOn: [
    acmeBlobRoleAssignment
  ]
}

output jobId string = tlsCertJob.id
output jobName string = tlsCertJob.name
output acmeStorageAccountName string = acmeStorageAccount.name
// AppGW のバックエンドプールへ渡すホスト名（例: stacmeazsetupxxxx.blob.core.windows.net）
output acmeStorageBlobHost string = replace(replace(acmeStorageAccount.properties.primaryEndpoints.blob, 'https://', ''), '/', '')
