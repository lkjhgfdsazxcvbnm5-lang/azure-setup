// =============================================================================
// storage.bicep — Azure Storage Account / Blob Storage（ファイル保存基盤）
// =============================================================================
// 【役割】
//   Laravel アプリからアップロードされた画像・PDF・添付ファイルなどを
//   永続保存するための Blob Storage と初期コンテナ（uploads）を作成します。
//
// 【本番向けのセキュリティ＆可用性設定】
//   - Standard_ZRS（ゾーン冗長）: 同一リージョン内の複数データセンターに自動複製
//   - パブリックアクセス完全禁止: 匿名アクセスも外部ネットワークアクセスも無効化し、
//                                 VNet の Private Endpoint 経由のみに限定
//   - RBAC 権限自動付与         : Container Apps の Managed Identity に
//                                 「Storage Blob Data Contributor」を付与（将来のキーレス接続にも対応）
// =============================================================================

@description('Azure region for the storage account.')
param location string

@description('Short prefix used to construct the globally unique storage account name.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Tags applied to the storage account.')
param tags object

@description('Name of the default Blob container.')
param containerName string = 'uploads'

@description('Storage account SKU name.')
param skuName string = 'Standard_ZRS'

@description('Principal ID granted Storage Blob Data Contributor role.')
param managedIdentityPrincipalId string

// Storage Account 名は「英小文字と数字のみ・3〜24文字・グローバルで一意」という厳しい制約があるため
// uniqueString() を使って一意かつ 24 文字以内に収まるよう自動生成します
var storageAccountName = take('st${toLower(namePrefix)}${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Storage Blob Data Contributor」（Blob の読み書き・削除権限）の固定 GUID
var blobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// 1. Storage Account 本体
resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' = {
  name: storageAccountName
  location: location
  tags: tags
  kind: 'StorageV2' // 汎用 v2（標準）
  sku: {
    name: skuName
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'      // 古い TLS 1.0/1.1 を拒否
    allowBlobPublicAccess: false     // コンテナや Blob の URL 公開を禁止
    supportsHttpsTrafficOnly: true   // HTTP 通信を禁止し HTTPS のみ許可
    publicNetworkAccess: 'Disabled'  // インターネットからのアクセスを完全遮断（Private Endpoint のみ許可）
    networkAcls: {
      defaultAction: 'Deny'          // デフォルトですべて拒否
      bypass: 'AzureServices'        // 信頼された Azure バックエンドサービスのみ例外許可
    }
  }
}

// 2. Blob サービス設定（固定名 'default'）
resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2025-01-01' = {
  parent: storageAccount
  name: 'default'
}

// 3. 初期 Blob コンテナ（Laravel のアップロード先など）
resource blobContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobService
  name: containerName
  properties: {
    publicAccess: 'None' // 認証なしの外部閲覧を禁止
  }
}

// 4. Managed Identity への RBAC ロール割り当て
//    guid() に (対象リソースID, 付与先ID, ロールID) を渡すことで、再デプロイ時も同じ名前になり冪等性を保てます
resource blobRoleAssignment 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(storageAccount.id, managedIdentityPrincipalId, blobDataContributorRoleId)
  scope: storageAccount
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', blobDataContributorRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output name string = storageAccount.name
output id string = storageAccount.id
output blobEndpoint string = storageAccount.properties.primaryEndpoints.blob
output containerName string = blobContainer.name
