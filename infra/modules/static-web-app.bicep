// =============================================================================
// static-web-app.bicep — Azure Static Web Apps（Svelte フロントエンド配信）
// =============================================================================
// @summary Svelte でビルドした静的フロントエンドを配信する Static Web Apps を作成する。
//          Application Gateway (WAF_v2) のルート（/*）配下に配置し、直接アクセスを遮断する。
//
// @see Azure Static Web Apps でのプライベート エンドポイントの構成:
//      https://learn.microsoft.com/ja-jp/azure/static-web-apps/private-endpoint
// @see プライベート DNS ゾーン値（staticSites / privatelink.azurestaticapps.net）:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
//
// @note 【閉域化（Private Endpoint）の挙動と注意点】
//       - Standard プラン必須（Free プランでは Private Endpoint を構成できない）
//       - publicNetworkAccess: 'Disabled' + Private Endpoint を構成すると、
//         インターネットから *.azurestaticapps.net へ直接アクセスしても 403 になる
//       - Application Gateway からは HTTPS（443）+ 正しい Host ヘッダーで通信する必要がある
//       - Private Endpoint 有効時は VNet リージョン経由の配信となる（グローバル CDN 配信は無効化）
//
// @note 【リージョン制約】
//       Static Web Apps のリソース配置は japaneast 非対応のため eastasia を使用。
//       Private Endpoint 自体は VNet と同じ japaneast に作成するため通信に問題はない。
// =============================================================================

@description('Azure region for Static Web Apps (japaneast is not supported; use eastasia, westus2, etc.).')
param location string = 'eastasia'

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Static Web Apps SKU name (Standard is required for Private Endpoint).')
@allowed([
  'Free'
  'Standard'
])
param skuName string = 'Standard'

@description('Tags applied to the Static Web App.')
param tags object

// -----------------------------------------------------------------------------
// Static Web Apps 本体
// 命名規則（CAF）: stapp-<prefix>-<env>
// -----------------------------------------------------------------------------
resource staticWebApp 'Microsoft.Web/staticSites@2025-03-01' = {
  name: 'stapp-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  sku: {
    // 本番向けの Standard プラン（Private Endpoint・SLA・カスタムドメイン対応）
    name: skuName
    tier: skuName
  }
  properties: {
    // インターネットからの直接アクセスを完全遮断（AppGW → Private Endpoint 経由のみ許可）
    publicNetworkAccess: 'Disabled'
  }
}

// defaultHostname（例: xxxx.azurestaticapps.net）は AppGW のバックエンド FQDN として使用
output id string = staticWebApp.id
output name string = staticWebApp.name
output defaultHostname string = staticWebApp.properties.defaultHostname
