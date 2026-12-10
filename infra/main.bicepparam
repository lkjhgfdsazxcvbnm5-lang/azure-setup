// =============================================================================
// main.bicepparam — 環境パラメータ設定ファイル
// =============================================================================
// @summary infra/main.bicep（設計図）に渡す具体的な設定値だけをここに分離する。
//          デプロイや What-If の前に PostgreSQL 管理者パスワードを環境変数へセットすること。
//            例: export POSTGRES_ADMIN_PASSWORD='YourStrongPassword123!'
//
// @see infra/main.bicep
// @see Application Gateway URL パスベースルーティング:
//      https://learn.microsoft.com/ja-jp/azure/application-gateway/url-route-overview
// =============================================================================

using './main.bicep'

// 主なリソースを配置するリージョン（東日本）
param location = 'japaneast'

// Static Web Apps 用リージョン（japaneast 非対応のため最寄りの東アジアを指定）
param staticWebAppLocation = 'eastasia'

// 環境名（リソース名・タグへ自動反映される）
param environmentName = 'prod'

// リソース名の先頭に付ける短い識別子（2〜8 文字の英小文字）
param namePrefix = 'azsetup'

// Container Apps（Laravel）へ振り分ける URL パス一覧
// ※ ここに列挙したパスは Laravel（HTTP:80）へ、それ以外のすべてのパス（/*）は
//   Static Web Apps（Svelte / HTTPS:443）へ自動振り分けされる
param containerAppPaths = [
  '/api/*'
  '/app/*'
]

// PostgreSQL 管理者ユーザー名
param postgresAdminLogin = 'pgadmin'

// PostgreSQL 管理者パスワード（Git に直書きせず環境変数から安全に読み込み）
param postgresAdminPassword = readEnvironmentVariable('POSTGRES_ADMIN_PASSWORD')
