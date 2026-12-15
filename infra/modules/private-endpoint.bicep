// =============================================================================
// private-endpoint.bicep — 閉域接続セット（Private Endpoint + Private DNS）
// =============================================================================
// 【このファイルで作るもの】
//   PostgreSQL・Redis・Key Vault・Static Web Apps をインターネットから切り離し、
//   社内ネットワーク（VNet）の内側だけで通信できるようにする共通部品です。
//
// 【ポイント】
//   ・1 回の呼び出しで「Private Endpoint（内部の接続口）」と「Private DNS（名前解決）」をまとめて作ります
//   ・アプリ側は普段通りのホスト名で接続するだけで、自動的に閉域ネットワーク経由の通信になります
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-overview
//   @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
// =============================================================================

@description('Private Endpoint の配置先リージョン。')
param location string

@description('Private Endpoint のリソース名。')
param name string

@description('Private Endpoint 専用サブネットのリソース ID。')
param subnetId string

@description('Private DNS ゾーンとリンクする仮想ネットワークのリソース ID。')
param vnetId string

@description('閉域接続先となる Azure リソースの ID。')
param targetResourceId string

@description('接続対象のサブリソースグループ ID 一覧（例: postgresqlServer / redisCache / vault / staticSites）。')
// サービスごとに Azure で厳密に定められたサブリソース名を指定する
// - PostgreSQL     : ['postgresqlServer']
// - Redis          : ['redisCache']
// - Key Vault      : ['vault']
// - Static Web Apps: ['staticSites']
param groupIds array

@description('Private DNS ゾーン名（例: privatelink.vaultcore.azure.net）。')
// @see https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
param privateDnsZoneName string

@description('Private Endpoint 関連リソースに付与するタグ。')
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
// 2. Private DNS ゾーンと VNet の紐づけ
//    VNet 内から対象サービスのホスト名を引いたとき、内部 IP が返るようにします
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
//    snet-pe サブネット内に内部 IP を確保し、対象サービスへ直結する口を作ります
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
