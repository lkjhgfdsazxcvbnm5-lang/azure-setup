// =============================================================================
// alerts.bicep — Azure Monitor アラート & メール通知（Action Group）
// =============================================================================
// 【このファイルで作るもの】
//   主要リソース（AppGW・Container Apps・DB バックアップ Job・PostgreSQL・Redis）の
//   異常や高負荷、および Azure 基盤の Resource Health 障害を検知して
//   指定されたメールアドレスへ通知する Action Group とアラートルールを作成します。
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/azure-monitor/alerts/action-groups
//   @see https://learn.microsoft.com/ja-jp/azure/azure-monitor/alerts/alerts-metric-overview
//   @see https://learn.microsoft.com/ja-jp/azure/azure-monitor/alerts/alerts-activity-log
// =============================================================================

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('アラート関連リソースに付与するタグ。')
param tags object

@description('異常検知時にメール通知を送信する宛先メールアドレス一覧。')
@minLength(1)
param alertEmails array

@description('監視対象となる Application Gateway のリソース ID。')
param appGatewayId string

@description('監視対象となる Container App のリソース ID。')
param containerAppId string

@description('監視対象となる DB バックアップ用 Container Apps Job のリソース ID（無効時は空文字）。')
param dbBackupJobId string = ''

@description('監視対象となる TLS 証明書自動更新用 Container Apps Job のリソース ID（無効時は空文字）。')
param certRenewJobId string = ''

@description('監視対象となる PostgreSQL フレキシブルサーバーのリソース ID。')
param postgresServerId string

@description('監視対象となる Azure Managed Redis のリソース ID。')
param redisId string

@description('月額コスト予算アラートの上限金額（サブスクリプション請求通貨。0 以下なら予算アラートを作成しない）。')
@minValue(0)
param monthlyBudgetAmount int = 0

@description('月額コスト予算の開始日（毎月 1 日形式 YYYY-MM-01。既定はデプロイ当月の 1 日）。')
param budgetStartDate string = '${utcNow('yyyy-MM')}-01'

// -----------------------------------------------------------------------------
// 1. Action Group（メール通知先グループ）
// -----------------------------------------------------------------------------
resource actionGroup 'Microsoft.Insights/actionGroups@2023-01-01' = {
  name: 'ag-${namePrefix}-${environmentName}'
  location: 'global'
  tags: tags
  properties: {
    groupShortName: take(replace('${namePrefix}${environmentName}', '-', ''), 12)
    enabled: true
    emailReceivers: [
      for (email, i) in alertEmails: {
        name: 'email-${i + 1}'
        emailAddress: email
        useCommonAlertSchema: true
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 2. メトリックアラート定義（AppGW / Container Apps / PostgreSQL / Redis）
// -----------------------------------------------------------------------------
var metricAlertRules = [
  {
    name: 'alert-agw-unhealthy-${namePrefix}-${environmentName}'
    description: 'Application Gateway で異常（Unhealthy）なバックエンドホストを検知しました。'
    severity: 1
    scope: appGatewayId
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    metricName: 'UnhealthyHostCount'
    metricNamespace: 'Microsoft.Network/applicationGateways'
    timeAggregation: 'Average'
    operator: 'GreaterThan'
    threshold: 0
    dimensions: []
  }
  {
    name: 'alert-agw-5xx-${namePrefix}-${environmentName}'
    description: 'Application Gateway で 5xx サーバーエラーが 5 分間に 5 件以上発生しました。'
    severity: 2
    scope: appGatewayId
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    metricName: 'ResponseStatus'
    metricNamespace: 'Microsoft.Network/applicationGateways'
    timeAggregation: 'Total'
    operator: 'GreaterThanOrEqual'
    threshold: 5
    dimensions: [
      {
        name: 'HttpStatusGroup'
        operator: 'Include'
        values: [
          '5xx'
        ]
      }
    ]
  }
  {
    name: 'alert-aca-down-${namePrefix}-${environmentName}'
    description: 'Container Apps の稼働レプリカ数が 1 未満（アプリ停止状態）になりました。'
    severity: 0
    scope: containerAppId
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    metricName: 'Replicas'
    metricNamespace: 'Microsoft.App/containerapps'
    timeAggregation: 'Minimum'
    operator: 'LessThan'
    threshold: 1
    dimensions: []
  }
  {
    name: 'alert-aca-cpu-${namePrefix}-${environmentName}'
    description: 'Container Apps の CPU 使用率が 15 分平均で 85% を超えました。'
    severity: 2
    scope: containerAppId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'CpuPercentage'
    metricNamespace: 'Microsoft.App/containerapps'
    timeAggregation: 'Average'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-aca-mem-${namePrefix}-${environmentName}'
    description: 'Container Apps のメモリ使用率が 15 分平均で 85% を超えました。'
    severity: 2
    scope: containerAppId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'MemoryPercentage'
    metricNamespace: 'Microsoft.App/containerapps'
    timeAggregation: 'Average'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-psql-down-${namePrefix}-${environmentName}'
    description: 'PostgreSQL サーバーの死活監視（is_db_alive）で停止を検知しました。'
    severity: 0
    scope: postgresServerId
    evaluationFrequency: 'PT1M'
    windowSize: 'PT5M'
    metricName: 'is_db_alive'
    metricNamespace: 'Microsoft.DBforPostgreSQL/flexibleServers'
    timeAggregation: 'Maximum'
    operator: 'LessThan'
    threshold: 1
    dimensions: []
  }
  {
    name: 'alert-psql-cpu-${namePrefix}-${environmentName}'
    description: 'PostgreSQL の CPU 使用率が 15 分平均で 85% を超えました。'
    severity: 2
    scope: postgresServerId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'cpu_percent'
    metricNamespace: 'Microsoft.DBforPostgreSQL/flexibleServers'
    timeAggregation: 'Average'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-psql-mem-${namePrefix}-${environmentName}'
    description: 'PostgreSQL のメモリ使用率が 15 分平均で 85% を超えました。'
    severity: 2
    scope: postgresServerId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'memory_percent'
    metricNamespace: 'Microsoft.DBforPostgreSQL/flexibleServers'
    timeAggregation: 'Average'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-psql-storage-${namePrefix}-${environmentName}'
    description: 'PostgreSQL のストレージ使用率が 85% を超えました。'
    severity: 1
    scope: postgresServerId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'storage_percent'
    metricNamespace: 'Microsoft.DBforPostgreSQL/flexibleServers'
    timeAggregation: 'Maximum'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-redis-mem-${namePrefix}-${environmentName}'
    description: 'Redis のメモリ使用率が 85% を超えました。'
    severity: 2
    scope: redisId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'usedmemorypercentage'
    metricNamespace: 'Microsoft.Cache/redisEnterprise'
    timeAggregation: 'Maximum'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
  {
    name: 'alert-redis-load-${namePrefix}-${environmentName}'
    description: 'Redis のサーバー負荷が 85% を超えました。'
    severity: 2
    scope: redisId
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    metricName: 'serverLoad'
    metricNamespace: 'Microsoft.Cache/redisEnterprise'
    timeAggregation: 'Maximum'
    operator: 'GreaterThan'
    threshold: 85
    dimensions: []
  }
]

// 2-1. 常時監視メトリックアラート一括作成
//      ※ metricAlerts は 2018-03-01 が現行 GA スキーマのため Linter 警告のみ抑止
#disable-next-line use-recent-api-versions
resource metricAlerts 'Microsoft.Insights/metricAlerts@2018-03-01' = [
  for rule in metricAlertRules: {
    name: rule.name
    location: 'global'
    tags: tags
    properties: {
      description: rule.description
      severity: rule.severity
      enabled: true
      scopes: [
        rule.scope
      ]
      evaluationFrequency: rule.evaluationFrequency
      windowSize: rule.windowSize
      autoMitigate: true
      criteria: {
        'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
        allOf: [
          {
            name: 'MetricCriterion'
            criterionType: 'StaticThresholdCriterion'
            metricName: rule.metricName
            metricNamespace: rule.metricNamespace
            timeAggregation: rule.timeAggregation
            operator: rule.operator
            threshold: rule.threshold
            ...(empty(rule.dimensions) ? {} : { dimensions: rule.dimensions })
          }
        ]
      }
      actions: [
        {
          actionGroupId: actionGroup.id
        }
      ]
    }
  }
]

// 2-2. DB バックアップ Job 失敗アラート（Job 有効時のみ作成）
#disable-next-line use-recent-api-versions
resource dbBackupJobFailedAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = if (!empty(dbBackupJobId)) {
  name: 'alert-job-dbbackup-fail-${namePrefix}-${environmentName}'
  location: 'global'
  tags: tags
  properties: {
    description: 'PostgreSQL 定期バックアップ用 Container Apps Job の実行が失敗しました。'
    severity: 1
    enabled: true
    scopes: [
      dbBackupJobId
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    autoMitigate: false
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'JobFailedCriterion'
          criterionType: 'StaticThresholdCriterion'
          metricName: 'Executions'
          metricNamespace: 'Microsoft.App/jobs'
          timeAggregation: 'Total'
          operator: 'GreaterThanOrEqual'
          threshold: 1
          dimensions: [
            {
              name: 'state'
              operator: 'Include'
              values: [
                'Failed'
              ]
            }
          ]
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroup.id
      }
    ]
  }
}

// 2-3. TLS 証明書自動更新 Job 失敗アラート（tlsMode = 'auto' 時のみ作成）
#disable-next-line use-recent-api-versions
resource certRenewJobFailedAlert 'Microsoft.Insights/metricAlerts@2018-03-01' = if (!empty(certRenewJobId)) {
  name: 'alert-job-certrenew-fail-${namePrefix}-${environmentName}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Let\'s Encrypt 証明書自動更新用 Container Apps Job の実行が失敗しました。'
    severity: 1
    enabled: true
    scopes: [
      certRenewJobId
    ]
    evaluationFrequency: 'PT5M'
    windowSize: 'PT15M'
    autoMitigate: false
    criteria: {
      'odata.type': 'Microsoft.Azure.Monitor.SingleResourceMultipleMetricCriteria'
      allOf: [
        {
          name: 'CertJobFailedCriterion'
          criterionType: 'StaticThresholdCriterion'
          metricName: 'Executions'
          metricNamespace: 'Microsoft.App/jobs'
          timeAggregation: 'Total'
          operator: 'GreaterThanOrEqual'
          threshold: 1
          dimensions: [
            {
              name: 'state'
              operator: 'Include'
              values: [
                'Failed'
              ]
            }
          ]
        }
      ]
    }
    actions: [
      {
        actionGroupId: actionGroup.id
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 3. Resource Health アクティビティログアラート（Azure 基盤側の障害・劣化を検知）
// -----------------------------------------------------------------------------
#disable-next-line use-recent-api-versions
resource resourceHealthAlert 'Microsoft.Insights/activityLogAlerts@2020-10-01' = {
  name: 'alert-rg-health-${namePrefix}-${environmentName}'
  location: 'global'
  tags: tags
  properties: {
    description: 'Resource Group 内のリソースで Azure 基盤側の障害またはパフォーマンス劣化（Unavailable / Degraded）を検知しました。'
    enabled: true
    scopes: [
      resourceGroup().id
    ]
    condition: {
      allOf: [
        {
          field: 'category'
          equals: 'ResourceHealth'
        }
        {
          anyOf: [
            {
              field: 'properties.currentHealthStatus'
              equals: 'Unavailable'
            }
            {
              field: 'properties.currentHealthStatus'
              equals: 'Degraded'
            }
          ]
        }
      ]
    }
    actions: {
      actionGroups: [
        {
          actionGroupId: actionGroup.id
        }
      ]
    }
  }
}

// -----------------------------------------------------------------------------
// 4. 月額コスト予算アラート（Azure Budgets / Resource Group スコープ）
//    monthlyBudgetAmount > 0 のときだけ作成し、実績 80% / 100%・予測 100% 到達時にメール通知する
// -----------------------------------------------------------------------------
resource monthlyBudget 'Microsoft.Consumption/budgets@2026-06-01' = if (monthlyBudgetAmount > 0) {
  name: 'budget-${namePrefix}-${environmentName}'
  properties: {
    category: 'Cost'
    amount: monthlyBudgetAmount
    timeGrain: 'Monthly'
    timePeriod: {
      startDate: budgetStartDate
    }
    notifications: {
      Actual_80_Percent: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 80
        thresholdType: 'Actual'
        contactEmails: alertEmails
      }
      Actual_100_Percent: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Actual'
        contactEmails: alertEmails
      }
      Forecasted_100_Percent: {
        enabled: true
        operator: 'GreaterThanOrEqualTo'
        threshold: 100
        thresholdType: 'Forecasted'
        contactEmails: alertEmails
      }
    }
  }
}

output actionGroupId string = actionGroup.id
output actionGroupName string = actionGroup.name
output budgetName string = monthlyBudgetAmount > 0 ? monthlyBudget.name : ''
