// =============================================================================
// log-analytics.bicep — Log Analytics ワークスペース（ログの集約・検索基盤）
// =============================================================================
// 【役割】
//   Container Apps の標準出力ログ（Laravel の LOG_CHANNEL=stderr）や、
//   Application Gateway のアクセスログ・WAF 検知ログを 1 か所に集約します。
//   障害調査やアクセス解析は Azure Portal の「ログ（KQL クエリ）」から行えます。
// =============================================================================

@description('Azure region for the Log Analytics workspace.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Log retention period in days.')
// 本番想定のため 90 日間保持（デフォルトの 30 日より長めに設定）
param retentionInDays int = 90

@description('Tags applied to the Log Analytics workspace.')
param tags object

// Log Analytics ワークスペース本体
// 命名規則（CAF）: log-<prefix>-<env>
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-02-01' = {
  name: 'log-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    sku: {
      // 現在の標準従量課金プラン（取り込んだデータ量に応じた課金）
      name: 'PerGB2018'
    }
    retentionInDays: retentionInDays
  }
}

// - id         : Application Gateway の診断設定（送信先）で使用
// - name       : Container Apps 環境からワークスペースを参照する際に使用
// - customerId : ワークスペース固有の GUID（エージェント接続等で利用）
output id string = logAnalytics.id
output name string = logAnalytics.name
output customerId string = logAnalytics.properties.customerId
