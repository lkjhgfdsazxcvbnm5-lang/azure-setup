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
// Static Web Apps（静的 Web App）を使うかどうか
//   true  : Static Web Apps を作成し、「/* → 静的 Web App」「下のパス → Laravel」に振り分け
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

// Azure Cache for Redis（キャッシュのサイズ：Standard C0 = 250MB・2 ノード冗長・SLA 99.9%）
param redisSkuName = 'Standard'                     // 'Basic' | 'Standard' | 'Premium'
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
param wafMode = 'Prevention'                        // 'Detection'（初期検証・誤検知確認用）| 'Prevention'（本番・攻撃遮断）
param healthCheckPath = ''                          // 例: '/up' や '/api/health'（空文字なら既定プローブ。Laravel 導入後に指定推奨）
param appGatewayMinCapacity = 1                     // 最小キャパシティ（0〜10）
param appGatewayMaxCapacity = 5                     // 最大キャパシティ（2〜125）

// -----------------------------------------------------------------------------
// 3-2. HTTPS / TLS 設定（手動証明書 / Let's Encrypt 自動更新を切替）
// -----------------------------------------------------------------------------
//   'none'   : HTTP (80) のみ（初回デプロイで AppGW の固定 IP を確定させ、相手先 DNS へ A レコード登録を依頼するまで）
//   'manual' : Key Vault に手動登録した PFX 証明書で HTTPS (443) 終端＋HTTP→HTTPS 自動リダイレクト
//              ※ 有効化前に `bash scripts/import-cert.sh /path/to/cert.pfx` で Key Vault へ証明書を登録
//   'auto'   : Let's Encrypt (HTTP-01 認証) で自動取得・自動更新（A レコードのみで完結、Azure DNS 不要）
//              ※ 初回のみ `bash scripts/import-cert.sh --self-signed <ドメイン>` 後に deploy.sh → 自動更新ジョブを 1 回実行
param tlsMode = 'none'
param customDomain = ''                             // 例: 'app.example.com'（相手先 DNS の A レコードで AppGW 固定 IP を向けるドメイン）
param tlsCertificateName = 'appgw-tls-cert'         // Key Vault 上の証明書名（manual / auto 共通）
param acmeEmail = ''                                // Let's Encrypt 登録・期限通知用メールアドレス（tlsMode = 'auto' 時に必須）
param acmeUseStaging = false                        // true で Let's Encrypt ステージング環境（検証用・レート制限緩和）
param certRenewCronExpression = '0 19 * * 0'        // 証明書更新チェックの Cron（UTC。'0 19 * * 0' = 毎週日曜 日本時間 04:00）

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
// 4-2. Laravel APP_KEY & Microsoft Graph API メール送信設定
// -----------------------------------------------------------------------------
// Laravel の APP_KEY（`php artisan key:generate --show` で生成し環境変数へセット。未設定ならスキップ）
//   export LARAVEL_APP_KEY='base64:...'
param laravelAppKey = readEnvironmentVariable('LARAVEL_APP_KEY', '')

// Microsoft Graph API（Entra ID アプリ登録 + Mail.Send アプリケーション権限）でメール送信する設定
// ※ シークレットは環境変数 MS_GRAPH_CLIENT_SECRET で渡し、Key Vault 経由で Container Apps へ安全に注入されます
//   export MS_GRAPH_CLIENT_SECRET='<Entra ID アプリのクライアントシークレット>'
param msGraphTenantId = ''                          // 空文字なら現在の Azure サブスクリプションのテナント ID を自動使用
param msGraphClientId = ''                          // Entra ID アプリ登録のクライアント ID（UUID）
param msGraphClientSecret = readEnvironmentVariable('MS_GRAPH_CLIENT_SECRET', '')
param msGraphSenderAddress = ''                     // 送信元メールアドレス（例: 'noreply@example.com'）
param mailFromName = ''                             // 送信者表示名（例: 'My App'）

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
// 月額コスト予算アラートの上限金額（サブスクリプション請求通貨。0 で無効。alertEmails 指定時のみ有効）
// 例: 請求通貨が JPY なら 50000（5 万円）、USD なら 300（$300）。実績 80% / 100%・予測 100% でメール通知
param monthlyBudgetAmount = 0
