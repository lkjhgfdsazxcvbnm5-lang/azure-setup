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
param logRetentionInDays = 31

// Blob Storage（冗長性プラン：'Standard_LRS' | 'Standard_ZRS' | 'Standard_GRS'）
param storageSkuName = 'Standard_ZRS'

// Azure Container Registry（Docker イメージ置き場：'Basic' | 'Standard' | 'Premium'）
param acrSkuName = 'Basic'

// Static Web Apps（Private Endpoint を使う構成のため 'Standard' を指定）
param staticWebAppSkuName = 'Standard'

// PostgreSQL（データベースのマシン性能・容量・バックアップ・高可用性）
param postgresSkuName = 'Standard_B2s'              // マシンサイズ
param postgresSkuTier = 'Burstable'                 // 階層（'Burstable' | 'GeneralPurpose' | 'MemoryOptimized'）
param postgresStorageSizeGB = 32                    // ディスク容量（GB）
param postgresBackupRetentionDays = 7               // バックアップ保持日数（7〜35 日）
param postgresHighAvailabilityMode = 'Disabled'     // 高可用性（'ZoneRedundant' | 'SameZone' | 'Disabled'）

// Azure Cache for Redis（キャッシュのサイズ：Basic C0 = 250MB・1 台構成）
param redisSkuName = 'Basic'                        // 'Basic' | 'Standard' | 'Premium'
param redisSkuFamily = 'C'                          // Basic/Standard は 'C'、Premium は 'P'
param redisSkuCapacity = 0                          // 容量レベル（C は 0〜6、P は 1〜5）

// Container Apps（Laravel コンテナのスペックと自動スケール台数）
param containerAppZoneRedundant = true              // ゾーン冗長（障害時の耐性を高める）
param containerAppCpu = '2.0'                       // 1 台あたりの CPU コア数
param containerAppMemory = '4Gi'                    // 1 台あたりのメモリ容量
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

// -----------------------------------------------------------------------------
// 5. DB 定期バックアップジョブ（Container Apps Job → Blob db-backups）
// -----------------------------------------------------------------------------
param enableDbBackupJob = true
// Cron スケジュールは UTC 指定（'0 18 * * *' = 毎日 日本時間 03:00）
param dbBackupCronExpression = '0 18 * * *'
// db-backups へのアップロード時アクセス層（'Hot' | 'Cool' | 'Cold'）
// デフォルト: 最初から最安の Cold 層へ直接保存し、自動階層移動・自動削除はすべて無効（0）
param dbBackupBlobAccessTier = 'Cold'
// ライフサイクル設定（0 で無効 / 自動削除なし。後から日数指定で自動移動・削除を有効化可能）
param dbBackupBlobTierToCoolDays = 0
param dbBackupBlobTierToColdDays = 0
param dbBackupBlobRetentionDays = 0

// -----------------------------------------------------------------------------
// 6. 異常検知メール通知（Azure Monitor アラート）
// -----------------------------------------------------------------------------
// リソース異常時に通知を送るメールアドレス一覧（空のまま [] ならアラートを作成しない）
// ※ 実運用メールアドレスをここへ記入する場合は、Git へコミットしないようご注意ください
// 例:
// param alertEmails = [
//   'ops@example.com'
// ]
param alertEmails = []
