// =============================================================================
// redis.bicep — Azure Cache for Redis（キャッシュ・セッションストア）
// =============================================================================
// 【役割】
//   Laravel のセッション管理・キャッシュ・キュー（Job）などに使う
//   インメモリデータストアを構築します。
//
// 【本番向けのセキュリティ＆可用性設定】
//   - Standard C1 プラン : プライマリ／レプリカの 2 ノード構成（SLA 保証あり）
//   - TLS 1.2 必須       : 非暗号化ポート（6379）を無効化し、SSL ポート（6380）のみ許可
//   - パブリック遮断     : publicNetworkAccess: 'Disabled' とし、
//                          main.bicep 側で作る Private Endpoint 経由でのみ接続可能
// =============================================================================

@description('Azure region for Azure Cache for Redis.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to Azure Cache for Redis.')
param tags object

// Redis 名は Azure 全体でグローバルに一意である必要があるため、
// uniqueString(resourceGroup().id) を末尾に付けて衝突を防ぎます（最大 63 文字）
var redisName = take('redis-${namePrefix}-${environmentName}-${uniqueString(resourceGroup().id)}', 63)

// Azure Cache for Redis 本体
resource redis 'Microsoft.Cache/redis@2024-11-01' = {
  name: redisName
  location: location
  tags: tags
  properties: {
    sku: {
      // Standard C1（1 GB メモリ・2 ノードレプリケーション）
      // ※ 検証で最安にしたい場合は Basic / C / 0 に変更可能
      name: 'Standard'
      family: 'C'
      capacity: 1
    }
    // 非 SSL（6379 番ポート）を無効化し、TLS 通信（6380 番ポート）を強制
    enableNonSslPort: false
    minimumTlsVersion: '1.2'
    // インターネットからの直接接続を完全禁止（VNet の Private Endpoint 経由のみ許可）
    publicNetworkAccess: 'Disabled'
  }
}

output id string = redis.id
output name string = redis.name
output hostName string = redis.properties.hostName
output sslPort int = redis.properties.sslPort
