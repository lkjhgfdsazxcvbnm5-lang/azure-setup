// =============================================================================
// app-gateway.bicep — インターネット入口＆攻撃防御（Application Gateway + WAF）
// =============================================================================
// 【このファイルで作るもの】
//   外部からのアクセスを唯一受け付ける窓口（Application Gateway）と、
//   SQLi・XSS などの攻撃をブロックする WAF（Web Application Firewall）を作成します。
//
// 【TLS / HTTPS モード（tlsMode で切替）】
//   ・none   : HTTP:80 のみ（初回デプロイで固定 IP を確定させ、A レコード設定を依頼するまで）
//   ・manual : HTTPS:443（Key Vault 手動登録証明書）＋ HTTP:80 → HTTPS:443 301 リダイレクト
//   ・auto   : HTTPS:443（Let's Encrypt 自動更新）＋ HTTP:80 は /.well-known/acme-challenge/* のみ
//              ACME ストレージへ転送し、それ以外は HTTPS:443 へ 301 リダイレクト
//
// 【バックエンド通信】
//   ・Static Web Apps（静的 Web App） : HTTPS:443（Private Endpoint）
//   ・Container Apps（Laravel） : HTTPS:443（VNet 内部 E2E TLS）
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/overview
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/key-vault-certs
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
//   @see https://learn.microsoft.com/ja-jp/azure/web-application-firewall/ag/policy-overview
// =============================================================================

@description('Application Gateway の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Application Gateway 関連リソースに付与するタグ。')
param tags object

@description('Application Gateway 専用サブネットのリソース ID。')
param appGatewaySubnetId string

@description('転送先となる Container Apps（Laravel）の FQDN。')
param backendFqdn string

@description('Static Web Apps とのパスベースルーティングを有効にするかどうか（false で全アクセスを Container Apps へ転送）。')
param enableStaticWebApp bool = true

@description('転送先となる Static Web Apps（静的 Web App）のホスト名（enableStaticWebApp = true 時に使用）。')
param staticWebAppFqdn string = ''

@description('Container Apps（Laravel）へ振り分ける URL パスパターン一覧。')
param containerAppPaths array = [
  '/api/*'
  '/app/*'
]

@description('HTTPS / TLS モード（none: HTTPのみ / manual: 手動証明書 / auto: Let\'s Encrypt 自動更新）。')
@allowed([
  'none'
  'manual'
  'auto'
])
param tlsMode string = 'none'

@description('Key Vault 証明書参照用の Application Gateway マネージド ID のリソース ID（tlsMode != none 時に必須）。')
param appGatewayIdentityId string = ''

@description('Key Vault 上の TLS 証明書を参照するバージョンレス URI（tlsMode != none 時に必須）。')
param tlsCertKeyVaultUri string = ''

@description('ACME HTTP-01 チャレンジ用ストレージの Blob ホスト名（tlsMode == auto 時に必須）。')
param acmeStorageBlobHost string = ''

@description('Application Gateway の SKU 名（WAF ありは WAF_v2、WAF なしは Standard_v2）。')
@allowed([
  'Standard_v2'
  'WAF_v2'
])
param skuName string = 'WAF_v2'

@description('WAF ポリシーの動作モード（Prevention: 攻撃を遮断 / Detection: 遮断せずログ記録のみ）。')
@allowed([
  'Detection'
  'Prevention'
])
param wafMode string = 'Prevention'

@description('Container Apps バックエンド用のカスタムヘルスプローブパス（例: /up や /api/health。空文字なら既定プローブを使用）。')
param healthCheckPath string = ''

@description('最小オートスケールキャパシティ（0〜10。本番は 1 以上でコールドスタート回避）。')
@minValue(0)
@maxValue(10)
param minCapacity int = 1

@description('最大オートスケールキャパシティ（2〜125）。')
@minValue(2)
@maxValue(125)
param maxCapacity int = 5

@description('診断ログの転送先となる Log Analytics ワークスペース ID。')
param logAnalyticsWorkspaceId string

var appGwName = 'agw-${namePrefix}-${environmentName}'
var isWafEnabled = skuName == 'WAF_v2'
var isTlsEnabled = tlsMode != 'none'
var isAutoTls = tlsMode == 'auto'

// -----------------------------------------------------------------------------
// 1. パブリック IP アドレス（静的・Standard・ゾーン冗長）
//    ※ Application Gateway v2 は Standard SKU の静的パブリック IP が仕様上必須
//    ※ 相手先 DNS の A レコードへ登録する固定 IPv4 アドレス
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
      mode: wafMode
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
// 3. Application Gateway 本体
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
  // TLS 有効時のみ Key Vault 証明書参照用の User-Assigned Managed Identity を割り当て
  identity: isTlsEnabled
    ? {
        type: 'UserAssigned'
        userAssignedIdentities: {
          '${appGatewayIdentityId}': {}
        }
      }
    : null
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
    firewallPolicy: isWafEnabled
      ? {
          id: wafPolicy.id
        }
      : null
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
    // 待ち受けポート（TLS 有効時は 80 + 443、無効時は 80 のみ）
    frontendPorts: concat(
      [
        {
          name: 'port_80'
          properties: {
            port: 80
          }
        }
      ],
      isTlsEnabled
        ? [
            {
              name: 'port_443'
              properties: {
                port: 443
              }
            }
          ]
        : []
    )
    // TLS 証明書 & SSL ポリシー（TLS 1.2 以上固定・TLS 有効時のみ設定）
    ...(isTlsEnabled
      ? {
          sslCertificates: [
            {
              name: 'appGwTlsCert'
              properties: {
                // バージョンレス URI を指定することで、Key Vault 更新時に無停止で自動反映される
                keyVaultSecretId: tlsCertKeyVaultUri
              }
            }
          ]
          sslPolicy: {
            policyType: 'Predefined'
            policyName: 'AppGwSslPolicy20220101'
          }
        }
      : {})
    // 転送先バックエンドプール
    backendAddressPools: concat(
      enableStaticWebApp
        ? [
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
          ]
        : [],
      [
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
      ],
      isAutoTls
        ? [
            {
              name: 'acmeBackendPool'
              properties: {
                backendAddresses: [
                  {
                    fqdn: acmeStorageBlobHost
                  }
                ]
              }
            }
          ]
        : []
    )
    // バックエンドごとの通信プロトコル・タイムアウト・Host ヘッダー設定
    // ※ SWA・Container Apps・ACME ストレージすべて HTTPS:443 でエンドツーエンド暗号化
    backendHttpSettingsCollection: concat(
      enableStaticWebApp
        ? [
            {
              // Static Web Apps（静的 Web App）向け：HTTPS:443 が必須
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
          ]
        : [],
      [
        {
          // Container Apps（Laravel）向け：VNet 内部でも HTTPS:443 で E2E 暗号化
          name: 'acaHttpsSettings'
          properties: {
            port: 443
            protocol: 'Https'
            cookieBasedAffinity: 'Disabled'
            // Container Apps は Host ヘッダー / SNI で内部ルーティングするため true 必須
            pickHostNameFromBackendAddress: true
            requestTimeout: 30
            ...(!empty(healthCheckPath)
              ? {
                  probe: {
                    id: resourceId('Microsoft.Network/applicationGateways/probes', appGwName, 'acaHealthProbe')
                  }
                }
              : {})
          }
        }
      ],
      isAutoTls
        ? [
            {
              // Let's Encrypt HTTP-01 チャレンジ用：/.well-known/acme-challenge/<token> を /acme-challenge/<token> へ転送
              name: 'acmeHttpsSettings'
              properties: {
                port: 443
                protocol: 'Https'
                cookieBasedAffinity: 'Disabled'
                pickHostNameFromBackendAddress: true
                path: '/acme-challenge/'
                requestTimeout: 30
              }
            }
          ]
        : []
    )
    // カスタムヘルスプローブ（healthCheckPath 指定時のみ作成）
    ...(!empty(healthCheckPath)
      ? {
          probes: [
            {
              name: 'acaHealthProbe'
              properties: {
                protocol: 'Https'
                path: healthCheckPath
                interval: 30
                timeout: 15
                unhealthyThreshold: 3
                pickHostNameFromBackendHttpSettings: true
                match: {
                  statusCodes: [
                    '200-399'
                  ]
                }
              }
            }
          ]
        }
      : {})
    // 外部リクエストの受付口（フロントエンド IP × ポートの組み合わせ）
    httpListeners: concat(
      [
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
      ],
      isTlsEnabled
        ? [
            {
              name: 'httpsListener'
              properties: {
                frontendIPConfiguration: {
                  id: resourceId('Microsoft.Network/applicationGateways/frontendIPConfigurations', appGwName, 'appGwPublicFrontendIp')
                }
                frontendPort: {
                  id: resourceId('Microsoft.Network/applicationGateways/frontendPorts', appGwName, 'port_443')
                }
                protocol: 'Https'
                sslCertificate: {
                  id: resourceId('Microsoft.Network/applicationGateways/sslCertificates', appGwName, 'appGwTlsCert')
                }
              }
            }
          ]
        : []
    )
    // HTTP (80) → HTTPS (443) の 301 リダイレクト設定（TLS 有効時のみ）
    ...(isTlsEnabled
      ? {
          redirectConfigurations: [
            {
              name: 'httpToHttpsRedirect'
              properties: {
                redirectType: 'Permanent'
                includePath: true
                includeQueryString: true
                targetListener: {
                  id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpsListener')
                }
              }
            }
          ]
        }
      : {})
    // URL パスに応じた振り分けマップ
    urlPathMaps: concat(
      enableStaticWebApp
        ? [
            {
              name: 'appUrlPathMap'
              properties: {
                // どの pathRules にも一致しないリクエスト（/*）は Static Web Apps（静的 Web App）へ転送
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
                        id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'acaHttpsSettings')
                      }
                    }
                  }
                ]
              }
            }
          ]
        : [],
      isAutoTls
        ? [
            {
              // tlsMode = 'auto' 時の HTTP(80) 専用マップ：
              //   /.well-known/acme-challenge/* → ACME ストレージへ転送（Let's Encrypt HTTP-01 検証用）
              //   それ以外（/*）                 → HTTPS(443) へ 301 リダイレクト
              name: 'httpAcmeUrlPathMap'
              properties: {
                defaultRedirectConfiguration: {
                  id: resourceId('Microsoft.Network/applicationGateways/redirectConfigurations', appGwName, 'httpToHttpsRedirect')
                }
                pathRules: [
                  {
                    name: 'acmeChallengeRule'
                    properties: {
                      paths: [
                        '/.well-known/acme-challenge/*'
                      ]
                      backendAddressPool: {
                        id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'acmeBackendPool')
                      }
                      backendHttpSettings: {
                        id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'acmeHttpsSettings')
                      }
                    }
                  }
                ]
              }
            }
          ]
        : []
    )
    // リスナーで受けた通信の振り分けルール
    requestRoutingRules: isTlsEnabled
      ? [
          {
            // HTTPS (443) リスナー：本番トラフィックを SWA / Container Apps へ振り分け
            name: 'httpsRoutingRule'
            properties: enableStaticWebApp
              ? {
                  ruleType: 'PathBasedRouting'
                  priority: 100
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpsListener')
                  }
                  urlPathMap: {
                    id: resourceId('Microsoft.Network/applicationGateways/urlPathMaps', appGwName, 'appUrlPathMap')
                  }
                }
              : {
                  ruleType: 'Basic'
                  priority: 100
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpsListener')
                  }
                  backendAddressPool: {
                    id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'acaBackendPool')
                  }
                  backendHttpSettings: {
                    id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'acaHttpsSettings')
                  }
                }
          }
          {
            // HTTP (80) リスナー：auto 時は ACME チャレンジのみ通して他は HTTPS へリダイレクト、manual 時は全件リダイレクト
            name: 'httpRoutingRule'
            properties: isAutoTls
              ? {
                  ruleType: 'PathBasedRouting'
                  priority: 200
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
                  }
                  urlPathMap: {
                    id: resourceId('Microsoft.Network/applicationGateways/urlPathMaps', appGwName, 'httpAcmeUrlPathMap')
                  }
                }
              : {
                  ruleType: 'Basic'
                  priority: 200
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
                  }
                  redirectConfiguration: {
                    id: resourceId('Microsoft.Network/applicationGateways/redirectConfigurations', appGwName, 'httpToHttpsRedirect')
                  }
                }
          }
        ]
      : [
          {
            // tlsMode = 'none' 時：HTTP (80) のみでアプリへ転送（初回 IP 確定・検証用）
            name: 'httpRoutingRule'
            properties: enableStaticWebApp
              ? {
                  ruleType: 'PathBasedRouting'
                  priority: 100
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
                  }
                  urlPathMap: {
                    id: resourceId('Microsoft.Network/applicationGateways/urlPathMaps', appGwName, 'appUrlPathMap')
                  }
                }
              : {
                  ruleType: 'Basic'
                  priority: 100
                  httpListener: {
                    id: resourceId('Microsoft.Network/applicationGateways/httpListeners', appGwName, 'httpListener')
                  }
                  backendAddressPool: {
                    id: resourceId('Microsoft.Network/applicationGateways/backendAddressPools', appGwName, 'acaBackendPool')
                  }
                  backendHttpSettings: {
                    id: resourceId('Microsoft.Network/applicationGateways/backendHttpSettingsCollection', appGwName, 'acaHttpsSettings')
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
