// =============================================================================
// static-web-app.bicep — Azure Static Web Apps（静的フロントエンド配信）
// =============================================================================
// 【役割】
//   React / Vue などの静的フロントエンドや静的アセットを配信するマネージドサービスです。
//
// 【本番向けの閉域化設定】
//   - Standard プラン + publicNetworkAccess: 'Disabled'
//     インターネットからの直接アクセス（*.azurestaticapps.net）を遮断し、
//     VNet 内の Private Endpoint 経由で Application Gateway (WAF_v2) 配下から
//     配信する完全閉域構成にします。
//
// 【リージョンの注意点】
//   Static Web Apps は japaneast（東日本）リージョンに非対応のため、
//   日本から最も近い対応リージョンである eastasia（東アジア）をデフォルトにしています。
// =============================================================================

@description('Azure region for Static Web Apps (japaneast is not supported; use eastasia, westus2, etc.).')
param location string = 'eastasia'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to the Static Web App.')
param tags object

// Static Web Apps 本体
// 命名規則（CAF）: stapp-<prefix>-<env>
resource staticWebApp 'Microsoft.Web/staticSites@2025-03-01' = {
  name: 'stapp-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  sku: {
    // Private Endpoint 対応のため Standard プランを使用（Free プランは閉域化不可）
    name: 'Standard'
    tier: 'Standard'
  }
  properties: {
    // 外部からの直アクセスを禁止し、Application Gateway → Private Endpoint 経由のみ許可
    publicNetworkAccess: 'Disabled'
  }
}

// defaultHostname は AppGW のバックエンド設定および Private DNS で使用するホスト名
output id string = staticWebApp.id
output name string = staticWebApp.name
output defaultHostname string = staticWebApp.properties.defaultHostname
