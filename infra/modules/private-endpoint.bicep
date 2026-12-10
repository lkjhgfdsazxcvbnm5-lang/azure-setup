// =============================================================================
// private-endpoint.bicep — Private Endpoint + Private DNS 共通モジュール
// =============================================================================
// 【役割】
//   Blob Storage・Redis・Key Vault などの PaaS リソースを
//   「インターネットから隔離し、VNet 内のプライベート IP 経由だけで接続できる」
//   状態（完全閉域化）にするための再利用可能な共通モジュールです。
//
// 【なぜ 4 つのリソースをセットで作るのか？】
//   1. Private DNS Zone     : サービス専用のプライベート名前解決ゾーン
//   2. VNet Link            : VNet 内のアプリが上記 DNS を引けるように接続
//   3. Private Endpoint     : VNet（snet-pe）内に実際のプライベート IP を生やす口
//   4. Private DNS Zone Group: Private Endpoint の IP を DNS に自動登録する仕組み
//   これにより、アプリは普段どおりのホスト名（例: xxx.blob.core.windows.net）へ
//   アクセスするだけで、自動的に VNet 内のプライベート IP にルーティングされます。
// =============================================================================

@description('Azure region for the private endpoint.')
param location string

@description('Name of the private endpoint resource.')
param name string

@description('Subnet ID dedicated to private endpoints.')
param subnetId string

@description('Virtual network ID to link with the private DNS zone.')
param vnetId string

@description('Target Azure resource ID to connect privately.')
param targetResourceId string

@description('Sub-resource group IDs (e.g. blob, redisCache, vault).')
// 接続対象のサブリソース種別（例: Storage Blob なら ['blob']、Redis なら ['redisCache']、Key Vault なら ['vault']）
param groupIds array

@description('Private DNS zone name (e.g. privatelink.blob.core.windows.net).')
// Azure で定められたサービスごとの専用 Private DNS ゾーン名
param privateDnsZoneName string

@description('Tags applied to private endpoint resources.')
param tags object

// 1. Private DNS ゾーンの作成（DNS ゾーン自体はリージョンに依存しないため location は 'global'）
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: privateDnsZoneName
  location: 'global'
  tags: tags
}

// 2. Private DNS ゾーンと VNet をリンク（VNet 内からの名前解決を有効化）
resource vnetLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: '${name}-link'
  location: 'global'
  tags: tags
  properties: {
    virtualNetwork: {
      id: vnetId
    }
    // VM などの自動ホスト名登録は不要なため false
    registrationEnabled: false
  }
}

// 3. Private Endpoint 本体（snet-pe サブネット内にプライベート IP を確保し対象リソースと直結）
resource privateEndpoint 'Microsoft.Network/privateEndpoints@2026-03-01' = {
  name: name
  location: location
  tags: tags
  properties: {
    subnet: {
      id: subnetId
    }
    privateLinkServiceConnections: [
      {
        name: '${name}-conn'
        properties: {
          privateLinkServiceId: targetResourceId
          groupIds: groupIds
        }
      }
    ]
  }
}

// 4. DNS ゾーングループ（Private Endpoint に割り当てられた IP を DNS へ自動登録）
resource dnsZoneGroup 'Microsoft.Network/privateEndpoints/privateDnsZoneGroups@2026-03-01' = {
  parent: privateEndpoint
  name: 'default'
  properties: {
    privateDnsZoneConfigs: [
      {
        name: 'config'
        properties: {
          privateDnsZoneId: privateDnsZone.id
        }
      }
    ]
  }
}

output id string = privateEndpoint.id
output privateDnsZoneId string = privateDnsZone.id
