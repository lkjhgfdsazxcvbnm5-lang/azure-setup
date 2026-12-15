// =============================================================================
// main.bicep — 全体をまとめるメイン設計図
// =============================================================================
// 【このファイルで作るもの】
//   Resource Group（管理用の箱）を作成し、その中に Laravel + 静的 Web App 用の
//   Azure リソース一式を正しい順番で自動構築します。
//
// 【ポイント】
//   ・普段の設定変更（名前・プラン・SWA のオン／オフ等）は infra/main.bicepparam で行います
//   ・このファイルが infra/modules/ 配下の 15 個の部品ファイルを順番に呼び出します
//   ・全リソースを 1 つの Resource Group にまとめるため、削除も一括で行えます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
//   @see https://learn.microsoft.com/ja-jp/entra/identity/managed-identities-azure-resources/overview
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

@description('Static Web Apps（静的 Web App）と Private Endpoint を作成するかどうか（false にすると全リクエストを Container Apps へ転送）。')
// true: Static Web Apps（静的 Web App）を作成しルート（/*）へ配置 / false: SWA を作成せず全アクセスを Container Apps へ転送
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
param logRetentionInDays int = 31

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
param acrSkuName string = 'Basic'

@description('Static Web Apps の SKU 名（Private Endpoint 利用には Standard が必須）。')
@allowed([
  'Free'
  'Standard'
])
param staticWebAppSkuName string = 'Standard'

@description('PostgreSQL のコンピュート SKU 名（例: Standard_B2s / Standard_D2ds_v4）。')
param postgresSkuName string = 'Standard_B2s'

@description('PostgreSQL の SKU 階層（Burstable / GeneralPurpose / MemoryOptimized）。')
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
param postgresSkuTier string = 'Burstable'

@description('PostgreSQL のストレージ容量（GB）。')
param postgresStorageSizeGB int = 32

@description('PostgreSQL のバックアップ保持日数（7〜35 日）。')
@minValue(7)
@maxValue(35)
param postgresBackupRetentionDays int = 7

@description('PostgreSQL の高可用性モード（ZoneRedundant / SameZone / Disabled）。')
@allowed([
  'Disabled'
  'ZoneRedundant'
  'SameZone'
])
param postgresHighAvailabilityMode string = 'Disabled'

@description('Azure Managed Redis の SKU 名（例: Balanced_B0 / Balanced_B1 / MemoryOptimized_M10）。')
@allowed([
  'Balanced_B0'
  'Balanced_B1'
  'Balanced_B3'
  'Balanced_B5'
  'Balanced_B10'
  'MemoryOptimized_M10'
  'ComputeOptimized_X3'
])
param redisSkuName string = 'Balanced_B0'

@description('Azure Managed Redis の高可用性（Enabled / Disabled）。')
@allowed([
  'Enabled'
  'Disabled'
])
param redisHighAvailability string = 'Enabled'

@description('Container Apps 環境のゾーン冗長を有効にするかどうか。')
param containerAppZoneRedundant bool = true

@description('Container App レプリカ 1 つあたりの CPU コア数（例: 0.25 / 0.5 / 1.0 / 2.0）。')
param containerAppCpu string = '2.0'

@description('Container App レプリカ 1 つあたりのメモリ容量（例: 0.5Gi / 1Gi / 2Gi / 4Gi）。')
param containerAppMemory string = '4Gi'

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

@description('WAF ポリシーの動作モード（Prevention: 攻撃を遮断 / Detection: 遮断せずログ記録のみ）。')
@allowed([
  'Detection'
  'Prevention'
])
param wafMode string = 'Prevention'

@description('AppGW および Container Apps のカスタムヘルスチェックパス（例: /up や /api/health。空文字なら既定プローブを使用）。')
param healthCheckPath string = ''

// -----------------------------------------------------------------------------
// Laravel アプリ鍵 & Microsoft Graph API メール送信設定
// -----------------------------------------------------------------------------
@description('Laravel の APP_KEY（Key Vault に登録して Container Apps へ安全に注入。空文字ならスキップ）。')
@secure()
param laravelAppKey string = ''

@description('Microsoft Graph API メール送信用の Entra ID テナント ID（空文字なら現在のサブスクリプションテナントを使用）。')
param msGraphTenantId string = ''

@description('Microsoft Graph API メール送信用の Entra ID アプリクライアント ID（空文字ならメール環境変数を未注入）。')
param msGraphClientId string = ''

@description('Microsoft Graph API メール送信用の Entra ID クライアントシークレット（Key Vault へ登録。空文字ならスキップ）。')
@secure()
param msGraphClientSecret string = ''

@description('Microsoft Graph API メール送信元アドレス（例: noreply@example.com）。')
param msGraphSenderAddress string = ''

@description('メール送信者表示名（例: My App）。')
param mailFromName string = ''

// -----------------------------------------------------------------------------
// HTTPS / TLS 設定（手動証明書 / Let's Encrypt 自動更新をパラメータで切替）
// -----------------------------------------------------------------------------
@description('HTTPS / TLS モード（none: HTTP のみ / manual: Key Vault 手動証明書 / auto: Let\'s Encrypt HTTP-01 自動更新）。')
@allowed([
  'none'
  'manual'
  'auto'
])
param tlsMode string = 'none'

@description('公開用の独自ドメイン名（例: app.example.com。相手先 DNS の A レコードで AppGW 固定 IP を向けるドメイン）。')
param customDomain string = ''

@description('Key Vault 上の TLS 証明書名（manual / auto 共通）。')
param tlsCertificateName string = 'appgw-tls-cert'

@description('Let\'s Encrypt 登録・期限通知用のメールアドレス（tlsMode = auto 時に必須）。')
param acmeEmail string = ''

@description('Let\'s Encrypt ステージング環境（テスト用・レート制限緩和）を使うかどうか（tlsMode = auto 時に使用）。')
param acmeUseStaging bool = false

@description('証明書自動更新チェックを実行する Cron スケジュール式（UTC。0 19 * * 0 = 毎週日曜 日本時間 04:00）。')
param certRenewCronExpression string = '0 19 * * 0'

// -----------------------------------------------------------------------------
// データベース認証情報パラメータ
// -----------------------------------------------------------------------------
@description('PostgreSQL 管理者ログイン名。')
param postgresAdminLogin string = 'pgadmin'

@description('PostgreSQL 管理者パスワード。')
// @secure() によりデプロイログや履歴にパスワードが表示されないよう保護
@secure()
param postgresAdminPassword string

@description('外部から PostgreSQL への接続を許可する固定 IPv4 リスト（空配列なら外部アクセス不可）。')
param postgresAllowedIps array = []

// -----------------------------------------------------------------------------
// DB 定期バックアップジョブ（Container Apps Job → Blob Storage）設定
// -----------------------------------------------------------------------------
@description('毎日の DB 定期バックアップ用 Container Apps Job を作成するかどうか。')
param enableDbBackupJob bool = true

@description('DB バックアップを実行する Cron スケジュール式（UTC。0 18 * * * = 日本時間 03:00）。')
param dbBackupCronExpression string = '0 18 * * *'

@description('DB バックアップを Blob Storage へ保存する際のアクセス層（Hot / Cool / Cold）。')
@allowed([
  'Hot'
  'Cool'
  'Cold'
])
param dbBackupBlobAccessTier string = 'Cold'

@description('db-backups コンテナー内のバックアップを Cool 層へ自動移動するまでの日数（0 で無効）。')
@minValue(0)
param dbBackupBlobTierToCoolDays int = 0

@description('db-backups コンテナー内のバックアップを Cold 層へ自動移動するまでの日数（0 で無効）。')
@minValue(0)
param dbBackupBlobTierToColdDays int = 0

@description('db-backups コンテナー内のバックアップを自動削除するまでの保持日数（0 で自動削除なし）。')
@minValue(0)
param dbBackupBlobRetentionDays int = 0

// -----------------------------------------------------------------------------
// 監視・アラートメール通知設定
// -----------------------------------------------------------------------------
@description('リソース異常時にアラートメールを送信するメールアドレス一覧（空配列ならアラートを作成しない）。')
param alertEmails array = []

@description('月額コスト予算アラートの上限金額（サブスクリプション請求通貨。0 なら予算アラートを作成しない。alertEmails 指定時のみ有効）。')
@minValue(0)
param monthlyBudgetAmount int = 0

// 全リソースへ共通で付与する管理用タグ（コスト集計・IaC 管理対象の識別に利用）
var tags = {
  project: 'azure-setup'
  env: environmentName
  managedBy: 'bicep'
}

var isTlsEnabled = tlsMode != 'none'
var isAutoTls = tlsMode == 'auto'
var appUrl = !empty(customDomain) ? '${isTlsEnabled ? 'https' : 'http'}://${customDomain}' : ''

// =============================================================================
// Step 1: Resource Group（すべてのリソースを入れる「箱」）
//   @note 環境を削除する際は `bash scripts/destroy.sh` でこの箱ごと削除すれば課金を完全に止められる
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

// 2-1. Container Apps / Jobs 用（＋ TLS 有効時は AppGW 専用）User-Assigned Managed Identity
//      @see infra/modules/identity.bicep
module identity 'modules/identity.bicep' = {
  name: 'id-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    enableAppGatewayIdentity: isTlsEnabled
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

// 2-3. 仮想ネットワーク（VNet + 3 サブネット + 2 NSG）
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

// 3-1. Blob Storage（VNet Service Endpoint で snet-aca のみ許可 + Managed Identity に Blob Data Contributor 付与）
//      @see infra/modules/storage.bicep
module storage 'modules/storage.bicep' = {
  name: 'storage-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    skuName: storageSkuName
    backupTierToCoolDays: dbBackupBlobTierToCoolDays
    backupTierToColdDays: dbBackupBlobTierToColdDays
    backupRetentionDays: dbBackupBlobRetentionDays
    tags: tags
    managedIdentityPrincipalId: identity.outputs.principalId
    allowedSubnetId: network.outputs.containerAppsSubnetId
  }
}

// 3-2. Azure Container Registry（Docker イメージ置き場 + AcrPull 権限付与）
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

// 3-4. Static Web Apps（静的 Web App 配信・パブリックアクセス遮断）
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

// 4-1. PostgreSQL Flexible Server（固定 IP ファイアウォール＋Private Endpoint 併用）
//      @see infra/modules/postgresql.bicep
module postgresql 'modules/postgresql.bicep' = {
  name: 'psql-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    administratorLogin: postgresAdminLogin
    administratorPassword: postgresAdminPassword
    skuName: postgresSkuName
    skuTier: postgresSkuTier
    storageSizeGB: postgresStorageSizeGB
    backupRetentionDays: postgresBackupRetentionDays
    highAvailabilityMode: postgresHighAvailabilityMode
    allowedIps: postgresAllowedIps
  }
}

// 4-2. PostgreSQL 用 Private Endpoint（snet-pe に配置し VNet 内からは閉域接続）
//      @see https://learn.microsoft.com/ja-jp/azure/postgresql/network/concepts-networking-private-link
module postgresqlPrivateEndpoint 'modules/private-endpoint.bicep' = {
  name: 'pe-psql-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    name: 'pe-psql-${namePrefix}-${environmentName}'
    subnetId: network.outputs.privateEndpointSubnetId
    vnetId: network.outputs.vnetId
    targetResourceId: postgresql.outputs.id
    groupIds: [
      'postgresqlServer'
    ]
    privateDnsZoneName: 'privatelink.postgres.database.azure.com'
    tags: tags
  }
}

// 4-3. Azure Managed Redis（TLS 1.2・ポート 10000・パブリックアクセス遮断）
//      @see infra/modules/redis.bicep
module redis 'modules/redis.bicep' = {
  name: 'redis-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    skuName: redisSkuName
    highAvailability: redisHighAvailability
    tags: tags
  }
}

// 4-4. Azure Managed Redis 用 Private Endpoint（snet-pe に配置し VNet 内からのみ接続許可）
//      @see https://learn.microsoft.com/ja-jp/azure/redis/how-to-private-link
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
      'redisEnterprise'
    ]
    privateDnsZoneName: 'privatelink.redis.azure.net'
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
    enableAppGatewayCertAccess: isTlsEnabled
    appGatewayIdentityPrincipalId: identity.outputs.appGatewayIdentityPrincipalId
    enableAutoCertRenewal: isAutoTls
    tlsCertificateName: tlsCertificateName
    postgresAdminPassword: postgresAdminPassword
    laravelAppKey: laravelAppKey
    msGraphClientSecret: msGraphClientSecret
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
    appUrl: appUrl
    laravelAppKeyVaultUri: keyVault.outputs.laravelAppKeyVaultUri
    healthCheckPath: healthCheckPath
    msGraphTenantId: msGraphTenantId
    msGraphClientId: msGraphClientId
    msGraphCredVaultUri: keyVault.outputs.msGraphCredVaultUri
    msGraphSenderAddress: msGraphSenderAddress
    mailFromName: mailFromName
  }
  // すべての Private Endpoint（名前解決含む）の準備が終わってから Container Apps を起動する
  dependsOn: [
    postgresqlPrivateEndpoint
    redisPrivateEndpoint
    keyVaultPrivateEndpoint
  ]
}

// 6-2. DB 定期バックアップジョブ（Container Apps Job: pg_dump | gzip → Blob db-backups）
//      ※ enableDbBackupJob = false の場合は作成をスキップ
//      @see infra/modules/db-backup-job.bicep
module dbBackupJob 'modules/db-backup-job.bicep' = if (enableDbBackupJob) {
  name: 'caj-dbbackup-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedEnvironmentId: containerApps.outputs.environmentId
    managedIdentityId: identity.outputs.id
    managedIdentityClientId: identity.outputs.clientId
    acrLoginServer: acr.outputs.loginServer
    cronExpression: dbBackupCronExpression
    postgresHost: postgresql.outputs.fqdn
    postgresDatabase: postgresql.outputs.databaseName
    postgresAdminLogin: postgresAdminLogin
    dbPasswordSecretUri: keyVault.outputs.dbCredSecretUri
    blobEndpoint: storage.outputs.blobEndpoint
    backupContainerName: storage.outputs.backupContainerName
    blobAccessTier: dbBackupBlobAccessTier
  }
  dependsOn: [
    postgresqlPrivateEndpoint
    keyVaultPrivateEndpoint
  ]
}

// 6-3. Let's Encrypt HTTP-01 証明書自動取得・更新セット（tlsMode = 'auto' 時のみ作成）
//      @see infra/modules/tls-cert-job.bicep
module tlsCertJob 'modules/tls-cert-job.bicep' = if (isAutoTls) {
  name: 'caj-cert-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    location: location
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    managedEnvironmentId: containerApps.outputs.environmentId
    managedIdentityId: identity.outputs.id
    managedIdentityPrincipalId: identity.outputs.principalId
    managedIdentityClientId: identity.outputs.clientId
    customDomain: customDomain
    acmeEmail: acmeEmail
    acmeUseStaging: acmeUseStaging
    keyVaultUri: keyVault.outputs.vaultUri
    tlsCertificateName: tlsCertificateName
    cronExpression: certRenewCronExpression
  }
  dependsOn: [
    keyVaultPrivateEndpoint
  ]
}

// 6-4. Application Gateway（外部アクセスを受け付け、tlsMode / enableStaticWebApp に応じて自動構成）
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
    tlsMode: tlsMode
    appGatewayIdentityId: identity.outputs.appGatewayIdentityId
    tlsCertKeyVaultUri: isTlsEnabled ? keyVault.outputs.tlsCertKeyVaultUri : ''
    acmeStorageBlobHost: isAutoTls ? tlsCertJob!.outputs.acmeStorageBlobHost : ''
    skuName: appGatewaySkuName
    wafMode: wafMode
    healthCheckPath: healthCheckPath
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
// Step 7: 監視・アラート（Azure Monitor Action Group + Metric / Health Alerts）
//   ※ alertEmails が空（[]）の場合は作成をスキップ
// =============================================================================
module alerts 'modules/alerts.bicep' = if (!empty(alertEmails)) {
  name: 'alerts-${namePrefix}-${environmentName}'
  scope: rg
  params: {
    namePrefix: namePrefix
    environmentName: environmentName
    tags: tags
    alertEmails: alertEmails
    appGatewayId: appGateway.outputs.id
    containerAppId: containerApps.outputs.appId
    dbBackupJobId: enableDbBackupJob ? dbBackupJob!.outputs.id : ''
    certRenewJobId: isAutoTls ? tlsCertJob!.outputs.jobId : ''
    postgresServerId: postgresql.outputs.id
    redisId: redis.outputs.id
    monthlyBudgetAmount: monthlyBudgetAmount
  }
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
output storageBackupContainerName string = storage.outputs.backupContainerName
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
output dbBackupJobName string = enableDbBackupJob ? dbBackupJob!.outputs.name : ''
output tlsMode string = tlsMode
output customDomain string = customDomain
output tlsCertJobName string = isAutoTls ? tlsCertJob!.outputs.jobName : ''
output alertActionGroupName string = !empty(alertEmails) ? alerts!.outputs.actionGroupName : ''
output monthlyBudgetName string = !empty(alertEmails) ? alerts!.outputs.budgetName : ''
output appGatewayPublicIp string = appGateway.outputs.publicIpAddress
