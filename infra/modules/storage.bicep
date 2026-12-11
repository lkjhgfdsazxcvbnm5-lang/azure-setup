// =============================================================================
// storage.bicep — Azure Storage Account / Blob Storage（ファイル保存基盤）
// =============================================================================
// @summary Laravel アプリからアップロードされる画像・PDF・添付ファイル等を保存する
//          Blob Storage と初期コンテナ（uploads）を完全閉域構成で作成する。
//
// @see Azure Storage のプライベート エンドポイントを使用する:
//      https://learn.microsoft.com/ja-jp/azure/storage/common/storage-private-endpoints
// @see Azure Storage の仮想ネットワーク規則とファイアウォール:
//      https://learn.microsoft.com/ja-jp/azure/storage/common/storage-network-security-virtual-networks
// @see Private Endpoint の DNS ゾーン値（blob / privatelink.blob.core.windows.net）:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
//
// @note 【本番向けのセキュリティ＆可用性設定】
//       - Standard_ZRS（ゾーン冗長）: 同一リージョン内の 3 つの可用性ゾーンへ同期複製
//         ※ 検証時に最安にしたい場合は 'Standard_LRS' に変更可能
//       - publicNetworkAccess: 'Disabled' + networkAcls.defaultAction: 'Deny'
//         → インターネットからの直アクセスを完全遮断（Private Endpoint 経由のみ）
//       - RBAC（Storage Blob Data Contributor）を Container Apps の Managed Identity へ自動付与
//         → アクセスキー方式（Key Vault 経由）だけでなく、将来の完全キーレス接続にも対応
// =============================================================================

@description('ストレージアカウントの配置先リージョン。')
param location string

@description('グローバル一意なストレージアカウント名を生成するための短いプレフィックス。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('ストレージアカウントに付与するタグ。')
param tags object

@description('初期作成する Blob コンテナー名。')
// Laravel 側の AZURE_STORAGE_CONTAINER 環境変数と自動で一致させる
param containerName string = 'uploads'

@description('ストレージアカウントの SKU 名（本番は Standard_ZRS、検証は Standard_LRS 推奨）。')
@allowed([
  'Standard_LRS'
  'Standard_ZRS'
  'Standard_GRS'
])
param skuName string = 'Standard_ZRS'

@description('Storage Blob Data Contributor ロールを付与するプリンシパル ID。')
param managedIdentityPrincipalId string

// Storage Account 名は「英小文字と数字のみ・3〜24 文字・Azure 全体でグローバル一意」の制約あり
// ハイフン不可のため uniqueString(resourceGroup().id) を使って 24 文字以内に自動生成する
var storageAccountName = take('st${toLower(namePrefix)}${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Storage Blob Data Contributor」（Blob コンテナ・データの読み書き削除権限）
var blobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// -----------------------------------------------------------------------------
// 1. Storage Account 本体（汎用 v2）
// -----------------------------------------------------------------------------
resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' = {
  name: storageAccountName
  location: location
  tags: tags
  kind: 'StorageV2' // Private Endpoint 利用には StorageV2 が必須
  sku: {
    name: skuName
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'      // TLS 1.0 / 1.1 を拒否
    allowBlobPublicAccess: false     // コンテナや Blob への匿名 URL 公開をアカウント単位で禁止
    supportsHttpsTrafficOnly: true   // HTTP を禁止し HTTPS 通信のみ強制
    publicNetworkAccess: 'Disabled'  // パブリックエンドポイント経由の通信を完全遮断
    networkAcls: {
      defaultAction: 'Deny'          // 明示許可のない通信はすべて拒否
      bypass: 'AzureServices'        // Azure 内部の信頼済みバックエンド（診断・バックアップ等）のみ例外許可
    }
  }
}

// -----------------------------------------------------------------------------
// 2. Blob サービス設定（固定名 'default'）
// -----------------------------------------------------------------------------
resource blobService 'Microsoft.Storage/storageAccounts/blobServices@2025-01-01' = {
  parent: storageAccount
  name: 'default'
}

// -----------------------------------------------------------------------------
// 3. 初期 Blob コンテナ（アップロードファイル保存先）
// -----------------------------------------------------------------------------
resource blobContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobService
  name: containerName
  properties: {
    // 匿名読み取り不可（認証済みアプリ経由のみアクセス許可）
    publicAccess: 'None'
  }
}

// -----------------------------------------------------------------------------
// 4. Managed Identity への RBAC ロール割り当て
//    name に guid(対象リソースID, 付与先ID, ロールID) を使うことで、
//    何度再デプロイしても同じ割り当て ID になり冪等性（重複エラー防止）が保たれる
// -----------------------------------------------------------------------------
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
// Laravel の AZURE_STORAGE_URL に渡すエンドポイント（例: https://stxxxx.blob.core.windows.net/）
output blobEndpoint string = storageAccount.properties.primaryEndpoints.blob
output containerName string = blobContainer.name
