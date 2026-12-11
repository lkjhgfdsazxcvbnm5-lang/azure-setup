// =============================================================================
// app-gateway.bicep — Azure Application Gateway (WAF_v2)（インターネット入口）
// =============================================================================
// @summary インターネットからの HTTP リクエストを唯一受け止める Layer 7 ロードバランサー兼
//          WAF（Web Application Firewall）を構築し、URL パスに応じて
//          「Static Web Apps（Svelte）」と「Container Apps（Laravel）」へ振り分ける。
//
// @see Azure Application Gateway とは:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/overview
// @see URL パス ベースのルーティングの概要:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
// @see Azure WAF ポリシーの概要（OWASP ルールセット / Prevention モード）:
//      https://learn.microsoft.com/ja-jp/azure/web-application-firewall/ag/policy-overview
//
// @note 【ルーティングの仕組み（enableStaticWebApp で切り替え）】
//       - enableStaticWebApp = true（パスベースルーティング）:
//           ・デフォルト（/* ルート） → Static Web Apps（Svelte / HTTPS:443 / Private Endpoint 経由）
//           ・containerAppPaths 該当  → Container Apps（Laravel / HTTP:80 / VNet 内部）
//             ※ デフォルトは ['/api/*', '/app/*']。infra/main.bicepparam から自由に変更可能。
//       - enableStaticWebApp = false（Basic ルーティング）:
//           ・すべてのリクエスト（/*）を直接 Container Apps（Laravel / HTTP:80）へ転送
//       ※ パスベースルーティングでは元の URL パスがそのままバックエンドへ渡されるため、
//         Laravel 側でも `/api/...` や `/app/...` のルート定義と一致させておくこと。
//
// @note 【本番向けの防御・可用性設定】
//       - WAF_v2 + OWASP 3.2（Prevention モード）: SQLi / XSS 等の攻撃を自動ブロック
//       - ゾーン冗長（zones: ['1', '2', '3']）   : 単一データセンター障害でも無停止継続
//       - オートスケール（min 1 〜 max 5）       : トラフィック急増へ自動追従
//       - 診断ログ転送                           : アクセス・パフォーマンス・WAF ログを Log Analytics へ集約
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

@description('Backend FQDN of the Container App (Laravel).')
param backendFqdn string

@description('Enable Static Web Apps path-based routing (false routes all traffic directly to Container Apps).')
param enableStaticWebApp bool = true

@description('Backend hostname of the Static Web App (Svelte). Used when enableStaticWebApp is true.')
param staticWebAppFqdn string = ''

@description('URL path patterns routed to Container Apps (Laravel API and sub-paths).')
param containerAppPaths array = [
  '/api/*'
  '/app/*'
]

@description('Application Gateway SKU name (WAF_v2 for prod, Standard_v2 for lower cost without WAF).')
@allowed([
  'Standard_v2'
  'WAF_v2'
])
param skuName string = 'WAF_v2'

@description('Minimum autoscale capacity (0-10; 1+ avoids cold start in prod).')
@minValue(0)
@maxValue(10)
param minCapacity int = 1

@description('Maximum autoscale capacity (2-125).')
@minValue(2)
@maxValue(125)
param maxCapacity int = 5

@description('Log Analytics workspace ID for diagnostic logs.')
param logAnalyticsWorkspaceId string

var appGwName = 'agw-${namePrefix}-${environmentName}'
var isWafEnabled = skuName == 'WAF_v2'

// -----------------------------------------------------------------------------
// 1. パブリック IP アドレス（静的・Standard・ゾーン冗長）
//    ※ Application Gateway v2 は Standard SKU の静的パブリック IP が仕様上必須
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
//    @see https://learn.microsoft.com/ja-jp/azure/web-application-firewall/ag/policy-overview
//    OWASP Core Rule Set 3.2 を有効化し、攻撃通信を Prevention モードで自動遮断する
// -----------------------------------------------------------------------------
resource wafPolicy 'Microsoft.Network/ApplicationGatewayWebApplicationFirewallPolicies@2026-03-01' = if (isWafEnabled) {
  name: 'waf-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    policySettings: {
      state: 'Enabled'
      // 'Prevention' = 攻撃を遮断（403） / 'Detection' = 遮断せずログ記録のみ（誤検知調査用）
      mode: 'Prevention'
      requestBodyCheck: true
      maxRequestBodySizeInKb: 128
      // Laravel 経由のファイルアップロード上限（MB）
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
// 3. Application Gateway 本体（パスベースルーティング構成）
//    [パブリック IP:80] → [リスナー] → [URL パスマップ]
//      ├─ デフォルト (/*)         → Static Web Apps (Svelte / HTTPS:443 / Private Endpoint)
//      └─ containerAppPaths 該当  → Container Apps (Laravel / HTTP:80 / VNet 内部)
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
      name: skuName
      tier: skuName
    }
    // 本番向けオートスケール（最小 minCapacity 常駐、負荷に応じて maxCapacity まで自動拡張）
    autoscaleConfiguration: {
      minCapacity: minCapacity
      maxCapacity: maxCapacity
    }
    // WAF_v2 選択時のみ WAF ポリシーをゲートウェイ全体へグローバル適用
    firewallPolicy: isWafEnabled ? {
      id: wafPolicy.id
    } : null
    // Application Gateway を配置する専用サブネット（snet-appgw）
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
    // 外部リクエストの受け口となるフロントエンド IP 設定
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
    // 待ち受けポート（独自ドメイン＋SSL 証明書を用意したら 443 を追加して HTTPS 終端を有効化）
    frontendPorts: [
      {
        name: 'port_80'
        properties: {
          port: 80
        }
      }
    ]
    // 転送先バックエンドプール
    // enableStaticWebApp = true : SWA + Container Apps の 2 系統
    // enableStaticWebApp = false: Container Apps の 1 系統のみ
    backendAddressPools: enableStaticWebApp ? [
      {
        name: 'swaBackendPool'
        properties: {
          backendAddresses: [
            {
              fqdn: staticWebAppFqdn
            }
          ]
        }
      }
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
    ] : [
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
    // バックエンドごとの通信プロトコル・タイムアウト・Host ヘッダー設定
    backendHttpSettingsCollection: enableStaticWebApp ? [
      {
        // Static Web Apps（Svelte）向け：HTTPS:443 が必須
        name: 'swaHttpsSettings'
        properties: {
          port: 443
          protocol: 'Https'
          cookieBasedAffinity: 'Disabled'
          // Static Web Apps は正しい Host ヘッダー / SNI がないと 404/403 になるため true 必須
          pickHostNameFromBackendAddress: true
          requestTimeout: 30
        }
      }
      {
        // Container Apps（Laravel）向け：VNet 内部 HTTP:80
        name: 'acaHttpSettings'
        properties: {
          port: 80
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
          // Container Apps は Host ヘッダーで内部ルーティングするため true 必須
          pickHostNameFromBackendAddress: true
          requestTimeout: 30
        }
      }
    ] : [
      {
        // Container Apps（Laravel）向け：VNet 内部 HTTP:80
        name: 'acaHttpSettings'
        properties: {
          port: 80
          protocol: 'Http'
          cookieBasedAffinity: 'Disabled'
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
    // URL パスに応じた振り分けマップ（enableStaticWebApp = true 時のみ構築）
    // @see https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
    urlPathMaps: enableStaticWebApp ? [
      {
        name: 'appUrlPathMap'
        properties: {
          // どの pathRules にも一致しないリクエスト（/*）は Static Web Apps（Svelte）へ転送
          defaultBackendAddressPool: {
            id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'swaBackendPool')
          }
          defaultBackendHttpSettings: {
            id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'swaHttpsSettings')
          }
          pathRules: [
            {
              // containerAppPaths（/api/*, /app/* 等）に一致するリクエストは Container Apps（Laravel）へ転送
              name: 'containerAppRule'
              properties: {
                paths: containerAppPaths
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
    ] : []
    // リスナーで受けた通信の振り分けルール
    // enableStaticWebApp = true : PathBasedRouting（/* → SWA, containerAppPaths → ACA）
    // enableStaticWebApp = false: Basic（全アクセス → ACA）
    requestRoutingRules: [
      {
        name: 'httpRoutingRule'
        properties: enableStaticWebApp ? {
          ruleType: 'PathBasedRouting'
          priority: 100
          httpListener: {
            id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
          }
          urlPathMap: {
            id: resourceId('Microsoft.Network/applicationGateways/urlPathMaps', appGwName, 'appUrlPathMap')
          }
        } : {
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
