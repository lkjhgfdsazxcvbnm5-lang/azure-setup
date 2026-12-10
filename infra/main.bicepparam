// =============================================================================
// main.bicepparam — 環境パラメータ設定ファイル
// =============================================================================
// main.bicep（設計図）に渡す具体的な設定値だけをここに分離しています。
// デプロイ前に PostgreSQL 管理者パスワードを環境変数へセットしてから実行してください。
//   例: export POSTGRES_ADMIN_PASSWORD='YourStrongPassword123!'
// =============================================================================

using './main.bicep'

// 主なリソースを配置するリージョン（東日本）
param location = 'japaneast'

// Static Web Apps 用リージョン（japaneast 非対応のため東アジア）
param staticWebAppLocation = 'eastasia'

// 環境名（リソース名・タグに反映されます）
param environmentName = 'prod'

// リソース名の先頭に付ける短い識別子（2〜8文字の英小文字）
param namePrefix = 'azsetup'

// Container Apps（Laravel）へ振り分ける URL パス一覧
// ※ これ以外のパス（ルート /*）はすべて Static Web Apps（Svelte）へ振り分けられます
param containerAppPaths = [
  '/api/*'
  '/app/*'
]

// PostgreSQL 管理者ユーザー名
param postgresAdminLogin = 'pgadmin'

// PostgreSQL 管理者パスワード（Git に直書きせず環境変数から安全に読み込み）
param postgresAdminPassword = readEnvironmentVariable('POSTGRES_ADMIN_PASSWORD')
