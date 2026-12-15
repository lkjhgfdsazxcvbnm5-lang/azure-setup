// =============================================================================
// db-backup-job.bicep — PostgreSQL 定期バックアップ用 Container Apps Job
// =============================================================================
// 【このファイルで作るもの】
//   同じ Container Apps 環境（snet-aca）内にスケジュール実行型のジョブを作成し、
//   毎日 pg_dump で DB を圧縮ダンプして Blob Storage（db-backups コンテナ）の指定アクセス層（既定: Cold）へ直接保存します。
//
// 【ポイント】
//   ・snet-aca 内で動作するため PostgreSQL（Private Endpoint）および
//     Blob Storage（VNet Service Endpoint）の双方へ閉域で接続できます
//   ・DB パスワードは Key Vault 参照（SecretRef）、Blob へのアップロードは
//     User-Assigned Managed Identity の Entra ID トークンを使うためキー管理が不要です
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/jobs
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/managed-identity
// =============================================================================

@description('Container Apps Job の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Container Apps Job に付与するタグ。')
param tags object

@description('ジョブを配置する既存の Container Apps 環境のリソース ID。')
param managedEnvironmentId string

@description('ユーザー割り当てマネージド ID のリソース ID。')
param managedIdentityId string

@description('ユーザー割り当てマネージド ID のクライアント ID。')
param managedIdentityClientId string

@description('ACR のログインサーバーホスト名。')
param acrLoginServer string

@description('バックアップ実行に利用するコンテナイメージ。')
param containerImage string = 'postgres:16-alpine'

@description('バックアップを実行する Cron スケジュール式（UTC。例: 0 18 * * * = 日本時間 03:00）。')
param cronExpression string = '0 18 * * *'

@description('ジョブ実行コンテナ 1 回あたりの CPU コア数。')
param cpu string = '0.5'

@description('ジョブ実行コンテナ 1 回あたりのメモリ容量。')
param memory string = '1Gi'

@description('ジョブ 1 回あたりのタイムアウト秒数。')
@minValue(1)
param replicaTimeout int = 1800

@description('失敗時のリトライ回数上限。')
@minValue(0)
param replicaRetryLimit int = 1

@description('バックアップ対象の PostgreSQL サーバー FQDN。')
param postgresHost string

@description('バックアップ対象の PostgreSQL データベース名。')
param postgresDatabase string

@description('PostgreSQL 管理者ログイン名。')
param postgresAdminLogin string

@description('DB パスワードを参照する Key Vault シークレット URI。')
param dbPasswordSecretUri string

@description('アップロード先の Blob Storage エンドポイント URL。')
param blobEndpoint string

@description('バックアップ保存先の Blob コンテナー名。')
param backupContainerName string = 'db-backups'

@description('アップロード時に Blob へ設定するアクセス層（Hot / Cool / Cold）。')
@allowed([
  'Hot'
  'Cool'
  'Cold'
])
param blobAccessTier string = 'Cold'

var jobName = take('caj-dbbackup-${namePrefix}-${environmentName}', 32)

// Bicep の複数行生文字列（'''...'''）を使うことで $ や ${...} をシェル変数としてそのまま渡す
var backupScript = '''
set -euo pipefail
command -v curl >/dev/null 2>&1 || apk add --no-cache curl >/dev/null
TIMESTAMP="$(date -u +%Y%m%dT%H%M%SZ)"
FILE_NAME="${PGDATABASE}-${TIMESTAMP}.sql.gz"
DUMP_PATH="/tmp/${FILE_NAME}"
echo "[db-backup] Starting pg_dump for ${PGDATABASE} on ${PGHOST}..."
pg_dump --no-owner --no-acl | gzip -9 > "${DUMP_PATH}"
echo "[db-backup] Dump created: ${FILE_NAME} ($(wc -c < "${DUMP_PATH}") bytes)"
TOKEN="$(curl -fsS -G "${IDENTITY_ENDPOINT}" \
  --data-urlencode "resource=https://storage.azure.com/" \
  --data-urlencode "api-version=2019-08-01" \
  --data-urlencode "client_id=${AZURE_CLIENT_ID}" \
  -H "X-IDENTITY-HEADER: ${IDENTITY_HEADER}" \
  | sed -n 's/.*"access_token":"\([^"]*\)".*/\1/p')"
if [ -z "${TOKEN}" ]; then
  echo "[db-backup] Failed to acquire Managed Identity token" >&2
  exit 1
fi
UPLOAD_URL="${AZURE_STORAGE_URL%/}/${AZURE_BACKUP_CONTAINER}/${FILE_NAME}"
echo "[db-backup] Uploading to ${UPLOAD_URL} (tier=${AZURE_BLOB_ACCESS_TIER})..."
curl --fail-with-body -sS -X PUT "${UPLOAD_URL}" \
  -H "Authorization: Bearer ${TOKEN}" \
  -H "x-ms-version: 2023-11-03" \
  -H "x-ms-date: $(LC_ALL=C date -u '+%a, %d %b %Y %H:%M:%S GMT')" \
  -H "x-ms-blob-type: BlockBlob" \
  -H "x-ms-access-tier: ${AZURE_BLOB_ACCESS_TIER}" \
  -H "Content-Type: application/gzip" \
  --upload-file "${DUMP_PATH}"
rm -f "${DUMP_PATH}"
echo "[db-backup] Completed successfully: ${FILE_NAME}"
'''

resource dbBackupJob 'Microsoft.App/jobs@2025-01-01' = {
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
      replicaTimeout: replicaTimeout
      replicaRetryLimit: replicaRetryLimit
      scheduleTriggerConfig: {
        cronExpression: cronExpression
        parallelism: 1
        replicaCompletionCount: 1
      }
      registries: [
        {
          server: acrLoginServer
          identity: managedIdentityId
        }
      ]
      secrets: [
        {
          name: 'db-password'
          keyVaultUrl: dbPasswordSecretUri
          identity: managedIdentityId
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'db-backup'
          image: containerImage
          command: [
            '/bin/bash'
            '-lc'
          ]
          args: [
            backupScript
          ]
          resources: {
            cpu: json(cpu)
            memory: memory
          }
          env: [
            {
              name: 'PGHOST'
              value: postgresHost
            }
            {
              name: 'PGPORT'
              value: '5432'
            }
            {
              name: 'PGDATABASE'
              value: postgresDatabase
            }
            {
              name: 'PGUSER'
              value: postgresAdminLogin
            }
            {
              name: 'PGPASSWORD'
              secretRef: 'db-password'
            }
            {
              name: 'PGSSLMODE'
              value: 'require'
            }
            {
              name: 'AZURE_CLIENT_ID'
              value: managedIdentityClientId
            }
            {
              name: 'AZURE_STORAGE_URL'
              value: blobEndpoint
            }
            {
              name: 'AZURE_BACKUP_CONTAINER'
              value: backupContainerName
            }
            {
              name: 'AZURE_BLOB_ACCESS_TIER'
              value: blobAccessTier
            }
          ]
        }
      ]
    }
  }
}

output id string = dbBackupJob.id
output name string = dbBackupJob.name
