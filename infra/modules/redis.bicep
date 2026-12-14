// =============================================================================
// redis.bicep — キャッシュ・セッション保存先（Azure Cache for Redis）
// =============================================================================
// 【このファイルで作るもの】
//   Laravel のセッション・キャッシュ・キューで使うマネージド Redis を作成します。
//
// 【ポイント】
//   ・暗号化されていない 6379 ポートは閉じ、暗号化済みの 6380 ポート（TLS）のみ許可します
//   ・インターネットからの直接接続をオフにし、VNet 内（Private Endpoint）経由のみ許可します
//   ・アクセスキーは自動で Key Vault へ保存され、Laravel へ安全に渡されます
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/azure/azure-cache-for-redis/cache-private-link
//   @see https://learn.microsoft.com/ja-jp/azure/azure-cache-for-redis/cache-network-isolation
// =============================================================================

@description('Azure Cache for Redis の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('Redis の SKU 名（Basic / Standard / Premium）。')
@allowed([
  'Basic'
  'Standard'
  'Premium'
])
param skuName string = 'Standard'

@description('Redis の SKU ファミリー（Basic/Standard は C、Premium は P）。')
@allowed([
  'C'
  'P'
])
param skuFamily string = 'C'

@description('Redis のキャッシュ容量サイズ（C は 0〜6、P は 1〜5）。')
@minValue(0)
@maxValue(6)
param skuCapacity int = 1

@description('Azure Cache for Redis に付与するタグ。')
param tags object

// Redis 名は Azure 全体でグローバルに一意（1〜63文字・英数字とハイフンのみ）
// uniqueString(resourceGroup().id) を末尾に付与して他アカウントとの名前衝突を防ぐ
var redisName = take('redis-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 63)

// -----------------------------------------------------------------------------
// Azure Cache for Redis 本体
// -----------------------------------------------------------------------------
resource redis 'Microsoft.Cache/redis@2024-11-01' = {
  name: redisName
  location: location
  tags: tags
  properties: {
    sku: {
      // デフォルトは Standard C1（1 GB・2 ノードレプリケーション）
      name: skuName
      family: skuFamily
      capacity: skuCapacity
    }
    // 非 SSL（6379）を無効化し、TLS 1.2 以上（6380）での接続を強制
    // → Laravel 側では REDIS_PORT=6380, REDIS_SCHEME=tls で接続する
    enableNonSslPort: false
    minimumTlsVersion: '1.2'
    // インターネットからの直接接続を完全禁止（main.bicep の Private Endpoint 経由のみ）
    publicNetworkAccess: 'Disabled'
  }
}

output id string = redis.id
output name string = redis.name
// Laravel の REDIS_HOST に渡す FQDN（例: redis-azsetup-prod-xxxx.redis.cache.windows.net）
output hostName string = redis.properties.hostName
// 通常は 6380（TLS ポート）
output sslPort int = redis.properties.sslPort
