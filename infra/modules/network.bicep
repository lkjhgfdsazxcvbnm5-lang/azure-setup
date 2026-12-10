// =============================================================================
// network.bicep — Virtual Network（仮想ネットワーク）& NSG（通信制御）
// =============================================================================
// @summary システム全体を収容する VNet（10.0.0.0/16）と、役割ごとに分離した
//          4 つのサブネット・3 つの NSG（サブネット単位のファイアウォール）を構築する。
//
// @see Application Gateway の概要とネットワーク要件:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/overview
// @see PostgreSQL Flexible Server の VNet 統合（サブネット委任）:
//      https://learn.microsoft.com/ja-jp/azure/postgresql/network/concepts-networking-private
// @see Private Endpoint とネットワークポリシー:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
//
// @note 【サブネット設計（IP アドレス割り当て）】
//       | サブネット名  | CIDR         | 利用可能 IP | 用途・制約 |
//       | snet-appgw   | 10.0.0.0/24  | 251         | Application Gateway 専用（他リソース混在不可） |
//       | snet-aca     | 10.0.2.0/23  | 507         | Container Apps 委任専用（ゾーン冗長では /23 以上必須） |
//       | snet-db      | 10.0.4.0/24  | 251         | PostgreSQL Flexible Server 委任専用 |
//       | snet-pe      | 10.0.5.0/24  | 251         | Private Endpoint 専用（Blob / Redis / Key Vault / SWA） |
//
// @note 【多層防御の通信経路】
//       Internet → [snet-appgw (80/443)]
//                     ├─► [snet-pe]  (Static Web Apps / HTTPS:443)
//                     └─► [snet-aca (80/443)]
//                            ├─► [snet-db (5432)] (PostgreSQL)
//                            └─► [snet-pe]        (Redis:6380 / Blob:443 / Key Vault:443)
// =============================================================================

@description('Azure region for the virtual network and NSGs.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to network resources.')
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
