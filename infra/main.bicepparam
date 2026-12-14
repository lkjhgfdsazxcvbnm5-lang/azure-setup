// =============================================================================
// main.bicepparam — 環境設定ファイル（普段編集するのは基本このファイルだけ）
// =============================================================================
// ここで指定した値（名前・リージョン・各サービスのプラン等）が
// infra/main.bicep に渡されて Azure リソースが作成されます。
//
// 【実行前の準備】
// デプロイや What-If を実行する前に、PostgreSQL のパスワードを環境変数へセットしてください:
//   export POSTGRES_ADMIN_PASSWORD='YourStrongPassword123!'
// =============================================================================

using './main.bicep'

// -----------------------------------------------------------------------------
// 1. 基本設定（どこに・どんな名前で作るか）
// -----------------------------------------------------------------------------
param location = 'japaneast'               // 主なリソースを置く場所（japaneast = 東日本）
param staticWebAppLocation = 'eastasia'    // Static Web Apps の場所（東日本は非対応のため東アジア）
param environmentName = 'prod'             // 環境名（'dev' | 'stg' | 'prod'）
param namePrefix = 'azsetup'               // リソース名の先頭に付く短い名前（英小文字 2〜8 文字）

// -----------------------------------------------------------------------------
// 2. ルーティング設定（Static Web Apps を使うか／どのパスを Laravel へ流すか）
// -----------------------------------------------------------------------------
// Static Web Apps（Svelte）を使うかどうか
//   true  : Static Web Apps を作成し、「/* → Svelte」「下のパス → Laravel」に振り分け
//   false : Static Web Apps を作らず、全アクセス（/*）を直接 Laravel（Container Apps）へ転送
param enableStaticWebApp = true

// Laravel（Container Apps）へ振り分ける URL パス一覧
// ※ enableStaticWebApp = true のときだけ使われます
param containerAppPaths = [
  '/api/*'
  '/app/*'
]

// -----------------------------------------------------------------------------
// 3. 各サービスのプラン・スペック設定
// -----------------------------------------------------------------------------

// Log Analytics（ログの保存日数：30〜730 日）
param logRetentionInDays = 90

// Blob Storage（冗長性プラン：'Standard_LRS' | 'Standard_ZRS' | 'Standard_GRS'）
param storageSkuName = 'Standard_ZRS'

// Azure Container Registry（Docker イメージ置き場：'Basic' | 'Standard' | 'Premium'）
param acrSkuName = 'Standard'

// Static Web Apps（Private Endpoint を使う構成のため 'Standard' を指定）
param staticWebAppSkuName = 'Standard'

// PostgreSQL（データベースのマシン性能・容量・バックアップ・高可用性）
param postgresSkuName = 'Standard_D2ds_v4'          // マシンサイズ
param postgresSkuTier = 'GeneralPurpose'            // 階層（'Burstable' | 'GeneralPurpose' | 'MemoryOptimized'）
param postgresStorageSizeGB = 64                    // ディスク容量（GB）
param postgresBackupRetentionDays = 14              // バックアップ保持日数（7〜35 日）
param postgresHighAvailabilityMode = 'ZoneRedundant'// 高可用性（'ZoneRedundant' | 'SameZone' | 'Disabled'）

// Azure Cache for Redis（キャッシュのサイズ：Standard C1 = 1GB・2 台構成）
param redisSkuName = 'Standard'                     // 'Basic' | 'Standard' | 'Premium'
param redisSkuFamily = 'C'                          // Basic/Standard は 'C'、Premium は 'P'
param redisSkuCapacity = 1                          // 容量レベル（C は 0〜6、P は 1〜5）

// Container Apps（Laravel コンテナのスペックと自動スケール台数）
param containerAppZoneRedundant = true              // ゾーン冗長（障害時の耐性を高める）
param containerAppCpu = '0.5'                       // 1 台あたりの CPU コア数
param containerAppMemory = '1Gi'                    // 1 台あたりのメモリ容量
param containerAppMinReplicas = 1                   // 最小台数（1 以上で常時起動）
param containerAppMaxReplicas = 5                   // 最大台数（アクセス増時の上限）

// Application Gateway（入口のロードバランサー＋WAF）
param appGatewaySkuName = 'WAF_v2'                  // 'WAF_v2'（攻撃防御あり）| 'Standard_v2'（WAF なし）
param appGatewayMinCapacity = 1                     // 最小キャパシティ（0〜10）
param appGatewayMaxCapacity = 5                     // 最大キャパシティ（2〜125）

// -----------------------------------------------------------------------------
// 4. データベースのログイン情報・外部アクセス許可 IP
// -----------------------------------------------------------------------------
param postgresAdminLogin = 'pgadmin'
// パスワードは Git に直接書かず、実行時の環境変数から読み込みます
param postgresAdminPassword = readEnvironmentVariable('POSTGRES_ADMIN_PASSWORD')

// 外部（自宅・オフィス等）から PostgreSQL へ接続を許可する固定 IPv4 一覧
// ※ 空のまま（[]）にすると外部からは接続不可になり、VNet 内の Private Endpoint のみ許可されます
// 例:
// param postgresAllowedIps = [
//   { name: 'office', startIp: '203.0.113.10', endIp: '203.0.113.10' }
// ]
param postgresAllowedIps = []
