// =============================================================================
// network.bicep — Virtual Network（仮想ネットワーク）& NSG（通信制御）
// =============================================================================
// 【役割】
//   システム全体のプライベートネットワーク（10.0.0.0/16）と、
//   役割ごとに分離した 4 つのサブネット・NSG（ファイアウォール）を構築します。
//
// 【サブネット設計（IP 帯の割り当て）】
//   1. snet-appgw (10.0.0.0/24) : 入口（Application Gateway 専用）
//   2. snet-aca   (10.0.2.0/23) : アプリ層（Container Apps 環境用・最低 /23 以上が推奨）
//   3. snet-db    (10.0.4.0/24) : DB 層（PostgreSQL Flexible Server 委任専用）
//   4. snet-pe    (10.0.5.0/24) : Private Endpoint 専用（Blob / Redis / Key Vault）
//
// 【通信の流れ（多層防御）】
//   Internet → [snet-appgw (80/443)] → [snet-aca (80/443)] → [snet-db (5432)] / [snet-pe]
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
//    ※ AppGW v2 は Azure 基盤からの管理通信（GatewayManager: 65200-65535）と
//      AzureLoadBalancer を必ず許可しないと正常稼働しません。
// -----------------------------------------------------------------------------
resource nsgAppGw 'Microsoft.Network/networkSecurityGroups@2026-03-01' = {
  name: 'nsg-appgw-${namePrefix}-${environmentName}'
  location: location
  tags: tags
  properties: {
    securityRules: [
      {
        // Azure Application Gateway v2 の死活監視・管理用（必須ルール）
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
        // インターネットからの HTTP（80）アクセス許可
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
        // インターネットからの HTTPS（443）アクセス許可（将来の SSL 証明書設定に備えて開放）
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
        // Azure 標準ロードバランサーからのヘルスプローブ許可（必須ルール）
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
//    Application Gateway サブネット（10.0.0.0/24）からの HTTP/HTTPS のみ許可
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
//    Container Apps サブネット（10.0.2.0/23）からの PostgreSQL（5432）のみ許可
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
        // Application Gateway 専用サブネット（他のリソースと混在不可）
        name: 'snet-appgw'
        properties: {
          addressPrefix: '10.0.0.0/24'
          networkSecurityGroup: {
            id: nsgAppGw.id
          }
        }
      }
      {
        // Container Apps 環境専用サブネット（委任により他リソースとの混在を防止）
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
        // Private Endpoint 専用サブネット（Blob / Redis / Key Vault のプライベート IP を配置）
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
