// =============================================================================
// acr.bicep — Docker イメージ置き場（Azure Container Registry）
// =============================================================================
// 【このファイルで作るもの】
//   Laravel アプリの Docker イメージを保存する専用レジストリ（ACR）を作成し、
//   Container Apps からパスワードなしでイメージを取得できる権限（AcrPull）を付けます。
//
// 【ポイント】
//   ・Push（アップロード）: 開発 PC や CI/CD からユーザー名＋パスワードで docker push 可能
//   ・Pull（ダウンロード）: Container Apps は Managed Identity で自動認証するためパスワード不要
//   ・プラン目安: Basic（10GB）/ Standard（100GB）/ Premium（閉域化対応）
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/container-registry/container-registry-authentication-managed-identity
//   @see https://learn.microsoft.com/ja-jp/azure/container-registry/container-registry-rbac-built-in-roles-overview
// =============================================================================

@description('Azure Container Registry の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('コンテナレジストリに付与するタグ。')
param tags object

@description('ACR の SKU 名（Basic / Standard / Premium）。')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param skuName string = 'Standard'

@description('Docker Push 用に管理者ユーザー（キー認証）を有効にするかどうか。')
param adminUserEnabled bool = true

@description('Container Apps からパスワードレス Pull するための AcrPull ロール付与先プリンシパル ID。')
param managedIdentityPrincipalId string

// ACR 名は「英数字のみ・5〜50 文字・グローバルで一意」（ハイフン不可）
var acrName = take('cr${toLower(namePrefix)}${toLower(environmentName)}${uniqueString(resourceGroup().id)}', 50)

// Azure の組み込みロール「AcrPull」（イメージの読み取り専用権限）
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
