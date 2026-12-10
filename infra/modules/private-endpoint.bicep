// =============================================================================
// private-endpoint.bicep — Private Endpoint + Private DNS 共通モジュール
// =============================================================================
// @summary Blob Storage / Redis / Key Vault / Static Web Apps などの PaaS サービスを
//          パブリックインターネットから完全に切り離し、VNet 内のプライベート IP 経由のみで
//          接続できるようにするための再利用可能モジュール。
//
// @see プライベート エンドポイントとは（Azure Private Link）:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
// @see サービスごとのプライベート DNS ゾーン名・groupId 一覧:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
//
// @note 【このモジュールが作成する 4 つのリソースと接続の仕組み】
//       1. Private DNS Zone       : サービス専用の名前解決ゾーン（例: privatelink.blob.core.windows.net）
//       2. VNet Link              : VNet 内のリソース（AppGW / Container Apps）が上記 DNS を引けるよう接続
//       3. Private Endpoint       : snet-pe サブネット内にプライベート IP（10.0.5.x）を持つ口を作成
//       4. Private DNS Zone Group : Private Endpoint の IP を DNS A レコードへ自動登録
//
//       これにより、アプリ側は普段と同じ FQDN（例: stxxxx.blob.core.windows.net）へ接続するだけで、
//       VNet 内 DNS が自動的に 10.0.5.x を返し、Microsoft バックボーン閉域網だけで通信が完結する。
//
// @note 【クロスリージョン制約】
//       Private Endpoint 自体は必ず VNet と同じリージョン（japaneast）に配置する必要がある。
//       接続先リソース（例: eastasia の Static Web Apps）は別リージョンでも接続可能。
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

@description('Sub-resource group IDs (e.g. blob, redisCache, vault, staticSites).')
// サービスごとに Azure で厳密に定められたサブリソース名を指定する
// - Blob Storage   : ['blob']
// - Redis          : ['redisCache']
// - Key Vault      : ['vault']
// - Static Web Apps: ['staticSites']
param groupIds array

@description('Private DNS zone name (e.g. privatelink.blob.core.windows.net).')
// @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
param privateDnsZoneName string

@description('Tags applied to private endpoint resources.')
param tags object

// -----------------------------------------------------------------------------
// 1. Private DNS ゾーン
//    DNS ゾーン自体はグローバルリソースのため location は必ず 'global' を指定
// -----------------------------------------------------------------------------
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: privateDnsZoneName
  location: 'global'
  tags: tags
}

// -----------------------------------------------------------------------------
// 2. Private DNS ゾーンと VNet のリンク
//    これを紐づけることで VNet 内の DNS リゾルバ（168.63.129.16）が
//    対象サービスの FQDN を Private Endpoint のプライベート IP に解決できるようになる
// -----------------------------------------------------------------------------
resource vnetLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: '${name}-link'
  location: 'global'
  tags: tags
  properties: {
    virtualNetwork: {
      id: vnetId
    }
    // VM の自動ホスト名登録機能（Private Endpoint 用途では常に false）
    registrationEnabled: false
  }
}

// -----------------------------------------------------------------------------
// 3. Private Endpoint 本体
//    snet-pe サブネット内に NIC とプライベート IP を確保し、対象 PaaS リソースへ直結する
//    ※ 同一サブスクリプション内の自己所有リソースなので自動承認（Approved）となる
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// 4. Private DNS ゾーングループ
//    Private Endpoint に割り当てられたプライベート IP の A レコードを
//    上記 Private DNS Zone へ自動で登録・同期し続けるための紐づけ
// -----------------------------------------------------------------------------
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
