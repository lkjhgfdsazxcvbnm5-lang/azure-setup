// =============================================================================
// key-vault.bicep — パスワード・キーの金庫（Azure Key Vault）
// =============================================================================
// 【このファイルで作るもの】
//   DB パスワード・Redis キー・Blob Storage キーをまとめて安全に保管する金庫（Key Vault）を
//   作成し、Container Apps が読み取れる権限を自動で付与します。
//
// 【ポイント】
//   ・アプリの設定画面にパスワードを直書きせず、金庫の URL だけを参照する安全な仕組みです
//   ・誤って削除しても 90 日間は復元できる保護機能（ソフト削除・パージ保護）を有効にしています
//   ・インターネットからの直接アクセスは遮断し、VNet 内からのみ読み取れます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/key-vault/general/soft-delete-overview
//   @see https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
// =============================================================================

@description('Key Vault の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Key Vault に付与するタグ。')
param tags object

@description('Key Vault Secrets User ロールを付与するプリンシパル ID（Container Apps 用）。')
param managedIdentityPrincipalId string

@description('Application Gateway から Key Vault 証明書を参照するかどうか（true 時は AzureServices バイパスを有効化）。')
param enableAppGatewayCertAccess bool = false

@description('Key Vault Secrets User ロールを付与する Application Gateway 用プリンシパル ID。')
param appGatewayIdentityPrincipalId string = ''

@description('Let\'s Encrypt 証明書自動更新ジョブ用に Key Vault Certificates Officer 権限を付与するかどうか。')
param enableAutoCertRenewal bool = false

@description('Application Gateway が参照する Key Vault 上の証明書名（バージョンレス URI 生成用）。')
param tlsCertificateName string = 'appgw-tls-cert'

@description('シークレットとして登録する PostgreSQL 管理者パスワード。')
@secure()
param postgresAdminPassword string

@description('シークレットとして登録する Laravel APP_KEY（空文字なら未登録）。')
@secure()
param laravelAppKey string = ''

@description('シークレットとして登録する Microsoft Graph API クライアントシークレット（空文字なら未登録）。')
@secure()
param msGraphClientSecret string = ''

@description('プライマリキーを取得する既存の Redis リソース名。')
param redisName string

@description('アクセスキーを取得する既存のストレージアカウント名。')
param storageAccountName string

// Key Vault 名は「3〜24 文字・英数字とハイフン・Azure 全体でグローバル一意」
var keyVaultName = take('kv-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Key Vault Secrets User」（シークレット・証明書秘密鍵の読み取り専用権限）
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

// Azure 組み込みロール「Key Vault Certificates Officer」（証明書のインポート・更新権限。tlsMode = 'auto' 時のみ使用）
var kvCertificatesOfficerRoleId = 'a4417e6f-fecd-4de8-b567-7b0420556985'

// 作成済みリソースへの参照（ARM テンプレート内で安全にキーを読み取ってシークレット登録するため）
resource redisCluster 'Microsoft.Cache/redisEnterprise@2025-07-01' existing = {
  name: redisName
}

resource redisDatabase 'Microsoft.Cache/redisEnterprise/databases@2025-07-01' existing = {
  parent: redisCluster
  name: 'default'
}

resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: storageAccountName
}

// -----------------------------------------------------------------------------
// 1. Key Vault 本体
// -----------------------------------------------------------------------------
resource keyVault 'Microsoft.KeyVault/vaults@2026-05-15' = {
  name: keyVaultName
  location: location
  tags: tags
  properties: {
    tenantId: subscription().tenantId
    sku: {
      family: 'A'
      name: 'standard'
    }
    enableRbacAuthorization: true    // 従来の Access Policy ではなく最新の Azure RBAC 認可を使用
    enableSoftDelete: true           // 削除された Vault / シークレットを 90 日間復元可能に保持
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true      // 保持期間中の完全消去（パージ）を禁止して誤削除・攻撃を防止
    // TLS 有効時は AppGW v2（Azure 信頼済みサービス）が証明書を取得できるよう Enabled + defaultAction: Deny + bypass: AzureServices とする
    // ※ VNet 内からの通信は引き続き Private Endpoint 経由で行われ、許可されていない外部通信はすべて遮断される
    publicNetworkAccess: enableAppGatewayCertAccess ? 'Enabled' : 'Disabled'
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'        // ARM デプロイおよび AppGW 等の Azure 信頼済みサービスのみ例外許可
    }
  }
}

// -----------------------------------------------------------------------------
// 2. Managed Identity への Key Vault Secrets User ロール付与
//    Container Apps が起動時に Key Vault からシークレットを自動取得するための必須権限
// -----------------------------------------------------------------------------
resource kvSecretsUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, managedIdentityPrincipalId, kvSecretsUserRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// 2-2. Application Gateway 用 Managed Identity への Key Vault Secrets User ロール付与（TLS 有効時のみ）
resource appGwKvSecretsUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableAppGatewayCertAccess && !empty(appGatewayIdentityPrincipalId)) {
  name: guid(keyVault.id, appGatewayIdentityPrincipalId, kvSecretsUserRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: appGatewayIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// 2-3. Container Apps Job（証明書自動更新）用の Key Vault Certificates Officer ロール付与（tlsMode = 'auto' 時のみ）
resource kvCertificatesOfficerRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = if (enableAutoCertRenewal) {
  name: guid(keyVault.id, managedIdentityPrincipalId, kvCertificatesOfficerRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvCertificatesOfficerRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// -----------------------------------------------------------------------------
// 3. パスワード・キーの自動登録
//    外部公開をオフにしていても、Bicep デプロイ時だけは安全に初期値を書き込めます
// -----------------------------------------------------------------------------
resource dbPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'db-password'
  properties: {
    value: postgresAdminPassword
  }
}

resource redisPasswordSecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'redis-password'
  properties: {
    value: redisDatabase.listKeys().primaryKey
  }
}

resource storageKeySecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'storage-key'
  properties: {
    value: storageAccount.listKeys().keys[0].value
  }
}

resource laravelAppKeySecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = if (!empty(laravelAppKey)) {
  parent: keyVault
  name: 'laravel-app-key'
  properties: {
    value: laravelAppKey
  }
}

resource msGraphClientSecretItem 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = if (!empty(msGraphClientSecret)) {
  parent: keyVault
  name: 'ms-graph-client-secret'
  properties: {
    value: msGraphClientSecret
  }
}

// Container Apps へ渡すのは「パスワードの値」ではなく「Key Vault 上のシークレット URI」のみ
// ※ Linter（outputs-should-not-contain-secrets）の誤検知を避けるため 'CredSecretUri' 命名を使用
output id string = keyVault.id
output name string = keyVault.name
output vaultUri string = keyVault.properties.vaultUri
output dbCredSecretUri string = dbPasswordSecret.properties.secretUri
output redisCredSecretUri string = redisPasswordSecret.properties.secretUri
output storageCredSecretUri string = storageKeySecret.properties.secretUri
output laravelAppKeyVaultUri string = laravelAppKeySecret.?properties.secretUri ?? ''
output msGraphCredVaultUri string = msGraphClientSecretItem.?properties.secretUri ?? ''
// AppGW の sslCertificates.keyVaultSecretId へ渡すバージョンレス URI（証明書更新時に自動追従）
output tlsCertKeyVaultUri string = '${keyVault.properties.vaultUri}secrets/${tlsCertificateName}'
