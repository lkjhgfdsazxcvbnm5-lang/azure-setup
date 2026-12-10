// =============================================================================
// postgresql.bicep — Azure Database for PostgreSQL Flexible Server（DB 基盤）
// =============================================================================
// 【役割】
//   Laravel アプリのメインデータベース（PostgreSQL 16）と初期データベース（appdb）を
//   VNet 内の専用サブネット（snet-db）に完全閉域で構築します。
//
// 【なぜ Private Endpoint ではなくサブネット委任（VNet 統合）なのか？】
//   PostgreSQL Flexible Server は VNet の専用サブネットに直接配置（委任）でき、
//   追加の Private Endpoint 費用なしで完全なプライベート通信を実現できます。
//   名前解決のため専用の Private DNS Zone（privatelink.postgres.database.azure.com）を
//   同時に作成し、VNet へリンクしています。
// =============================================================================

@description('Azure region for PostgreSQL Flexible Server.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to PostgreSQL resources.')
param tags object

@description('Virtual network ID to link with the Private DNS zone.')
param vnetId string

@description('Delegated subnet ID for PostgreSQL Flexible Server.')
param postgresSubnetId string

@description('Administrator login name.')
param administratorLogin string = 'pgadmin'

@description('Administrator password.')
// @secure() を付けることで、デプロイログや履歴にパスワードが平文出力されるのを防ぎます
@secure()
param administratorPassword string

@description('Initial application database name.')
param databaseName string = 'appdb'

// サーバー名はグローバルで一意（最大 63 文字・英小文字/数字/ハイフン）
var serverName = take('psql-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 63)

// 1. PostgreSQL 専用の Private DNS Zone
//    ※ 名前は必ず '*.postgres.database.azure.com' で終わる必要があります
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.postgres.database.azure.com'
  location: 'global'
  tags: tags
}

// 2. Private DNS Zone を VNet にリンク（Container Apps から DB ホスト名を引けるようにする）
resource privateDnsZoneLink 'Microsoft.Network/privateDnsZones/virtualNetworkLinks@2024-06-01' = {
  parent: privateDnsZone
  name: 'link-${namePrefix}-${environmentName}'
  location: 'global'
  tags: tags
  properties: {
    virtualNetwork: {
      id: vnetId
    }
    registrationEnabled: false
  }
}

// 3. PostgreSQL Flexible Server 本体
resource postgresServer 'Microsoft.DBforPostgreSQL/flexibleServers@2025-08-01' = {
  name: serverName
  location: location
  tags: tags
  sku: {
    // 本番向けの GeneralPurpose 2 vCPU / 8 GB RAM
    // ※ 検証でコストを抑えたい場合は Standard_B1ms / Burstable に下げられます
    name: 'Standard_D2ds_v4'
    tier: 'GeneralPurpose'
  }
  properties: {
    version: '16'
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorPassword
    storage: {
      storageSizeGB: 64
      // ディスク容量が逼迫したときに自動で拡張して停止を防ぐ設定
      autoGrow: 'Enabled'
    }
    backup: {
      // 過去 14 日間の任意時点へリストア可能（Point-in-Time Restore）
      backupRetentionDays: 14
      geoRedundantBackup: 'Disabled'
    }
    highAvailability: {
      // 同一リージョン内の別ゾーンにスタンバイ DB を自動配置（障害時に自動フェイルオーバー）
      mode: 'ZoneRedundant'
    }
    network: {
      // snet-db サブネットへ直接配置し、インターネットには一切公開しない
      delegatedSubnetResourceId: postgresSubnetId
      privateDnsZoneArmResourceId: privateDnsZone.id
    }
  }
  // VNet リンクが完了してからサーバーを作成しないと名前解決エラーになるため明示的に依存指定
  dependsOn: [
    privateDnsZoneLink
  ]
}

// 4. 初期アプリケーション用データベース（UTF-8）
resource database 'Microsoft.DBforPostgreSQL/flexibleServers/databases@2025-08-01' = {
  parent: postgresServer
  name: databaseName
  properties: {
    charset: 'UTF8'
    collation: 'en_US.utf8'
  }
}

output id string = postgresServer.id
output name string = postgresServer.name
// Laravel の DB_HOST に渡す FQDN（例: psql-azsetup-prod-xxxx.postgres.database.azure.com）
output fqdn string = postgresServer.properties.fullyQualifiedDomainName
output databaseName string = database.name
