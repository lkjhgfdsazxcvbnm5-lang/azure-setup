// =============================================================================
// app-gateway.bicep — Azure Application Gateway (WAF_v2)（インターネット入口）
// =============================================================================
// 【役割】
//   インターネットからのアクセスを最初に受け止め、WAF（Web Application Firewall）で
//   SQL インジェクションや XSS などの攻撃をブロックした上で、VNet 内部にある
//   Container Apps へ安全に振り分けるリバースプロキシ／ロードバランサーです。
//
// 【本番向けのポイント】
//   - WAF_v2 + OWASP 3.2（Prevention モード）: 攻撃通信を検知だけでなく自動遮断
//   - ゾーン冗長（zones: ['1', '2', '3']）   : 単一データセンター障害でも無停止
//   - オートスケール（min 1 〜 max 5）       : アクセス急増に自動追従
//   - 診断ログ転送                           : アクセスログ・WAF ログを Log Analytics へ送信
// =============================================================================

@description('Azure region for Application Gateway.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Application Gateway resources.')
param tags object

@description('Subnet ID dedicated to Application Gateway.')
param appGatewaySubnetId string

@description('Backend FQDN of the Container App.')
param backendFqdn string

@description('Log Analytics workspace ID for diagnostic logs.')
param logAnalyticsWorkspaceId string

var appGwName = 'agw-${namePrefix}-${environmentName}'

// -----------------------------------------------------------------------------
// 1. パブリック IP アドレス（静的・Standard・ゾーン冗長）
//    Application Gateway v2 は Standard SKU の静的パブリック IP が必須です
// -----------------------------------------------------------------------------
resource publicIp 'Microsoft.Network/publicIPAddresses@2026-03-01' = {
  name: 'pip-${appGwName}'
  location: location
  tags: tags
  sku: {
    name: 'Standard'
  }
  zones: [
    '1'
    '2'
    '3'
  ]
  properties: {
    publicIPAllocationMethod: 'Static'
  }
}

// -----------------------------------------------------------------------------
// 2. WAF ポリシー（Web Application Firewall）
//    OWASP Core Rule Set 3.2 による標準的な Web 攻撃防御を有効化
// -----------------------------------------------------------------------------
resource wafPolicy 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2026-03-01' = {
  name: 'waf-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    policySettings: {
      state: 'Enabled'
      // 'Prevention' = 攻撃をブロック（誤検知の調査だけをしたい場合は 'Detection'）
      mode: 'Prevention'
      requestBodyCheck: true
      maxRequestBodySizeInKb: 128
      fileUploadLimitInMb: 100
    }
    managedRules: {
      managedRuleSets: [
        {
          ruleSetType: 'OWASP'
          ruleSetVersion: '3.2'
        }
      ]
    }
  }
}

// -----------------------------------------------------------------------------
// 3. Application Gateway 本体
//    [パブリック IP:80] → [リスナー] → [ルーティング規則] → [バックエンド設定] → [Container Apps]
// -----------------------------------------------------------------------------
resource appGateway 'Microsoft.Network/applicationGateways@2026-03-01' = {
  name: appGwName
  location: location
  tags: tags
  zones: [
    '1'
    '2'
    '3'
  ]
  properties: {
    sku: {
      name: 'WAF_v2'
      tier: 'WAF_v2'
    }
    // 本番向けオートスケール設定（最小 1 インスタンス常駐、負荷に応じて最大 5）
    autoscaleConfiguration: {
      minCapacity: 1
      maxCapacity: 5
    }
    // 上記で定義した WAF ポリシーを適用
    firewallPolicy: {
      id: wafPolicy.id
    }
    // Application Gateway を配置する VNet 内サブネット（snet-appgw）
    gatewayIPConfigurations: [
      {
        name: 'appGwIpConfig'
        properties: {
          subnet: {
            id: appGatewaySubnetId
          }
        }
      }
    ]
    // 外部からのアクセスを受け付けるフロントエンド IP
    frontendIPConfigurations: [
      {
        name: 'appGwPublicFrontendIp'
        properties: {
          privateIPAllocationMethod: 'Dynamic'
          publicIPAddress: {
            id: publicIp.id
          }
        }
      }
    ]
    // 待ち受けポート（独自ドメイン＋SSL 証明書を用意したら 443 を追加して HTTPS 化します）
    frontendPorts: [
      {
        name: 'port_80'
        properties: {
          port: 80
        }
      }
    ]
    // 転送先バックエンド（Container Apps の内部 FQDN を指定）
    backendAddressPools: [
      {
        name: 'acaBackendPool'
        properties: {
          backendAddresses: [
            {
              fqdn: backendFqdn
            }
          ]
        }
      }
    ]
    // バックエンドへの通信ルール
    backendHttpSettingsCollection: [
      {
        name: 'acaHttpSettings'
        properties: {
          port: 80
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          // Container Apps は Host ヘッダーでアプリを振り分けるため true が必須
          pickHostNameFromBackendAddress: true
          requestTimeout: 30
        }
      }
    ]
    // 外部リクエストの受付口（フロントエンド IP × ポートの組み合わせ）
    httpListeners: [
      {
        name: 'httpListener'
        properties: {
          frontendIPConfiguration: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', appGwName, 'appGwPublicFrontendIp')
          }
          frontendPort: {
            id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', appGwName, 'port_80')
          }
          protocol: 'Http'
        }
      }
    ]
    // リスナーで受けた通信をどのバックエンドへ流すか紐づけるルール
    requestRoutingRules: [
      {
        name: 'defaultRoutingRule'
        properties: {
          ruleType: 'Basic'
          priority: 100
          httpListener: {
            id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
          }
          backendAddressPool: {
            id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'acaBackendPool')
          }
          backendHttpSettings: {
            id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'acaHttpSettings')
          }
        }
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 4. 診断設定（Diagnostic Settings）
//    アクセスログ・パフォーマンスログ・WAF 検知ログ・メトリクスを Log Analytics へ自動転送
//    ※ diagnosticSettings は 2021-05-01-preview が現行の最新スキーマのため Linter 警告のみ抑止
// -----------------------------------------------------------------------------
#disable-next-line use-recent-api-versions
resource diagnosticSettings 'Microsoft.Insights/diagnosticSettings@2021-05-01-preview' = {
  name: 'diag-${appGwName}'
  scope: appGateway
  properties: {
    workspaceId: logAnalyticsWorkspaceId
    logs: [
      {
        category: 'ApplicationGatewayAccessLog'
        enabled: true
      }
      {
        category: 'ApplicationGatewayPerformanceLog'
        enabled: true
      }
      {
        category: 'ApplicationGatewayFirewallLog'
        enabled: true
      }
    ]
    metrics: [
      {
        category: 'AllMetrics'
        enabled: true
      }
    ]
  }
}

output id string = appGateway.id
output name string = appGateway.name
output publicIpAddress string = publicIp.properties.ipAddress
