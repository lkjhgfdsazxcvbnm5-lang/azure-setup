// =============================================================================
// log-analytics.bicep — Log Analytics ワークスペース（ログ集約・検索基盤）
// =============================================================================
// @summary Container Apps（Laravel の標準エラー出力ログ）や Application Gateway
//          （アクセスログ・パフォーマンスログ・WAF 検知ログ）を集約する監視基盤を作成する。
//
// @see Log Analytics ワークスペースの概要:
//      https://learn.microsoft.com/ja-jp/azure/azure-monitor/logs/log-analytics-workspace-overview
//
// @note 【確認方法（デプロイ後）】
//       Azure Portal でこのワークスペースを開き「ログ」画面から KQL クエリを実行できる。
//       - Container Apps の標準出力 : `ContainerAppConsoleLogs_CL` テーブル
//       - AppGW のアクセス・WAF ログ: `AzureDiagnostics` テーブル
//
// @note 【課金】
//       ワークスペース作成自体は無料。取り込んだログ容量（GB）と、
//       31 日を超えるデータ保持期間に対して従量課金される。
//       検証時にコストを下げたい場合は retentionInDays を 30 に変更する。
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
// 対話型データ保持期間（30〜730 日で指定可能。本番想定のため 90 日に設定）
param retentionInDays int = 90

@description('Tags applied to the Log Analytics workspace.')
param tags object

// -----------------------------------------------------------------------------
// Log Analytics ワークスペース本体
// 命名規則（CAF）: log-<prefix>-<env>
// -----------------------------------------------------------------------------
resource logAnalytics 'Microsoft.OperationalInsights/workspaces@2025-02-01' = {
  name: 'log-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    sku: {
      // 現行の標準従量課金モデル（GB あたりの取り込み課金）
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
