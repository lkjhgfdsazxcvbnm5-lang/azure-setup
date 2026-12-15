// =============================================================================
// storage.bicep — 画像・ファイル保存先（Blob Storage）
// =============================================================================
// 【このファイルで作るもの】
//   Laravel アプリからアップロードされる画像・PDF・添付ファイルを保存する
//   Storage Account と、初期コンテナ（uploads / db-backups）および
//   DB バックアップ用ライフサイクル管理（Cool / Cold 階層移動・任意で自動削除）ポリシーを作成します。
//
// 【ポイント】
//   ・インターネットからの直接アクセスを遮断し、VNet Service Endpoint（snet-aca）からのみ接続できます
//   ・通信はすべて HTTPS（TLS 1.2 以上）を強制し、匿名公開もオフにしています
//   ・Container Apps の Managed Identity へ読み書き権限も自動で付与します
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/storage/common/storage-network-security-virtual-networks
//   @see https://learn.microsoft.com/ja-jp/azure/virtual-network/virtual-network-service-endpoints-overview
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

@description('DB バックアップを保存する Blob コンテナー名。')
param backupContainerName string = 'db-backups'

@description('db-backups コンテナー内のバックアップを Cool 層へ自動移動するまでの日数（0 で無効）。')
@minValue(0)
param backupTierToCoolDays int = 0

@description('db-backups コンテナー内のバックアップを Cold 層へ自動移動するまでの日数（0 で無効）。')
@minValue(0)
param backupTierToColdDays int = 0

@description('db-backups コンテナー内のバックアップを自動削除するまでの保持日数（0 で自動削除なし）。')
@minValue(0)
param backupRetentionDays int = 0

@description('ストレージアカウントの SKU 名（Standard_LRS / Standard_ZRS / Standard_GRS）。')
@allowed([
  'Standard_LRS'
  'Standard_ZRS'
  'Standard_GRS'
])
param skuName string = 'Standard_ZRS'

@description('Storage Blob Data Contributor ロールを付与するプリンシパル ID。')
param managedIdentityPrincipalId string

@description('Blob Storage への接続を許可する VNet サブネットのリソース ID（Service Endpoint 有効化済み）。')
param allowedSubnetId string

// Storage Account 名は「英小文字と数字のみ・3〜24 文字・Azure 全体でグローバル一意」の制約あり
// ハイフン不可のため uniqueString(resourceGroup().id) を使って 24 文字以内に自動生成する
var storageAccountName = take('st${toLower(namePrefix)}${uniqueString(resourceGroup().id)}', 24)

// Azure 組み込みロール「Storage Blob Data Contributor」（Blob コンテナ・データの読み書き削除権限）
var blobDataContributorRoleId = 'ba92f5b4-2d11-453d-a403-e96b0029c9fe'

// ライフサイクル管理アクション（Cool 移動 / Cold 移動 / 自動削除）のいずれかが有効か判定
var hasLifecycleAction = backupTierToCoolDays > 0 || backupTierToColdDays > 0 || backupRetentionDays > 0

// -----------------------------------------------------------------------------
// 1. Storage Account 本体（汎用 v2）
// -----------------------------------------------------------------------------
resource storageAccount 'Microsoft.Storage/storageAccounts@2025-01-01' = {
  name: storageAccountName
  location: location
  tags: tags
  kind: 'StorageV2'
  sku: {
    name: skuName
  }
  properties: {
    minimumTlsVersion: 'TLS1_2'      // TLS 1.0 / 1.1 を拒否
    allowBlobPublicAccess: false     // コンテナや Blob への匿名 URL 公開をアカウント単位で禁止
    supportsHttpsTrafficOnly: true   // HTTP を禁止し HTTPS 通信のみ強制
    publicNetworkAccess: 'Enabled'   // VNet Service Endpoint 規則を適用するため Enabled（defaultAction: 'Deny' で他を遮断）
    networkAcls: {
      defaultAction: 'Deny'          // 許可サブネット以外の通信はすべて拒否
      bypass: 'AzureServices'        // Azure 内部の信頼済みバックエンド（診断・バックアップ等）のみ例外許可
      virtualNetworkRules: [
        {
          id: allowedSubnetId
          action: 'Allow'
        }
      ]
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
// 4. DB バックアップ保存用 Blob コンテナ
// -----------------------------------------------------------------------------
resource backupContainer 'Microsoft.Storage/storageAccounts/blobServices/containers@2025-01-01' = {
  parent: blobService
  name: backupContainerName
  properties: {
    publicAccess: 'None'
  }
}

// -----------------------------------------------------------------------------
// 5. ライフサイクル管理ポリシー（db-backups の階層移動・任意で自動削除）
// -----------------------------------------------------------------------------
resource managementPolicy 'Microsoft.Storage/storageAccounts/managementPolicies@2025-01-01' = if (hasLifecycleAction) {
  parent: storageAccount
  name: 'default'
  properties: {
    policy: {
      rules: [
        {
          name: 'manage-db-backups-lifecycle'
          type: 'Lifecycle'
          enabled: true
          definition: {
            filters: {
              blobTypes: [
                'blockBlob'
              ]
              prefixMatch: [
                '${backupContainerName}/'
              ]
            }
            actions: {
              baseBlob: {
                ...(backupTierToCoolDays > 0
                  ? {
                      tierToCool: {
                        daysAfterModificationGreaterThan: backupTierToCoolDays
                      }
                    }
                  : {})
                ...(backupTierToColdDays > 0
                  ? {
                      tierToCold: {
                        daysAfterModificationGreaterThan: backupTierToColdDays
                      }
                    }
                  : {})
                ...(backupRetentionDays > 0
                  ? {
                      delete: {
                        daysAfterModificationGreaterThan: backupRetentionDays
                      }
                    }
                  : {})
              }
            }
          }
        }
      ]
    }
  }
}

// -----------------------------------------------------------------------------
// 6. Managed Identity へのアクセス権限付与
//    同じ組み合わせなら毎回同じ ID になるよう guid() を使い、再デプロイ時の重複エラーを防ぎます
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
output backupContainerName string = backupContainer.name
