// =============================================================================
// acr.bicep — Azure Container Registry（プライベート Docker イメージ置き場）
// =============================================================================
// @summary Apache + PHP + Laravel の Docker イメージを格納するプライベートレジストリを作成し、
//          Container Apps からのパスワードレス Pull 権限（AcrPull）を自動付与する。
//
// @see ACR のマネージド ID 認証（パスワードレス Pull）:
//      https://learn.microsoft.com/ja-jp/azure/container-registry/container-registry-authentication-managed-identity
// @see Azure Container Registry の組み込みロール概要（AcrPull / AcrPush）:
//      https://learn.microsoft.com/ja-jp/azure/container-registry/container-registry-rbac-built-in-roles-overview
//
// @note 【Push と Pull の認証分離】
//       - 開発者・CI からの docker push:
//         adminUserEnabled: true により、ユーザー名＆パスワード（キー）で
//         `docker login` / `docker push` を手軽に実行可能（scripts/show-outputs.sh で表示）。
//       - Container Apps からの docker pull:
//         Managed Identity に「AcrPull」（読み取り専用）ロールを付与しているため、
//         Container Apps 側に ACR パスワードを持たずに安全にイメージを取り込める。
//
// @note 【SKU の選び方】
//       - Standard: 100 GB ストレージ・本番向け帯域（デフォルト）
//       - Basic   : 10 GB・検証向け最安
//       - Premium : ACR 自体も Private Endpoint で完全閉域化したい場合に必要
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

@description('ACR SKU name (Basic, Standard, or Premium).')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param skuName string = 'Standard'

@description('Enable admin user so Docker can push using registry username/password.')
param adminUserEnabled bool = true

@description('Principal ID granted AcrPull role for passwordless pull from Container Apps.')
param managedIdentityPrincipalId string

// ACR 名は「英数字のみ・5〜50 文字・グローバルで一意」（ハイフン不可）
var acrName = take('cr${toLower(namePrefix)}${toLower(environmentName)}${uniqueString(resourceGroup().id)}', 50)

// Azure 組み込みロール「AcrPull」（イメージとタグの読み取り専用データプレーン権限）
// @see https://learn.microsoft.com/ja-jp/azure/container-registry/container-registry-rbac-built-in-roles-overview
var acrPullRoleId = '7f951dda-4ed3-4680-a7ca-43fe172d538d'

// -----------------------------------------------------------------------------
// 1. Azure Container Registry 本体
// -----------------------------------------------------------------------------
resource acr 'Microsoft.ContainerRegistry/registries@2025-04-01' = {
  name: acrName
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  properties: {
    // 開発PCからユーザー名・パスワードで docker login できるように有効化
    adminUserEnabled: adminUserEnabled
  }
}

// -----------------------------------------------------------------------------
// 2. Managed Identity への AcrPull ロール割り当て
//    Container Apps が起動・更新時に ACR からイメージを自動 Pull できるようにする
// -----------------------------------------------------------------------------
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
// 例: crazsetupprodxxxx.azurecr.io（docker tag / push や Container Apps の registry 指定に使用）
output loginServer string = acr.properties.loginServer
