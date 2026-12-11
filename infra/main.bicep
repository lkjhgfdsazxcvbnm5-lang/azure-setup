// =============================================================================
// main.bicep — 全体の親設計図（エントリーポイント）
// =============================================================================
// @summary 1 回のデプロイ操作で「Resource Group（箱）」を作成し、その中に
//          Svelte (Static Web Apps) + Apache/PHP/Laravel (Container Apps) の
//          本番閉域アーキテクチャ一式を依存関係順に自動構築する。
//          全リソースのプラン（SKU・スペック）は infra/main.bicepparam から変更可能。
//
// @see Azure Application Gateway（入口・パスベースルーティング）:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
// @see Azure Private Link / Private Endpoint 概要:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
// @see Azure Container Apps シークレット管理（Key Vault 参照）:
//      https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
// @see Azure リソースのマネージド ID:
//      https://learn.microsoft.com/ja-jp/entra/identity/managed-identities-azure-resources/overview
//
// 【全体の構成イメージ】
//   [ユーザー]
//      └─► Application Gateway + WAF_v2 (パブリック入口・パスベースルーティング)
//             └─► [VNet: 10.0.0.0/16]
//                   ├─► (/* ルート)         Static Web Apps (Svelte / Private Endpoint 経由で完全閉域)
//                   └─► (/api/*, /app/* 等) Container Apps (Apache + PHP + Laravel / 内部限定)
//                         ├─► ACR (Docker イメージ取得: Managed Identity 認証)
//                         ├─► Key Vault (Private Endpoint 経由でパスワード取得)
//                         ├─► PostgreSQL Flexible Server (snet-db に完全閉域)
//                         ├─► Redis (Private Endpoint 経由で完全閉域)
//                         ├─► Blob Storage (Private Endpoint 経由で完全閉域)
//                         └─► Log Analytics (アプリ＆AppGW ログ集約)
// =============================================================================

// サブスクリプションスコープで実行することで、Resource Group 自体の作成から一括で行える
targetScope = 'subscription'

// -----------------------------------------------------------------------------
// 基本パラメータ定義（具体的な値は infra/main.bicepparam から渡される）
// -----------------------------------------------------------------------------
@description('リソースグループおよび各リージョンリソースの配置先リージョン。')
param location string = 'japaneast'

@description('Static Web Apps の配置先リージョン（japaneast 非対応のため eastasia 等を指定）。')
// Static Web Apps は東日本非対応のため、最寄りの東アジアを別パラメータで指定
param staticWebAppLocation string = 'eastasia'

@description('デプロイ先の環境名（dev / stg / prod）。')
@allowed([
  'dev'
  'stg'
  'prod'
])
param environmentName string = 'prod'

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string = 'azsetup'

@description('Static Web Apps（Svelte）と Private Endpoint を作成するかどうか（false にすると全リクエストを Container Apps へ転送）。')
// true: Static Web Apps（Svelte）を作成しルート（/*）へ配置 / false: SWA を作成せず全アクセスを Container Apps へ転送
param enableStaticWebApp bool = true

@description('Container Apps（Laravel）へ振り分ける URL パスパターン一覧。')
// Container Apps（Laravel）へ振り分けるパス一覧（enableStaticWebApp = true 時のみ使用）
param containerAppPaths array = [
  '/api/*'
  '/app/*'
]

// -----------------------------------------------------------------------------
// 各リソースのプラン（SKU・スペック）パラメータ
// -----------------------------------------------------------------------------
@description('Log Analytics のログ保持日数（30〜730 日）。')
param logRetentionInDays int = 90

@description('ストレージアカウントの SKU 名（冗長性プラン）。')
@allowed([
  'Standard_LRS'
  'Standard_ZRS'
  'Standard_GRS'
])
param storageSkuName string = 'Standard_ZRS'

@description('Azure Container Registry の SKU 名。')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param acrSkuName string = 'Standard'

@description('Static Web Apps の SKU 名（Private Endpoint 利用には Standard が必須）。')
@allowed([
  'Free'
  'Standard'
])
param staticWebAppSkuName string = 'Standard'

@description('PostgreSQL のコンピュート SKU 名（例: Standard_D2ds_v4 / Standard_B1ms）。')
param postgresSkuName string = 'Standard_D2ds_v4'

@description('PostgreSQL の SKU 階層（Burstable / GeneralPurpose / MemoryOptimized）。')
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
param postgresSkuTier string = 'GeneralPurpose'

@description('PostgreSQL のストレージ容量（GB）。')
param postgresStorageSizeGB int = 64

@description('PostgreSQL のバックアップ保持日数（7〜35 日）。')
@minValue(7)
@maxValue(35)
param postgresBackupRetentionDays int = 14

@description('PostgreSQL の高可用性モード（ZoneRedundant / SameZone / Disabled）。')
@allowed([
  'Disabled'
  'ZoneRedundant'
  'SameZone'
])
param postgresHighAvailabilityMode string = 'ZoneRedundant'

@description('Redis の SKU 名（Basic / Standard / Premium）。')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param redisSkuName string = 'Standard'

@description('Redis の SKU ファミリー（Basic/Standard は C、Premium は P）。')
@allowed([
  'C'
  'P'
])
param redisSkuFamily string = 'C'

@description('Redis のキャッシュ容量サイズ（C は 0〜6、P は 1〜5）。')
@minValue(0)
@maxValue(6)
param redisSkuCapacity int = 1

@description('Container Apps 環境のゾーン冗長を有効にするかどうか。')
param containerAppZoneRedundant bool = true

@description('Container App レプリカ 1 つあたりの CPU コア数（例: 0.25 / 0.5 / 1.0）。')
param containerAppCpu string = '0.5'

@description('Container App レプリカ 1 つあたりのメモリ容量（例: 0.5Gi / 1Gi / 2Gi）。')
param containerAppMemory string = '1Gi'

@description('Container App の最小レプリカ数（0 でアイドル時ゼロスケール）。')
@minValue(0)
param containerAppMinReplicas int = 1

@description('Container App の最大レプリカ数（オートスケール上限）。')
@minValue(1)
param containerAppMaxReplicas int = 5

@description('Application Gateway の SKU 名（WAF ありは WAF_v2、WAF なしは Standard_v2）。')
@allowed([
  'Standard_v2'
  'WAF_v2'
])
param appGatewaySkuName string = 'WAF_v2'

@description('Application Gateway の最小オートスケールキャパシティ。')
@minValue(0)
@maxValue(10)
param appGatewayMinCapacity int = 1

@description('Application Gateway の最大オートスケールキャパシティ。')
@minValue(2)
@maxValue(125)
param appGatewayMaxCapacity int = 5

// -----------------------------------------------------------------------------
// データベース認証情報パラメータ
// -----------------------------------------------------------------------------
@description('PostgreSQL 管理者ログイン名。')
param postgresAdminLogin string = 'pgadmin'

@description('PostgreSQL 管理者パスワード。')
// @secure() によりデプロイログや履歴にパスワードが表示されないよう保護
@secure()
param postgresAdminPassword string

// 全リソースへ共通で付与する管理用タグ（コスト集計・IaC 管理対象の識別に利用）
var tags = {
  project: 'azure-setup'
  env: environmentName
  managedBy: 'bicep'
}

// =============================================================================
// Step 1: Resource Group（すべてのリソースを入れる「箱」）
//   @note 実験終了時は `bash scripts/destroy.sh` でこの箱ごと削除すれば課金を完全に止められる
// =============================================================================
resource rg 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: 'rg-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

// =============================================================================
// Step 2: 共通基盤（認証 ID・ログ基盤・仮想ネットワーク）
//   以降のほぼすべてのリソースが参照する土台を最初に並列作成する
// =============================================================================

// 2-1. Container Apps 用の User-Assigned Managed Identity
//      @see infra/modules/identity.bicep
module identity 'modules/identity.bicep' = {
  name: 'id-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

// 2-2. ログ集約基盤（Log Analytics Workspace）
//      @see infra/modules/log-analytics.bicep
module logAnalytics 'modules/log-analytics.bicep' = {
  name: 'log-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    retentionInDays: logRetentionInDays
    tags: tags
  }
}

// 2-3. 仮想ネットワーク（VNet + 4 サブネット + 3 NSG）
//      @see infra/modules/network.bicep
module network 'modules/network.bicep' = {
  name: 'network-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

// =============================================================================
// Step 3: ストレージ・コンテナレジストリ・静的フロントエンド（+ Private Endpoint）
// =============================================================================

// 3-1. Blob Storage（外部アクセス遮断 + Managed Identity に Blob Data Contributor 付与）
//      @see infra/modules/storage.bicep
module storage 'modules/storage.bicep' = {
  name: 'storage-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    skuName: storageSkuName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// 3-2. Blob Storage 用 Private Endpoint（snet-pe に配置し VNet 内からのみ接続許可）
//      @see https://learn.microsoft.com/ja-jp/azure/storage/common/storage-private-endpoints
module storagePrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-blob-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-blob-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: storage.outputs.id
    groupIds: [
      'blob'
    ]
    // environment().suffixes.storage で 'core.windows.net' を動的取得（クラウド互換性のため）
    privateDnsZoneName: 'privatelink.blob.${environment().suffixes.storage}'
    tags: tags
  }
}

// 3-3. Azure Container Registry（Docker イメージ置き場 + AcrPull 権限付与）
//      @see infra/modules/acr.bicep
module acr 'modules/acr.bicep' = {
  name: 'acr-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    skuName: acrSkuName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// 3-4. Static Web Apps（Svelte フロントエンド配信・パブリックアクセス遮断）
//      ※ enableStaticWebApp = false の場合は作成をスキップ
//      @see infra/modules/static-web-app.bicep
module staticWebApp 'modules/static-web-app.bicep' = if (enableStaticWebApp) {
  name: 'stapp-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: staticWebAppLocation
    namePrefix: namePrefix
    environmentName: environmentName
    skuName: staticWebAppSkuName
    tags: tags
  }
}

// 3-5. Static Web Apps 用 Private Endpoint（AppGW 配下からのみ接続許可）
//      ※ enableStaticWebApp = false の場合は作成をスキップ
//      @see https://learn.microsoft.com/ja-jp/azure/static-web-apps/private-endpoint
module staticWebAppPrivateEndpoint 'modules/private-endpoint.bicep' = if (enableStaticWebApp) {
  name: 'pe-swa-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-swa-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: staticWebApp!.outputs.id
    groupIds: [
      'staticSites'
    ]
    privateDnsZoneName: 'privatelink.azurestaticapps.net'
    tags: tags
  }
}

// =============================================================================
// Step 4: データベース & キャッシュ（すべて VNet 内に完全閉域化）
// =============================================================================

// 4-1. PostgreSQL Flexible Server（snet-db サブネットへ直接委任）
//      @see infra/modules/postgresql.bicep
module postgresql 'modules/postgresql.bicep' = {
  name: 'psql-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    vnetId: network.outputs.vnetId
    postgresSubnetId: network.outputs.postgresSubnetId
    administratorLogin: postgresAdminLogin
    administratorPassword: postgresAdminPassword
    skuName: postgresSkuName
    skuTier: postgresSkuTier
    storageSizeGB: postgresStorageSizeGB
    backupRetentionDays: postgresBackupRetentionDays
    highAvailabilityMode: postgresHighAvailabilityMode
  }
}

// 4-2. Azure Cache for Redis（TLS 1.2・パブリックアクセス遮断）
//      @see infra/modules/redis.bicep
module redis 'modules/redis.bicep' = {
  name: 'redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    skuName: redisSkuName
    skuFamily: redisSkuFamily
    skuCapacity: redisSkuCapacity
    tags: tags
  }
}

// 4-3. Redis 用 Private Endpoint（snet-pe に配置し VNet 内からのみ接続許可）
//      @see https://learn.microsoft.com/ja-jp/azure/azure-cache-for-redis/cache-private-link
module redisPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-redis-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: redis.outputs.id
    groupIds: [
      'redisCache'
    ]
    privateDnsZoneName: 'privatelink.redis.cache.windows.net'
    tags: tags
  }
}

// =============================================================================
// Step 5: シークレット管理（Key Vault + Private Endpoint）
//   DB パスワード・Redis キー・Storage キーを Key Vault へ安全に自動登録する
// =============================================================================

// 5-1. Key Vault 本体 + シークレット登録 + Managed Identity へ読み取り権限付与
//      @see infra/modules/key-vault.bicep
module keyVault 'modules/key-vault.bicep' = {
  name: 'kv-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
    postgresAdminPassword: postgresAdminPassword
    redisName: redis.outputs.name
    storageAccountName: storage.outputs.name
  }
}

// 5-2. Key Vault 用 Private Endpoint（snet-pe に配置し VNet 内からのみシークレット取得許可）
module keyVaultPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-kv-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-kv-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: keyVault.outputs.id
    groupIds: [
      'vault'
    ]
    privateDnsZoneName: 'privatelink.vaultcore.azure.net'
    tags: tags
  }
}

// =============================================================================
// Step 6: アプリ実行基盤（Container Apps）& 入口（Application Gateway）
// =============================================================================

// 6-1. Container Apps（Key Vault 参照・ACR 連携・Laravel 環境変数を自動注入）
//      @see infra/modules/container-apps.bicep
module containerApps 'modules/container-apps.bicep' = {
  name: 'aca-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    infrastructureSubnetId: network.outputs.containerAppsSubnetId
    logAnalyticsWorkspaceName: logAnalytics.outputs.name
    managedIdentityId: identity.outputs.id
    managedIdentityClientId: identity.outputs.clientId
    acrLoginServer: acr.outputs.loginServer
    zoneRedundant: containerAppZoneRedundant
    cpu: containerAppCpu
    memory: containerAppMemory
    minReplicas: containerAppMinReplicas
    maxReplicas: containerAppMaxReplicas
    postgresHost: postgresql.outputs.fqdn
    postgresDatabase: postgresql.outputs.databaseName
    postgresAdminLogin: postgresAdminLogin
    dbPasswordSecretUri: keyVault.outputs.dbCredSecretUri
    redisHost: redis.outputs.hostName
    redisPort: redis.outputs.sslPort
    redisPasswordSecretUri: keyVault.outputs.redisCredSecretUri
    storageAccountName: storage.outputs.name
    blobEndpoint: storage.outputs.blobEndpoint
    blobContainerName: storage.outputs.containerName
    storageKeySecretUri: keyVault.outputs.storageCredSecretUri
  }
  // すべての Private Endpoint（名前解決含む）の準備が終わってから Container Apps を起動する
  dependsOn: [
    storagePrivateEndpoint
    redisPrivateEndpoint
    keyVaultPrivateEndpoint
  ]
}

// 6-2. Application Gateway（外部アクセスを受け付け、enableStaticWebApp に応じてルーティング切替）
//      @see infra/modules/app-gateway.bicep
module appGateway 'modules/app-gateway.bicep' = {
  name: 'agw-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    appGatewaySubnetId: network.outputs.appGatewaySubnetId
    backendFqdn: containerApps.outputs.fqdn
    enableStaticWebApp: enableStaticWebApp
    staticWebAppFqdn: enableStaticWebApp ? staticWebApp!.outputs.defaultHostname : ''
    containerAppPaths: containerAppPaths
    skuName: appGatewaySkuName
    minCapacity: appGatewayMinCapacity
    maxCapacity: appGatewayMaxCapacity
    logAnalyticsWorkspaceId: logAnalytics.outputs.id
  }
  // Static Web Apps 有効時は Private Endpoint（名前解決含む）の準備が終わってから AppGW を作成する
  dependsOn: [
    staticWebAppPrivateEndpoint
  ]
}

// =============================================================================
// デプロイ後の出力値
//   @note パスワードやアクセスキー等の機密情報は Bicep output へ出さず、
//         デプロイ後に `bash scripts/show-outputs.sh` で安全に取得する
// =============================================================================
output resourceGroupName string = rg.name
output managedIdentityName string = identity.outputs.name
output logAnalyticsWorkspaceName string = logAnalytics.outputs.name
output keyVaultName string = keyVault.outputs.name
output acrName string = acr.outputs.name
output acrLoginServer string = acr.outputs.loginServer
output storageAccountName string = storage.outputs.name
output storageBlobEndpoint string = storage.outputs.blobEndpoint
output storageContainerName string = storage.outputs.containerName
output staticWebAppName string = enableStaticWebApp ? staticWebApp!.outputs.name : ''
output staticWebAppHostname string = enableStaticWebApp ? staticWebApp!.outputs.defaultHostname : ''
output postgresServerName string = postgresql.outputs.name
output postgresFqdn string = postgresql.outputs.fqdn
output postgresDatabaseName string = postgresql.outputs.databaseName
output redisName string = redis.outputs.name
output redisHostName string = redis.outputs.hostName
output redisSslPort int = redis.outputs.sslPort
output containerAppName string = containerApps.outputs.appName
output containerAppFqdn string = containerApps.outputs.fqdn
output appGatewayPublicIp string = appGateway.outputs.publicIpAddress
