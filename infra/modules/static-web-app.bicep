// =============================================================================
// static-web-app.bicep — Azure Static Web Apps（静的フロントエンド配信）
// =============================================================================
// 【役割】
//   React / Vue / Next.js（静的出力）や LP などの静的フロントエンドを
//   グローバル CDN ＋ 自動 HTTPS 付きで配信するマネージドサービスです。
//
// 【リージョンの注意点】
//   Static Web Apps は japaneast（東日本）リージョンに非対応のため、
//   日本から最も近い対応リージョンである eastasia（東アジア）をデフォルトにしています。
//   ※ 実際のコンテンツ配信自体はグローバルエッジ（CDN）から行われます。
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
    // 本番向けの Standard プラン（SLA 保証・カスタム認証・バックエンド連携対応）
    // ※ 検証だけなら 'Free' に下げると無料枠で使えます
    name: 'Standard'
    tier: 'Standard'
  }
  properties: {}
}

// defaultHostname は自動発行される公開 URL（例: xxxx.azurestaticapps.net）
output id string = staticWebApp.id
output name string = staticWebApp.name
output defaultHostname string = staticWebApp.properties.defaultHostname
