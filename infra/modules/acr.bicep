// =============================================================================
// acr.bicep — Azure Container Registry（プライベート Docker イメージ置き場）
// =============================================================================
// 【役割】
//   自分でビルドした Apache + PHP + Laravel の Docker イメージをプッシュして
//   保管しておくプライベートレジストリを作成します。
//
// 【プッシュとプル（取り込み）の認証設計】
//   - ローカル PC / CI からの docker push:
//     adminUserEnabled: true により、ユーザー名・パスワード（キー）で簡単に
//     docker login & docker push できます（scripts/show-outputs.sh で確認可能）。
//   - Container Apps からのイメージ取得（Pull）:
//     Managed Identity に「AcrPull」ロールを付与しているため、
//     Container Apps 側はパスワード管理不要（パスワードレス）で安全にイメージを取得します。
// =============================================================================

@description('Azure region for Azure Container Registry.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to the container registry.')
param tags object

@description('Enable admin user so Docker can push using registry username/password.')
param adminUserEnabled bool = true

@description('Principal ID granted AcrPull role for passwordless pull from Container Apps.')
param managedIdentityPrincipalId string

// ACR 名は「英数字のみ・5〜50文字・グローバルで一意」（ハイフン不可）
var acrName = take('cr${toLower(namePrefix)}${toLower(environmentName)}${uniqueString(resourceGroup().id)}', 50)

// Azure 組み込みロール「AcrPull」（コンテナイメージの読み取り専用権限）の固定 GUID
var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d'

// 1. Azure Container Registry 本体
resource acr 'Microsoft.ContainerRegistry/registries@2025-04-01' = {
  name: acrName
  location: location
  tags: tags
  sku: {
    // 本番向けの Standard プラン（100 GB ストレージ・高帯域）
    // ※ ACR 自体も Private Endpoint で閉域化したい場合は 'Premium' が必要です
    name: 'Standard'
  }
  properties: {
    adminUserEnabled: adminUserEnabled
  }
}

// 2. Container Apps の Managed Identity に AcrPull ロールを自動付与
resource acrPullRole 'Microsoft.Authorization/roleAssignments@2022-04-01' = {
  name: guid(acr.id, managedIdentityPrincipalId, acrPullRoleId)
  scope: acr
  properties: {
    roleDefinitionId: subscriptionResourceId('Microsoft.Authorization/roleDefinitions', acrPullRoleId)
    principalId: managedIdentityPrincipalId
    principalType: 'ServicePrincipal'
  }
}

output id string = acr.id
output name string = acr.name
// docker login / docker push / Container Apps のイメージ指定に使うサーバー名（例: crxxxx.azurecr.io）
output loginServer string = acr.properties.loginServer
