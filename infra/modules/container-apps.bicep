// =============================================================================
// container-apps.bicep — Laravel コンテナ実行基盤（Azure Container Apps）
// =============================================================================
// 【このファイルで作るもの】
//   Apache + PHP + Laravel の Docker コンテナを動かす実行基盤を作成し、
//   DB・Redis・Blob Storage の接続先を環境変数（.env と同じ名前）へ自動設定します。
//
// 【ポイント】
//   ・外部からは直接アクセスできず、入口の Application Gateway からの通信だけを受け付けます
//   ・パスワード類は Key Vault から起動時に自動取得するため、平文で保存しません
//   ・初回デプロイ時はサンプルイメージで起動し、後から自作の Laravel イメージへ差し替えます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/environment-variables
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/containers
// =============================================================================

@description('Container Apps の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Container Apps 関連リソースに付与するタグ。')
param tags object

@description('Container Apps 環境へ委任するサブネット ID。')
param infrastructureSubnetId string

@description('ログ転送先となる既存の Log Analytics ワークスペース名。')
param logAnalyticsWorkspaceName string

@description('ユーザー割り当てマネージド ID のリソース ID。')
param managedIdentityId string

@description('ユーザー割り当てマネージド ID のクライアント ID。')
param managedIdentityClientId string

@description('ACR のログインサーバーホスト名。')
param acrLoginServer string

@description('初期デプロイするコンテナイメージ名。')
// 初回デプロイ時に ACR が空でも成功するよう、Microsoft 公式のサンプルイメージ（linux/amd64）を指定
// ※ Container Apps は linux/amd64（x86_64）イメージが必須（ARM64 環境でビルドする場合は --platform linux/amd64）
param containerImage string = 'mcr.microsoft.com/azuredocs/containerapps-helloworld:latest'

@description('Container Apps 環境のゾーン冗長を有効にするかどうか。')
param zoneRedundant bool = true

@description('コンテナレプリカ 1 つあたりの CPU コア数（例: 0.25 / 0.5 / 1.0）。')
param cpu string = '0.5'

@description('コンテナレプリカ 1 つあたりのメモリ容量（例: 0.5Gi / 1Gi / 2Gi）。')
param memory string = '1Gi'

@description('最小レプリカ数（0 でゼロスケール、1 以上でコールドスタート回避）。')
@minValue(0)
param minReplicas int = 1

@description('オートスケール時の最大レプリカ数。')
@minValue(1)
param maxReplicas int = 5

@description('環境変数へ注入する PostgreSQL サーバーの FQDN。')
param postgresHost string

@description('環境変数へ注入する PostgreSQL データベース名。')
param postgresDatabase string

@description('PostgreSQL 管理者ログイン名。')
param postgresAdminLogin string

@description('DB パスワードを参照する Key Vault シークレット URI。')
param dbPasswordSecretUri string

@description('環境変数へ注入する Redis のホスト名。')
param redisHost string

@description('環境変数へ注入する Redis の TLS ポート番号。')
param redisPort int

@description('Redis パスワードを参照する Key Vault シークレット URI。')
param redisPasswordSecretUri string

@description('環境変数へ注入するストレージアカウント名。')
param storageAccountName string

@description('環境変数へ注入する Blob Storage エンドポイント URL。')
param blobEndpoint string

@description('環境変数へ注入する既定の Blob コンテナー名。')
param blobContainerName string

@description('ストレージアクセスキーを参照する Key Vault シークレット URI。')
param storageKeySecretUri string

@description('Laravel の APP_URL に注入する公開ベース URL（例: https://app.example.com。空文字なら未注入）。')
param appUrl string = ''

@description('Laravel APP_KEY を参照する Key Vault シークレット URI（空文字なら未注入）。')
param laravelAppKeyVaultUri string = ''

@description('Startup / Readiness / Liveness プローブに使用するヘルスチェックパス（例: /up。空文字なら未設定）。')
param healthCheckPath string = ''

@description('Microsoft Graph API メール送信用の Entra ID テナント ID（空文字なら現在のサブスクリプションテナントを使用）。')
param msGraphTenantId string = ''

@description('Microsoft Graph API メール送信用の Entra ID アプリクライアント ID（空文字なら未注入）。')
param msGraphClientId string = ''

@description('Microsoft Graph API クライアントシークレットを参照する Key Vault URI（空文字なら未注入）。')
param msGraphCredVaultUri string = ''

@description('Microsoft Graph API メール送信元アドレス（例: noreply@example.com。空文字なら未注入）。')
param msGraphSenderAddress string = ''

@description('メール送信者表示名（例: My App。空文字なら未注入）。')
param mailFromName string = ''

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
        // VNet 内部の AppGW → Container Apps 間通信も HTTPS:443 で E2E 暗号化（平文 HTTP を拒否）
        // ※ Container Apps 基盤の Envoy が TLS 終端し、コンテナ内の targetPort: 80 へ転送する
        allowInsecure: false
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
      secrets: concat(
        [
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
        ],
        !empty(laravelAppKeyVaultUri)
          ? [
              {
                name: 'laravel-app-key'
                keyVaultUrl: laravelAppKeyVaultUri
                identity: managedIdentityId
              }
            ]
          : [],
        !empty(msGraphCredVaultUri)
          ? [
              {
                name: 'ms-graph-client-secret'
                keyVaultUrl: msGraphCredVaultUri
                identity: managedIdentityId
              }
            ]
          : []
      )
    }
    template: {
      containers: [
        {
          name: 'app'
          image: containerImage
          resources: {
            // 1 レプリカあたりの CPU / メモリ
            cpu: json(cpu)
            memory: memory
          }
          // カスタムヘルスプローブ（healthCheckPath 指定時のみ有効化）
          ...(!empty(healthCheckPath)
            ? {
                probes: [
                  {
                    type: 'Startup'
                    httpGet: {
                      path: healthCheckPath
                      port: 80
                      scheme: 'HTTP'
                    }
                    initialDelaySeconds: 5
                    periodSeconds: 5
                    failureThreshold: 12
                  }
                  {
                    type: 'Readiness'
                    httpGet: {
                      path: healthCheckPath
                      port: 80
                      scheme: 'HTTP'
                    }
                    periodSeconds: 10
                    timeoutSeconds: 5
                    failureThreshold: 3
                  }
                  {
                    type: 'Liveness'
                    httpGet: {
                      path: healthCheckPath
                      port: 80
                      scheme: 'HTTP'
                    }
                    initialDelaySeconds: 15
                    periodSeconds: 30
                    timeoutSeconds: 5
                    failureThreshold: 3
                  }
                ]
              }
            : {})
          // Laravel の .env と同じ変数名で自動注入
          // 秘密値は value ではなく secretRef で上記 secrets を参照する
          env: concat(
            !empty(laravelAppKeyVaultUri)
              ? [
                  {
                    name: 'APP_KEY'
                    secretRef: 'laravel-app-key'
                  }
                ]
              : [],
            !empty(appUrl)
              ? [
                  {
                    name: 'APP_URL'
                    value: appUrl
                  }
                ]
              : [],
            [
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
              // --- PostgreSQL 接続設定（Private Endpoint 経由で閉域接続・TLS 必須） ---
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
              {
                name: 'DB_SSLMODE'
                value: 'require'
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
              // --- Azure Blob Storage 接続設定（VNet Service Endpoint 経由） ---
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
            ],
            // --- Microsoft Graph API メール送信設定（Entra ID Client Credentials） ---
            !empty(msGraphClientId) || !empty(msGraphSenderAddress) || !empty(msGraphCredVaultUri)
              ? concat(
                  [
                    {
                      name: 'MAIL_MAILER'
                      value: 'microsoft-graph'
                    }
                    {
                      name: 'MS_GRAPH_TENANT_ID'
                      value: !empty(msGraphTenantId) ? msGraphTenantId : subscription().tenantId
                    }
                  ],
                  !empty(msGraphClientId)
                    ? [
                        {
                          name: 'MS_GRAPH_CLIENT_ID'
                          value: msGraphClientId
                        }
                      ]
                    : [],
                  !empty(msGraphCredVaultUri)
                    ? [
                        {
                          name: 'MS_GRAPH_CLIENT_SECRET'
                          secretRef: 'ms-graph-client-secret'
                        }
                      ]
                    : [],
                  !empty(msGraphSenderAddress)
                    ? [
                        {
                          name: 'MAIL_FROM_ADDRESS'
                          value: msGraphSenderAddress
                        }
                      ]
                    : [],
                  !empty(mailFromName)
                    ? [
                        {
                          name: 'MAIL_FROM_NAME'
                          value: mailFromName
                        }
                      ]
                    : []
                )
              : []
          )
        }
      ]
      // オートスケール設定（最小〜最大レプリカ数）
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
