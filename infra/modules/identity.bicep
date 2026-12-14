// =============================================================================
// identity.bicep — アプリ専用の自動認証 ID（Managed Identity）
// =============================================================================
// 【このファイルで作るもの】
//   Container Apps（Laravel）がパスワードなしで Key Vault・ACR・Blob Storage に
//   接続するための「Azure 専用の身分証（Managed Identity）」を作成します。
//
// 【ポイント】
//   ・アプリ本体より先にこの ID を作っておくことで、権限付与 → アプリ作成が 1 回で完了します
//   ・Managed Identity 自体の作成・維持は無料です
//
// 【参考リンク（Microsoft 公式ドキュメント）】
//   @see https://learn.microsoft.com/ja-jp/entra/identity/managed-identities-azure-resources/overview
// =============================================================================

@description('ユーザー割り当てマネージド ID の配置先リージョン。')
param location string

@description('リソース命名に使用する短い英小文字プレフィックス（2〜8 文字）。')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('デプロイ先の環境名（dev / stg / prod）。')
param environmentName string

@description('マネージド ID に付与するタグ。')
param tags object

// -----------------------------------------------------------------------------
// User-Assigned Managed Identity 本体
// リソース名: id-<prefix>-<env>
// -----------------------------------------------------------------------------
resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

// -----------------------------------------------------------------------------
// 他のモジュールへ渡す 3 種類の ID
// - id          : Container Apps にこの身分証を割り当てるときに使用
// - principalId : Key Vault / ACR / Blob Storage へのアクセス権限を付けるときに使用
// - clientId    : アプリ内の環境変数 AZURE_CLIENT_ID に渡す ID
// -----------------------------------------------------------------------------
output id string = managedIdentity.id
output name string = managedIdentity.name
output principalId string = managedIdentity.properties.principalId
output clientId string = managedIdentity.properties.clientId
