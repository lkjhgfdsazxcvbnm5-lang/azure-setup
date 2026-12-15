// =============================================================================
// redis.bicep — キャッシュ・セッション保存先（Azure Managed Redis）
// =============================================================================
// 【このファイルで作るもの】
//   Laravel のセッション・キャッシュ・キューで使う Azure Managed Redis
//   （Microsoft.Cache/redisEnterprise + 既定データベース default）を作成します。
//
// 【ポイント】
//   ・旧 Azure Cache for Redis の後継サービス（Azure Managed Redis）を使用します
//   ・TLS 1.2 以上（ポート 10000・clientProtocol: Encrypted）を強制します
//   ・インターネットからの直接接続をオフにし、VNet 内（Private Endpoint）経由のみ許可します
//   ・EnterpriseCluster ポリシーにより Laravel から単一エンドポイントとしてそのまま接続できます
//   ・アクセスキーは自動で Key Vault へ保存され、Laravel へ安全に渡されます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/redis/overview
//   @see https://learn.microsoft.com/ja-jp/azure/redis/how-to-private-link
// =============================================================================

@description('Azure Managed Redis の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Azure Managed Redis の SKU 名（例: Balanced_B0 / Balanced_B1 / MemoryOptimized_M10）。')
@allowed([
  'Balanced_B0'
  'Balanced_B1'
  'Balanced_B3'
  'Balanced_B5'
  'Balanced_B10'
  'MemoryOptimized_M10'
  'ComputeOptimized_X3'
])
param skuName string = 'Balanced_B0'

@description('高可用性（HA・レプリケーション）を有効にするかどうか（Enabled / Disabled）。')
@allowed([
  'Enabled'
  'Disabled'
])
param highAvailability string = 'Enabled'

@description('Azure Managed Redis に付与するタグ。')
param tags object

// クラスター名は Azure 全体でグローバル一意（1〜60文字・英数字とハイフンのみ）
var redisName = take('amr-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 60)

// -----------------------------------------------------------------------------
// 1. Azure Managed Redis クラスター本体
// -----------------------------------------------------------------------------
resource redisCluster 'Microsoft.Cache/redisEnterprise@2025-07-01' = {
  name: redisName
  location: location
  tags: tags
  sku: {
    name: skuName
  }
  properties: {
    highAvailability: highAvailability
    minimumTlsVersion: '1.2'
    // インターネットからの直接接続を完全禁止（main.bicep の Private Endpoint 経由のみ）
    publicNetworkAccess: 'Disabled'
  }
}

// -----------------------------------------------------------------------------
// 2. 既定データベース（name は仕様上 'default' 固定）
// -----------------------------------------------------------------------------
resource redisDatabase 'Microsoft.Cache/redisEnterprise/databases@2025-07-01' = {
  parent: redisCluster
  name: 'default'
  properties: {
    // TLS 暗号化通信のみ許可（ポート 10000）
    clientProtocol: 'Encrypted'
    // 単一エンドポイントとして透過的に扱えるため Laravel（phpredis / predis）と相性が良い
    clusteringPolicy: 'EnterpriseCluster'
    // 容量逼迫時は TTL 付きキーの古いものから自動削除
    evictionPolicy: 'VolatileLRU'
    port: 10000
    // Key Vault 自動登録＋Laravel からのアクセスキー認証を有効化
    accessKeysAuthentication: 'Enabled'
  }
}

output id string = redisCluster.id
output name string = redisCluster.name
// Laravel の REDIS_HOST に渡す FQDN（例: amr-azsetup-prod-xxxx.japaneast.redis.azure.net）
output hostName string = redisCluster.properties.hostName
// Azure Managed Redis の既定 TLS ポート（10000）
output sslPort int = redisDatabase.properties.port
