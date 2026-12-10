// =============================================================================
// key-vault.bicep — Azure Key Vault（パスワード・アクセスキーの金庫）
// =============================================================================
// @summary DB パスワード・Redis プライマリキー・Blob Storage アクセスキーを一元保管し、
//          Container Apps の Managed Identity へ読み取り専用 RBAC 権限を付与する。
//
// @see Azure Key Vault のソフト削除とパージ保護:
//      https://learn.microsoft.com/ja-jp/azure/key-vault/general/soft-delete-overview
// @see Container Apps からの Key Vault シークレット参照:
//      https://learn.microsoft.com/ja-jp/azure/container-apps/manage-secrets
// @see Private Endpoint の DNS ゾーン値（vault / privatelink.vaultcore.azure.net）:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
//
// @note 【なぜ Key Vault 経由で Container Apps に渡すのか？】
//       Container Apps にパスワードを直書きすると、ローテーション時に再デプロイが必要になり
//       監査ログも追いづらい。Key Vault に集約して URI 参照することで、
//       1) 機密情報のライフサイクル管理を 1 か所に集約できる
//       2) 誰がいつシークレットを読んだかの監査ログが残る
//       3) テンプレート・環境変数に平文キーを一切残さない
//
// @note 【パージ保護（enablePurgeProtection: true）の注意点】
//       本番セキュリティのベストプラクティスとして有効化しているが、
//       Resource Group を削除しても 90 日間は同じ Key Vault 名を再利用できない。
//       本テンプレートでは uniqueString(resourceGroup().id) を使うため別 RG なら衝突しない。
// =============================================================================

@description('Azure region for Key Vault.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Key Vault.')
param tags object

@description('Principal ID granted Key Vault Secrets User role.')
param managedIdentityPrincipalId string

@description('PostgreSQL administrator password to store as secret.')
@secure()
param postgresAdminPassword string

@description('Existing Redis cache name to read primary key.')
param redisName string

@description('Existing Storage account name to read primary key.')
param storageAccountName string

// Key Vault 名は「3〜24 文字・英数字とハイフン・Azure 全体でグローバル一意」
var keyVaultName = take('kv-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Key Vault Secrets User」（シークレットの値の読み取り専用権限）
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

// 作成済みリソースへの参照（ARM テンプレート内で安全にキーを読み取ってシークレット登録するため）
resource redis 'Microsoft.Cache/redis@2024-11-01' existing = {
  name: redisName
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
    publicNetworkAccess: 'Disabled'  // インターネットからの直接アクセスを完全遮断（Private Endpoint 経由のみ）
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'        // ARM デプロイ等の Azure 内部基盤からの操作のみ許可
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

// -----------------------------------------------------------------------------
// 3. 各種シークレットの自動登録
//    publicNetworkAccess: 'Disabled' でも、Bicep（ARM コントロールプレーン）経由での
//    シークレット書き込みは正常に実行される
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
    value: redis.listKeys().primaryKey
  }
}

resource storageKeySecret 'Microsoft.KeyVault/vaults/secrets@2026-05-15' = {
  parent: keyVault
  name: 'storage-key'
  properties: {
    value: storageAccount.listKeys().keys[0].value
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
