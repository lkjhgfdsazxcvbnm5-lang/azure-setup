// =============================================================================
// static-web-app.bicep — 静的フロントエンド配信（Static Web Apps）
// =============================================================================
// 【このファイルで作るもの】
//   フロントエンドの静的 Web App を配信する Static Web Apps を作成します。
//   ※ infra/main.bicepparam で enableStaticWebApp = false にすると作成をスキップします。
//
// 【ポイント】
//   ・直接のインターネット公開をオフにし、入口の Application Gateway 経由でのみ表示します
//   ・閉域接続（Private Endpoint）を使うため、プランは Standard を指定します
//   ・東日本リージョン非対応のため、本体は東アジア（eastasia）に配置します
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/static-web-apps/private-endpoint
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
// =============================================================================

@description('Static Web Apps の配置先リージョン（japaneast 非対応のため eastasia / westus2 等を指定）。')
param location string = 'eastasia'

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Static Web Apps の SKU 名（Private Endpoint 利用には Standard が必須）。')
@allowed([
  'Free'
  'Standard'
])
param skuName string = 'Standard'

@description('Static Web Apps に付与するタグ。')
param tags object

// -----------------------------------------------------------------------------
// Static Web Apps 本体
// リソース名: stapp-<prefix>-<env>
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
