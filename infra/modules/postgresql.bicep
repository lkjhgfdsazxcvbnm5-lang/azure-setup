// =============================================================================
// postgresql.bicep — Azure Database for PostgreSQL Flexible Server（DB 基盤）
// =============================================================================
// @summary Laravel アプリ用の PostgreSQL 16 サーバーと初期データベース（appdb）を
//          VNet の委任サブネット（snet-db）に完全閉域・ゾーン冗長 HA で構築する。
//
// @see PostgreSQL Flexible Server のプライベートアクセス（VNet 統合）:
//      https://learn.microsoft.com/ja-jp/azure/postgresql/network/concepts-networking-private
// @see Private DNS ゾーン名（privatelink.postgres.database.azure.com）:
//      https://learn.microsoft.com/ja-jp/azure/private-link/private-endpoint-dns
//
// @note 【なぜ Private Endpoint ではなく VNet 統合（サブネット委任）なのか？】
//       PostgreSQL Flexible Server は専用サブネット（snet-db）へ直接配置できるため、
//       Private Endpoint の追加料金なしでパブリック IP 一切なしの完全閉域を実現できる。
//       ただし同じ VNet 内（Container Apps）から名前解決するために、
//       専用の Private DNS Zone と VNet Link の作成が必須となる。
//
// @note 【SKU とコスト調整】
//       - 本番デフォルト: Standard_D2ds_v4 (GeneralPurpose: 2 vCPU / 8 GB RAM) + ZoneRedundant HA
//       - 検証時に安くしたい場合: Standard_B1ms (Burstable) + highAvailability.mode: 'Disabled'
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
// @secure() を必須付与：ARM デプロイ履歴・ログに平文パスワードが記録されるのを防止
@secure()
param administratorPassword string

@description('Initial application database name.')
param databaseName string = 'appdb'

@description('PostgreSQL compute SKU name (e.g. Standard_D2ds_v4 for prod, Standard_B1ms for dev).')
param skuName string = 'Standard_D2ds_v4'

@description('PostgreSQL SKU tier.')
@allowed([
  'Burstable'
  'GeneralPurpose'
  'MemoryOptimized'
])
param skuTier string = 'GeneralPurpose'

@description('PostgreSQL storage size in GB.')
param storageSizeGB int = 64

@description('Backup retention period in days (7-35).')
@minValue(7)
@maxValue(35)
param backupRetentionDays int = 14

@description('High availability mode (ZoneRedundant for prod, Disabled for dev/Burstable).')
@allowed([
  'Disabled'
  'ZoneRedundant'
  'SameZone'
])
param highAvailabilityMode string = 'ZoneRedundant'

// サーバー名は Azure 全体でグローバル一意（3〜63 文字・英小文字/数字/ハイフン）
var serverName = take('psql-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 63)

// -----------------------------------------------------------------------------
// 1. PostgreSQL 専用の Private DNS ゾーン
//    ※ Flexible Server の VNet 統合では、必ず '.postgres.database.azure.com' で終わる
//      ゾーン名を指定することが Azure の仕様上必須となっている
// -----------------------------------------------------------------------------
resource privateDnsZone 'Microsoft.Network/privateDnsZones@2024-06-01' = {
  name: 'privatelink.postgres.database.azure.com'
  location: 'global'
  tags: tags
}

// -----------------------------------------------------------------------------
// 2. Private DNS ゾーンと VNet のリンク
//    これにより Container Apps から psql-xxx.postgres.database.azure.com を引くと
//    snet-db 内のプライベート IP（10.0.4.x）が返るようになる
// -----------------------------------------------------------------------------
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

// -----------------------------------------------------------------------------
// 3. PostgreSQL Flexible Server 本体
// -----------------------------------------------------------------------------
resource postgresServer 'Microsoft.DBforPostgreSQL/flexibleServers@2025-08-01' = {
  name: serverName
  location: location
  tags: tags
  sku: {
    // 本番向け: Standard_D2ds_v4 / GeneralPurpose、検証向け: Standard_B1ms / Burstable
    name: skuName
    tier: skuTier
  }
  properties: {
    version: '16'
    administratorLogin: administratorLogin
    administratorLoginPassword: administratorPassword
    storage: {
      storageSizeGB: storageSizeGB
      // 容量逼迫による DB 停止を防ぐため自動拡張を有効化
      autoGrow: 'Enabled'
    }
    backup: {
      // 過去 N 日間の任意の秒単位時点へ復元可能（Point-in-Time Restore）
      backupRetentionDays: backupRetentionDays
      geoRedundantBackup: 'Disabled'
    }
    highAvailability: {
      // ZoneRedundant = 別ゾーンに同期スタンバイ配置（Burstable の場合は Disabled を指定）
      mode: highAvailabilityMode
    }
    network: {
      // snet-db へ直接配置（パブリックアクセスは自動的に無効化される）
      delegatedSubnetResourceId: postgresSubnetId
      privateDnsZoneArmResourceId: privateDnsZone.id
    }
  }
  // VNet Link が完了していないとサーバー作成時に DNS 検証で失敗するため明示的に依存指定
  dependsOn: [
    privateDnsZoneLink
  ]
}

// -----------------------------------------------------------------------------
// 4. 初期アプリケーション用データベース（Laravel の DB_DATABASE に一致）
// -----------------------------------------------------------------------------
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
