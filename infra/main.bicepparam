// =============================================================================
// main.bicepparam — 環境パラメータ設定ファイル
// =============================================================================
// @summary infra/main.bicep（設計図）に渡す具体的な設定値と各リソースのプラン（SKU）を
//          すべてこのファイルで一括管理する。
//
//          デプロイや What-If の前に PostgreSQL 管理者パスワードを環境変数へセットすること:
//            export POSTGRES_ADMIN_PASSWORD='YourStrongPassword123!'
//
// @see infra/main.bicep
// @see Application Gateway URL パスベースルーティング:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
// =============================================================================

using './main.bicep'

// -----------------------------------------------------------------------------
// 基本設定（リージョン・環境名・識別子・ルーティング）
// -----------------------------------------------------------------------------
param location = 'japaneast'               // 主なリソースの配置リージョン（東日本）
param staticWebAppLocation = 'eastasia'    // Static Web Apps 用（japaneast 非対応のため東アジア）
param environmentName = 'prod'             // 環境名（'dev' | 'stg' | 'prod'）
param namePrefix = 'azsetup'               // リソース名プレフィックス（2〜8 文字の英小文字）

// Static Web Apps（Svelte）を使うかどうか
//   true  : Static Web Apps + Private Endpoint を作成し、/* → SWA、containerAppPaths → Container Apps に振り分け
//   false : Static Web Apps 関連を作成せず、全リクエスト（/*）を直接 Container Apps（Laravel）へ転送
param enableStaticWebApp = true

// Container Apps（Laravel）へ振り分ける URL パス一覧
// ※ enableStaticWebApp = true のときのみ有効（これ以外のパス /* は Static Web Apps へ転送）
param containerAppPaths = [
  '/api/*'
  '/app/*'
]

// -----------------------------------------------------------------------------
// 各リソースのプラン（SKU・スペック）設定
// -----------------------------------------------------------------------------

// Log Analytics 保持期間（30〜730 日）
param logRetentionInDays = 90

// Blob Storage（'Standard_LRS' | 'Standard_ZRS' | 'Standard_GRS'）
param storageSkuName = 'Standard_ZRS'

// Azure Container Registry（'Basic' | 'Standard' | 'Premium'）
param acrSkuName = 'Standard'

// Static Web Apps（Private Endpoint 利用時は 'Standard' 必須）
param staticWebAppSkuName = 'Standard'

// PostgreSQL Flexible Server
param postgresSkuName = 'Standard_D2ds_v4'
param postgresSkuTier = 'GeneralPurpose'
param postgresStorageSizeGB = 64
param postgresBackupRetentionDays = 14
param postgresHighAvailabilityMode = 'ZoneRedundant'

// Azure Cache for Redis（Standard C1 = 1 GB・2 ノード）
param redisSkuName = 'Standard'
param redisSkuFamily = 'C'
param redisSkuCapacity = 1

// Container Apps（Apache + PHP + Laravel）
param containerAppZoneRedundant = true
param containerAppCpu = '0.5'
param containerAppMemory = '1Gi'
param containerAppMinReplicas = 1
param containerAppMaxReplicas = 5

// Application Gateway（'WAF_v2' | 'Standard_v2'）
param appGatewaySkuName = 'WAF_v2'
param appGatewayMinCapacity = 1
param appGatewayMaxCapacity = 5

// -----------------------------------------------------------------------------
// データベース認証情報
// -----------------------------------------------------------------------------
param postgresAdminLogin = 'pgadmin'
// Git に直書きせず環境変数から安全に読み込み
param postgresAdminPassword = readEnvironmentVariable('POSTGRES_ADMIN_PASSWORD')
