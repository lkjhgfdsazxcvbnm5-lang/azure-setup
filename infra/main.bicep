// =============================================================================
// main.bicep — 全体の親設計図（エントリーポイント）
// =============================================================================
// 【このファイルの役割】
//   1 回のデプロイ操作で「Resource Group（箱）」を作成し、その中に
//   Apache + PHP + Laravel 本番環境に必要な全リソースを順番・依存関係ごと自動構築します。
//
// 【全体の構成イメージ】
//   [ユーザー]
//      └─► Application Gateway + WAF_v2 (パブリック入口・パスベースルーティング)
//             └─► [VNet: 10.0.0.0/16]
//                   ├─► (/* ルート) Static Web Apps (Svelte / Private Endpoint 経由で完全閉域)
//                   └─► (/api/*, /app/* 等) Container Apps (Apache + PHP + Laravel / 内部限定)
//                         ├─► ACR (Docker イメージ取得: Managed Identity 認証)
//                         ├─► Key Vault (Private Endpoint 経由でパスワード取得)
//                         ├─► PostgreSQL Flexible Server (snet-db に完全閉域)
//                         ├─► Redis (Private Endpoint 経由で完全閉域)
//                         ├─► Blob Storage (Private Endpoint 経由で完全閉域)
//                         └─► Log Analytics (アプリ＆AppGW ログ集約)
// =============================================================================

// サブスクリプションスコープで実行することで、Resource Group 自体の作成から一括で行えます
targetScope = 'subscription'

// -----------------------------------------------------------------------------
// パラメータ定義（実際の値は infra/main.bicepparam から渡されます）
// -----------------------------------------------------------------------------
@description('Azure region for the resource group and regional resources.')
param location string = 'japaneast'

@description('Azure region for Static Web Apps (japaneast is not supported).')
// Static Web Apps は東日本非対応のため、最寄りの東アジアを別パラメータで指定
param staticWebAppLocation string = 'eastasia'

@description('Deployment environment name.')
@allowed([
  'dev'
  'stg'
  'prod'
])
param environmentName string = 'prod'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string = 'azsetup'

@description('URL path patterns routed to Container Apps (Laravel API and sub-paths).')
// Container Apps（Laravel）へ振り分けるパス一覧（これ以外はすべて Static Web Apps へ転送）
param containerAppPaths array = [
  '/api/*'
  '/app/*'
]

@description('PostgreSQL administrator login name.')
param postgresAdminLogin string = 'pgadmin'

@description('PostgreSQL administrator password.')
// @secure() によりデプロイログや履歴にパスワードが表示されないよう保護
@secure()
param postgresAdminPassword string

// 全リソースへ共通で付与する管理用タグ（コスト集計や IaC 管理対象の識別に利用）
var tags = {
  project: 'azure-setup'
  env: environmentName
  managedBy: 'bicep'
}

// =============================================================================
// Step 1: Resource Group（すべてのリソースを入れる「箱」）
//   ※ 実験終了時はこの箱ごと削除（scripts/destroy.sh）すれば課金を完全に止められます
// =============================================================================
resource rg 'Microsoft.Resources/resourceGroups@2025-04-01' = {
  name: 'rg-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

// =============================================================================
// Step 2: 共通基盤（認証 ID・ログ基盤・仮想ネットワーク）
//   以降のほぼすべてのリソースが参照する土台を最初に作成します
// =============================================================================

// 2-1. Container Apps 用の User-Assigned Managed Identity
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
module logAnalytics 'modules/log-analytics.bicep' = {
  name: 'log-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

// 2-3. 仮想ネットワーク（VNet + 4 サブネット + 各 NSG）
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
// Step 3: ストレージ・コンテナレジストリ・静的フロントエンド
// =============================================================================

// 3-1. Blob Storage（外部アクセス遮断 + Managed Identity に Blob 権限付与）
module storage 'modules/storage.bicep' = {
  name: 'storage-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// 3-2. Blob Storage 用 Private Endpoint（VNet 内からのみ接続可能にする）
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
module acr 'modules/acr.bicep' = {
  name: 'acr-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
  }
}

// 3-4. Static Web Apps（静的フロントエンド配信・パブリックアクセス遮断）
module staticWebApp 'modules/static-web-app.bicep' = {
  name: 'stapp-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: staticWebAppLocation
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

// 3-5. Static Web Apps 用 Private Endpoint（AppGW 配下からのみ接続可能にする）
module staticWebAppPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-swa-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-swa-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: staticWebApp.outputs.id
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

// 4-1. PostgreSQL Flexible Server（snet-db サブネットへ直接配置・ゾーン冗長 HA）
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
  }
}

// 4-2. Azure Cache for Redis（Standard C1・パブリックアクセス遮断）
module redis 'modules/redis.bicep' = {
  name: 'redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
  }
}

// 4-3. Redis 用 Private Endpoint（VNet 内からのみ接続可能にする）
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
//   DB パスワード・Redis キー・Storage キーを Key Vault に集約して登録します
// =============================================================================

// 5-1. Key Vault 本体 + シークレット自動登録 + Managed Identity へ読み取り権限付与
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

// 5-2. Key Vault 用 Private Endpoint（VNet 内からのみシークレット取得可能にする）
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
// Step 6: アプリ実行基盤（Container Apps）& 入口（Application Gateway WAF_v2）
// =============================================================================

// 6-1. Container Apps（Key Vault 参照・ACR 連携・Laravel 環境変数を自動注入）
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

// 6-2. Application Gateway WAF_v2（外部アクセスを受け、/* → Svelte、containerAppPaths → Laravel へ振り分け）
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
    staticWebAppFqdn: staticWebApp.outputs.defaultHostname
    containerAppPaths: containerAppPaths
    logAnalyticsWorkspaceId: logAnalytics.outputs.id
  }
  // Static Web Apps の Private Endpoint（名前解決含む）の準備が終わってから AppGW を作成する
  dependsOn: [
    staticWebAppPrivateEndpoint
  ]
}

// =============================================================================
// デプロイ後の出力値（パスワード等の機密情報はここには出さず scripts/show-outputs.sh で取得）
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
output staticWebAppName string = staticWebApp.outputs.name
output staticWebAppHostname string = staticWebApp.outputs.defaultHostname
output postgresServerName string = postgresql.outputs.name
output postgresFqdn string = postgresql.outputs.fqdn
output postgresDatabaseName string = postgresql.outputs.databaseName
output redisName string = redis.outputs.name
output redisHostName string = redis.outputs.hostName
output redisSslPort int = redis.outputs.sslPort
output containerAppName string = containerApps.outputs.appName
output containerAppFqdn string = containerApps.outputs.fqdn
output appGatewayPublicIp string = appGateway.outputs.publicIpAddress
