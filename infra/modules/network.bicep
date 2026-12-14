// =============================================================================
// network.bicep — 仮想ネットワーク（VNet）と通信ルール（NSG）
// =============================================================================
// 【このファイルで作るもの】
//   全リソースを収容する専用ネットワーク（10.0.0.0/16）を 4 つの部屋（サブネット）に分け、
//   不要な通信を遮断するファイアウォール（NSG）を設定します。
//
// 【サブネットの役割】
//   ・snet-appgw (10.0.0.0/24) : 入口の Application Gateway 専用
//   ・snet-aca   (10.0.2.0/23) : Laravel コンテナ（Container Apps）専用
//   ・snet-db    (10.0.4.0/24) : PostgreSQL データベース専用
//   ・snet-pe    (10.0.5.0/24) : Private Endpoint（Redis / Blob / Key Vault / SWA）専用
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/application-gateway/overview
//   @see https://learn.microsoft.com/ja-jp/azure/postgresql/network/concepts-networking-private
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
// =============================================================================

@description('仮想ネットワークおよび NSG の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('ネットワークリソースに付与するタグ。')
param tags object

// -----------------------------------------------------------------------------
// 1. Application Gateway サブネット用 NSG
//    ※ Application Gateway v2 は Azure 基盤からの管理通信（GatewayManager: 65200-65535）
//      と AzureLoadBalancer を許可しないとデプロイ・ヘルスチェックが失敗するため必須。
// -----------------------------------------------------------------------------
resource nsgAppGw 'Microsoft.Network/networkSecurityGroups@2026-03-01' = {
  name: 'nsg-appgw-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        // 【必須】Azure プラットフォームによる AppGW v2 の死活監視・設定同期ポート
        name: 'AllowGatewayManager'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'GatewayManager'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '65200-65535'
        }
      }
      {
        // インターネットからの HTTP（80）リクエストを許可
        name: 'AllowHttpInbound'
        properties: {
          priority: 110
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '80'
        }
      }
      {
        // インターネットからの HTTPS（443）リクエストを許可（将来の SSL 証明書設定に備える）
        name: 'AllowHttpsInbound'
        properties: {
          priority: 120
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: 'Internet'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '443'
        }
      }
      {
        // 【必須】Azure Load Balancer 基盤からのヘルスプローブを許可
        name: 'AllowAzureLoadBalancer'
        properties: {
          priority: 130
          direction: 'Inbound'
          access: 'Allow'
          protocol: '*'
          sourceAddressPrefix: 'AzureLoadBalancer'
          sourcePortRange: '*'
          destinationAddressPrefix: '*'
          destinationPortRange: '*'
        }
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 2. Container Apps サブネット用 NSG
//    入口の Application Gateway サブネット（10.0.0.0/24）からの HTTP/HTTPS のみ許可
// -----------------------------------------------------------------------------
resource nsgAca 'Microsoft.Network/networkSecurityGroups@2026-03-01' = {
  name: 'nsg-aca-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowAppGwToAca'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '10.0.0.0/24'
          sourcePortRange: '*'
          destinationAddressPrefix: '10.0.2.0/23'
          destinationPortRanges: [
            '80'
            '443'
          ]
        }
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 3. PostgreSQL サブネット用 NSG
//    Container Apps サブネット（10.0.2.0/23）からの PostgreSQL（5432）通信のみ許可
// -----------------------------------------------------------------------------
resource nsgDb 'Microsoft.Network/networkSecurityGroups@2026-03-01' = {
  name: 'nsg-db-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        name: 'AllowAcaToPostgres'
        properties: {
          priority: 100
          direction: 'Inbound'
          access: 'Allow'
          protocol: 'Tcp'
          sourceAddressPrefix: '10.0.2.0/23'
          sourcePortRange: '*'
          destinationAddressPrefix: '10.0.4.0/24'
          destinationPortRange: '5432'
        }
      }
    ]
  }
}

// -----------------------------------------------------------------------------
// 4. Virtual Network 本体と 4 サブネット定義
// -----------------------------------------------------------------------------
resource vnet 'Microsoft.Network/virtualNetworks@2026-03-01' = {
  name: 'vnet-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    addressSpace: {
      addressPrefixes: [
        '10.0.0.0/16'
      ]
    }
    subnets: [
      {
        // Application Gateway 専用サブネット（他の種類のリソースと混在不可）
        name: 'snet-appgw'
        properties: {
          addressPrefix: '10.0.0.0/24'
          networkSecurityGroup: {
            id: nsgAppGw.id
          }
        }
      }
      {
        // Container Apps 専用サブネット（Microsoft.App/environments へ委任）
        // ※ ゾーン冗長（zoneRedundant: true）を有効にするため /23 以上のサイズを確保
        name: 'snet-aca'
        properties: {
          addressPrefix: '10.0.2.0/23'
          networkSecurityGroup: {
            id: nsgAca.id
          }
          delegations: [
            {
              name: 'Microsoft.App.environments'
              properties: {
                serviceName: 'Microsoft.App/environments'
              }
            }
          ]
        }
      }
      {
        // PostgreSQL Flexible Server 専用サブネット（VNet 統合用の委任設定）
        name: 'snet-db'
        properties: {
          addressPrefix: '10.0.4.0/24'
          networkSecurityGroup: {
            id: nsgDb.id
          }
          delegations: [
            {
              name: 'Microsoft.DBforPostgreSQL.flexibleServers'
              properties: {
                serviceName: 'Microsoft.DBforPostgreSQL/flexibleServers'
              }
            }
          ]
        }
      }
      {
        // Private Endpoint 専用サブネット（Blob / Redis / Key Vault / Static Web Apps の NIC を配置）
        name: 'snet-pe'
        properties: {
          addressPrefix: '10.0.5.0/24'
          // Private Endpoint 配置時は既定のネットワークポリシーを無効化しておくのが標準
          privateEndpointNetworkPolicies: 'Disabled'
        }
      }
    ]
  }
}

output vnetId string = vnet.id
output vnetName string = vnet.name
output appGatewaySubnetId string = vnet.properties.subnets[0].id
output containerAppsSubnetId string = vnet.properties.subnets[1].id
output postgresSubnetId string = vnet.properties.subnets[2].id
output privateEndpointSubnetId string = vnet.properties.subnets[3].id
