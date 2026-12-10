// =============================================================================
// key-vault.bicep — Azure Key Vault（パスワード・API キーの金庫）
// =============================================================================
// 【役割】
//   DB パスワード・Redis アクセスキー・Blob Storage アクセスキーを
//   暗号化して一元管理する「クラウド上の金庫」を構築します。
//
// 【なぜ Key Vault を挟むのか？】
//   Container Apps にパスワードを直接書き込むのではなく、Key Vault に保管して
//   Container Apps から「URI 参照（Managed Identity 認証）」で読み取ることで、
//   1) 機密情報の変更・ローテーションが 1 か所で完結する
//   2) アクセス監査ログが残る
//   3) コードや設定ファイルに平文キーを一切残さずに済む
//
// 【本番向けの保護設定】
//   - RBAC 認可（Access Policy ではなく最新の Azure RBAC 方式）
//   - パブリックアクセス遮断（VNet の Private Endpoint 経由のみ）
//   - 論理削除（90日）＋ パージ保護有効（誤操作や攻撃による即時完全削除を防止）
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

// Key Vault 名は「3〜24文字・グローバルで一意」（パージ保護有効時は削除後 90 日間同名再利用不可）
var keyVaultName = take('kv-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Key Vault Secrets User」（シークレットの読み取り専用権限）の固定 GUID
var kvSecretsUserRoleId = '4633458b-17de-408a-b874-0445c86b69e6'

// 作成済みの Redis / Storage Account を参照（キーを安全に取得して Key Vault へ自動登録するため）
resource redis 'Microsoft.Cache/redis@2024-11-01' existing = {
  name: redisName
}

resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' existing = {
  name: storageAccountName
}

// 1. Key Vault 本体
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
    enableRbacAuthorization: true    // RBAC によるきめ細かい権限管理を有効化
    enableSoftDelete: true           // 削除しても 90 日間は復元可能
    softDeleteRetentionInDays: 90
    enablePurgeProtection: true      // 90 日経過前の強制完全削除を禁止（本番推奨）
    publicNetworkAccess: 'Disabled'  // インターネットからの直接アクセスを遮断
    networkAcls: {
      defaultAction: 'Deny'
      bypass: 'AzureServices'        // ARM デプロイ等の Azure 内部基盤からはアクセス許可
    }
  }
}

// 2. Container Apps の Managed Identity にシークレット読み取り権限を付与
resource kvSecretsUserRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(keyVault.id, managedIdentityPrincipalId, kvSecretsUserRoleId)
  scope: keyVault
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', kvSecretsUserRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

// 3. 各種シークレットの自動登録（ARM コントロールプレーン経由で安全に書き込まれます）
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

// Container Apps へ渡すのは「シークレットの値」ではなく「Key Vault 上の参照先 URI」のみ
output id string = keyVault.id
output name string = keyVault.name
output vaultUri string = keyVault.properties.vaultUri
output dbCredSecretUri string = dbPasswordSecret.properties.secretUri
output redisCredSecretUri string = redisPasswordSecret.properties.secretUri
output storageCredSecretUri string = storageKeySecret.properties.secretUri
