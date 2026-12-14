// =============================================================================
// log-analytics.bicep — ログの集約・検索基盤（Log Analytics）
// =============================================================================
// 【このファイルで作るもの】
//   Laravel アプリの出力ログや、Application Gateway のアクセスログ・WAF 検知ログを
//   1 か所にまとめて保存・検索できるワークスペースを作成します。
//
// 【ポイント】
//   ・デプロイ後は Azure Portal の「ログ」画面からアプリのエラーや通信履歴を検索できます
//   ・ワークスペースの作成自体は無料で、取り込んだログ容量と保持日数に応じて課金されます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/azure-monitor/logs/log-analytics-workspace-overview
// =============================================================================

@description('Log Analytics ワークスペースの配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('ログ保持日数（30〜730 日）。')
// ログを残す日数（30〜730 日で設定可能）
param retentionInDays int = 90

@description('Log Analytics ワークスペースに付与するタグ。')
param tags object

// -----------------------------------------------------------------------------
// Log Analytics ワークスペース本体
// リソース名: log-<prefix>-<env>
// -----------------------------------------------------------------------------
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-02-01' = {
  name: 'log-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    sku: {
      // 標準の従量課金プラン（ログ量に応じた課金）
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
  }
}

// - id         : Application Gateway の診断設定（workspaceId）へ渡す
// - name       : Container Apps 環境から existing 参照する際に使用
// - customerId : ワークスペース GUID（Container Apps の logAnalyticsConfiguration で使用）
output id string = logAnalytics.id
output name string = logAnalytics.name
output customerId string = logAnalytics.properties.customerId
