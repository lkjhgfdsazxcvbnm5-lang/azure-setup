// =============================================================================
// container-apps.bicep — Azure Container Apps（Apache + PHP + Laravel 実行基盤）
// =============================================================================
// @summary Docker コンテナ（Apache + PHP + Laravel）を実行する「Container Apps 環境」と
//          「Container App 本体」を VNet 内部限定・ゾーン冗長で構築し、
//          Key Vault 参照シークレットと Laravel 標準環境変数を自動注入する。
//
// @see Azure Container Apps でシークレットを管理する（Key Vault 参照）:
//      https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
// @see Azure Container Apps で環境変数を管理する:
//      https://learn.microsoft.com/ja-jp/azure/container-apps/environment-variables
// @see Azure Container Apps のコンテナー設定（ACR レジストリ連携）:
//      https://learn.microsoft.com/ja-jp/azure/container-apps/containers
//
// @note 【本番向けのポイント】
//       1. 内部限定（internal: true）
//          インターネットから直接到達できず、Application Gateway (WAF_v2) 経由の
//          containerAppPaths（/api/*, /app/* 等）のみを受け付ける。
//       2. ゾーン冗長（zoneRedundant: true）& minReplicas: 1
//          3 ゾーン分散による可用性確保＋常時 1 台待機でコールドスタート遅延を防ぐ。
//       3. パスワードレス ACR Pull & Key Vault URI 参照
//          - registries: User-Assigned Managed Identity（AcrPull 権限）でイメージ取得
//          - secrets   : Key Vault URI 参照（Managed Identity で実行時に安全取得）
//          - env       : Laravel 標準変数名（DB_* / REDIS_* / AZURE_STORAGE_*）で自動注入
//
// @note 【初回デプロイから自作イメージへの切り替え手順】
//       1) Bicep デプロイ時は仮イメージ（containerapps-helloworld）で起動成功させる
//       2) `bash scripts/show-outputs.sh` で ACR 情報を確認し、Laravel イメージを docker push
//       3) `az containerapp update` でイメージを差し替えると、最初から環境変数が揃った状態で起動する
// =============================================================================

@description('Azure region for Container Apps.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Container Apps resources.')
param tags object

@description('Delegated subnet ID for the Container Apps environment.')
param infrastructureSubnetId string

@description('Name of the existing Log Analytics workspace.')
param logAnalyticsWorkspaceName string

@description('Resource ID of the user-assigned managed identity.')
param managedIdentityId string

@description('Client ID of the user-assigned managed identity.')
param managedIdentityClientId string

@description('ACR login server hostname.')
param acrLoginServer string

@description('Container image to deploy.')
// 初回デプロイ時に ACR が空でも失敗しないよう Microsoft 公式テストイメージ（linux/amd64）を指定
// ※ Container Apps は linux/amd64（x86_64）イメージが必須（ARM64 環境でビルドする場合は --platform linux/amd64）
param containerImage string = 'mcr.microsoft.com/azuredocs/containerapps-helloworld:latest'

@description('Enable zone redundancy for the Container Apps environment.')
param zoneRedundant bool = true

@description('CPU cores allocated per container replica (e.g. "0.25", "0.5", "1.0").')
param cpu string = '0.5'

@description('Memory allocated per container replica (e.g. "0.5Gi", "1Gi", "2Gi").')
param memory string = '1Gi'

@description('Minimum number of replicas (0 allows scale-to-zero for dev, 1+ avoids cold starts).')
@minValue(0)
param minReplicas int = 1

@description('Maximum number of replicas for autoscaling.')
@minValue(1)
param maxReplicas int = 5

@description('PostgreSQL server FQDN passed as environment config.')
param postgresHost string

@description('PostgreSQL database name passed as environment config.')
param postgresDatabase string

@description('PostgreSQL administrator login name.')
param postgresAdminLogin string

@description('Key Vault secret URI for the database password.')
param dbPasswordSecretUri string

@description('Redis cache hostname passed as environment config.')
param redisHost string

@description('Redis SSL port passed as environment config.')
param redisPort int

@description('Key Vault secret URI for the Redis password.')
param redisPasswordSecretUri string

@description('Storage account name passed as environment config.')
param storageAccountName string

@description('Blob Storage endpoint URL passed as environment config.')
param blobEndpoint string

@description('Default Blob container name passed as environment config.')
param blobContainerName string

@description('Key Vault secret URI for the Storage account key.')
param storageKeySecretUri string

// ログ送信先の Log Analytics ワークスペースを参照
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-02-01' existing = {
  name: logAnalyticsWorkspaceName
}

// -----------------------------------------------------------------------------
// 1. Container Apps 環境（Managed Environment）
//    ネットワーク境界・ゾーン冗長・ログ転送先を管理する共通土台
// -----------------------------------------------------------------------------
resource managedEnvironment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: 'cae-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    // 複数可用性ゾーンへ分散配置（前提: snet-aca サブネットが /23 以上であること）
    zoneRedundant: zoneRedundant
    appLogsConfiguration: {
      // コンテナの stdout / stderr をすべて Log Analytics（ContainerAppConsoleLogs_CL）へ自動収集
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalytics.properties.customerId
        sharedKey: logAnalytics.listKeys().primarySharedKey
      }
    }
    vnetConfiguration: {
      infrastructureSubnetId: infrastructureSubnetId
      // true にすると VNet 内部ロードバランサーのみが作成され、パブリック IP を持たない
      internal: true
    }
  }
}

// -----------------------------------------------------------------------------
// 2. Container App 本体（Apache + PHP + Laravel コンテナ定義）
// -----------------------------------------------------------------------------
resource containerApp 'Microsoft.App/containerApps@2025-01-01' = {
  name: 'ca-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  // 先行作成＆RBAC 付与済みの User-Assigned Managed Identity を割り当て
  identity: {
    type: 'UserAssigned'
    userAssignedIdentities: {
      '${managedIdentityId}': {}
    }
  }
  properties: {
    managedEnvironmentId: managedEnvironment.id
    configuration: {
      ingress: {
        // 環境が internal: true のため、ここでの external: true は
        // 「VNet 内の Application Gateway からの HTTP 受信を許可する」という意味になる
        external: true
        // Apache コンテナが Listen するポート番号（Nginx 等に変える場合はここを合わせる）
        targetPort: 80
        transport: 'http'
        // VNet 内部の AppGW → Container Apps 間通信のため HTTP を許可
        allowInsecure: true
      }
      // ACR との連携：Managed Identity（AcrPull）によりパスワードレスでイメージを Pull
      registries: [
        {
          server: acrLoginServer
          identity: managedIdentityId
        }
      ]
      // Key Vault シークレット参照（@see https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets）
      // Container Apps 側に平文パスワードを持たず、起動時に Key Vault から安全に解決する
      secrets: [
        {
          name: 'db-password'
          keyVaultUrl: dbPasswordSecretUri
          identity: managedIdentityId
        }
        {
          name: 'redis-password'
          keyVaultUrl: redisPasswordSecretUri
          identity: managedIdentityId
        }
        {
          name: 'storage-key'
          keyVaultUrl: storageKeySecretUri
          identity: managedIdentityId
        }
      ]
    }
    template: {
      containers: [
        {
          name: 'app'
          image: containerImage
          resources: {
            // 1 レプリカあたりの CPU / メモリ（本番目安: 0.5 / 1Gi、検証最小: 0.25 / 0.5Gi）
            cpu: json(cpu)
            memory: memory
          }
          // Laravel の .env と同じ変数名で自動注入
          // 秘密値は value ではなく secretRef で上記 secrets を参照する
          env: [
            {
              name: 'APP_ENV'
              value: environmentName
            }
            {
              // Laravel のログを stderr へ出力し、Log Analytics へ自動転送させる
              name: 'LOG_CHANNEL'
              value: 'stderr'
            }
            {
              // Azure SDK（DefaultAzureCredential）が User-Assigned Managed Identity を自動認識するための ID
              name: 'AZURE_CLIENT_ID'
              value: managedIdentityClientId
            }
            // --- PostgreSQL 接続設定（Private DNS 経由で snet-db へ閉域接続） ---
            {
              name: 'DB_CONNECTION'
              value: 'pgsql'
            }
            {
              name: 'DB_HOST'
              value: postgresHost
            }
            {
              name: 'DB_PORT'
              value: '5432'
            }
            {
              name: 'DB_DATABASE'
              value: postgresDatabase
            }
            {
              name: 'DB_USERNAME'
              value: postgresAdminLogin
            }
            {
              name: 'DB_PASSWORD'
              secretRef: 'db-password'
            }
            // --- Redis 接続設定（Private Endpoint 経由・TLS 6380 ポート） ---
            {
              name: 'REDIS_HOST'
              value: redisHost
            }
            {
              name: 'REDIS_PORT'
              value: string(redisPort)
            }
            {
              name: 'REDIS_PASSWORD'
              secretRef: 'redis-password'
            }
            {
              name: 'REDIS_SCHEME'
              value: 'tls'
            }
            // --- Azure Blob Storage 接続設定（Private Endpoint 経由） ---
            {
              name: 'AZURE_STORAGE_NAME'
              value: storageAccountName
            }
            {
              name: 'AZURE_STORAGE_KEY'
              secretRef: 'storage-key'
            }
            {
              name: 'AZURE_STORAGE_URL'
              value: blobEndpoint
            }
            {
              name: 'AZURE_STORAGE_CONTAINER'
              value: blobContainerName
            }
          ]
        }
      ]
      // オートスケール設定（本番目安: min 1 / max 5、検証最安: min 0 / max 2）
      scale: {
        minReplicas: minReplicas
        maxReplicas: maxReplicas
      }
    }
  }
}

output environmentId string = managedEnvironment.id
output environmentName string = managedEnvironment.name
output appId string = containerApp.id
output appName string = containerApp.name
// Application Gateway のバックエンドプールへ渡す内部 FQDN
output fqdn string = containerApp.properties.configuration.ingress.fqdn
