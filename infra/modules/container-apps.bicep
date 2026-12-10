// =============================================================================
// container-apps.bicep — Azure Container Apps（Apache + PHP + Laravel 実行基盤）
// =============================================================================
// 【役割】
//   Docker コンテナ（Apache + PHP + Laravel を想定）をサーバーレスで動かす
//   「Container Apps 環境（箱）」と「Container App 本体」を構築します。
//
// 【本番向けのポイント】
//   1. 内部限定（internal: true）
//      インターネットから直接アクセスできず、必ず Application Gateway (WAF) 経由で受ける設計です。
//   2. ゾーン冗長（zoneRedundant: true）& 最小レプリカ 1
//      複数データセンターに分散し、コールドスタートによる初回遅延を防ぎます。
//   3. パスワードレス ACR 連携 & Key Vault シークレット参照
//      - registries : Managed Identity で ACR からイメージを自動 Pull
//      - secrets    : Key Vault の URI を参照して DB / Redis / Storage のパスワードを取得
//      - env        : Laravel がそのまま読める標準環境変数名で自動注入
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
// 初回デプロイ時に ACR が空でも失敗しないよう、Microsoft 公式テストイメージを仮指定
// ※ 自作の Laravel イメージを ACR へ push 後、az containerapp update で差し替えます
param containerImage string = 'mcr.microsoft.com/azuredocs/containerapps-helloworld:latest'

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
//    複数のコンテナアプリを収容する共通基盤（ネットワーク・ログ設定をここで持つ）
// -----------------------------------------------------------------------------
resource managedEnvironment 'Microsoft.App/managedEnvironments@2025-01-01' = {
  name: 'cae-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    // 本番向け：可用性ゾーンを跨いで冗長配置（snet-aca が /23 以上である必要あり）
    zoneRedundant: true
    appLogsConfiguration: {
      // コンテナの標準出力・標準エラー出力をすべて Log Analytics へ自動転送
      destination: 'log-analytics'
      logAnalyticsConfiguration: {
        customerId: logAnalytics.properties.customerId
        sharedKey: logAnalytics.listKeys().primarySharedKey
      }
    }
    vnetConfiguration: {
      infrastructureSubnetId: infrastructureSubnetId
      // true にすると VNet 内部のみに公開され、直接インターネットからは到達不可になる
      internal: true
    }
  }
}

// -----------------------------------------------------------------------------
// 2. Container App 本体（Laravel コンテナの実行定義）
// -----------------------------------------------------------------------------
resource containerApp 'Microsoft.App/containerApps@2025-01-01' = {
  name: 'ca-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  // 先に作成・RBAC 付与しておいた User-Assigned Managed Identity を割り当て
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
        // 環境自体が internal: true のため、ここでの external: true は
        // 「VNet 内の Application Gateway からの HTTP 受信を許可する」意味になります
        external: true
        // Apache (Laravel) コンテナが待ち受けるポート番号
        targetPort: 80
        transport: 'http'
        // VNet 内部の AppGW → Container Apps 間は HTTP 通信を許可
        allowInsecure: true
      }
      // 自作イメージ置き場（ACR）の登録：Managed Identity でパスワードレス Pull
      registries: [
        {
          server: acrLoginServer
          identity: managedIdentityId
        }
      ]
      // Key Vault のシークレット URI を参照（平文パスワードを Container Apps 側に持たない）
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
            // 1 コンテナあたりのスペック（本番最小構成の目安）
            cpu: json('0.5')
            memory: '1Gi'
          }
          // Laravel の .env と同じ変数名で自動注入
          // イメージを差し替えるだけで DB / Redis / Blob Storage と即連携できます
          env: [
            {
              name: 'APP_ENV'
              value: environmentName
            }
            {
              // Laravel のログを標準エラー出力へ流し、Log Analytics で検索できるようにする
              name: 'LOG_CHANNEL'
              value: 'stderr'
            }
            {
              // Azure SDK を使う場合に Managed Identity を自動認識させるための ID
              name: 'AZURE_CLIENT_ID'
              value: managedIdentityClientId
            }
            // --- PostgreSQL 接続情報 ---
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
              // Key Vault 参照の secretRef 経由で安全に注入
              name: 'DB_PASSWORD'
              secretRef: 'db-password'
            }
            // --- Redis 接続情報（TLS 6380 ポート） ---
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
            // --- Azure Blob Storage 接続情報 ---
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
      // オートスケール設定：常時 1 台以上待機し、負荷に応じて最大 5 台まで自動拡張
      scale: {
        minReplicas: 1
        maxReplicas: 5
      }
    }
  }
}

output environmentId string = managedEnvironment.id
output environmentName string = managedEnvironment.name
output appId string = containerApp.id
output appName string = containerApp.name
// Application Gateway のバックエンド送信先として渡す内部 FQDN
output fqdn string = containerApp.properties.configuration.ingress.fqdn
