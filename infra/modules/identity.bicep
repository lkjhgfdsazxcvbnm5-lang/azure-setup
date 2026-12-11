// =============================================================================
// identity.bicep — User-Assigned Managed Identity（アプリ専用の自動認証 ID）
// =============================================================================
// @summary Container Apps が Key Vault / ACR / Blob Storage へパスワードレス認証するための
//          User-Assigned Managed Identity（Azure 上の専用サービスアカウント）を作成する。
//
// @see マネージド ID の概要:
//      https://learn.microsoft.com/ja-jp/entra/identity/managed-identities-azure-resources/overview
//
// @note 【なぜ SystemAssigned ではなく UserAssigned を使うのか？】
//       SystemAssigned（Container App 作成と同時に自動生成される ID）を使うと、
//       Container App 本体が完成するまで principalId が確定しないため、
//       「Key Vault / ACR に権限を付けてから Container App を作る」という順序が組めず
//       初回デプロイが権限エラーで失敗する（いわゆる鶏と卵問題）。
//       UserAssigned なら独立リソースとして先に作成できるため、
//       1) ID 作成 → 2) Key Vault / ACR / Blob へ RBAC 付与 → 3) Container App 作成
//       の順で 1 回のデプロイで確実に成功させられる。
//
// @note 【課金】
//       Managed Identity 自体の作成・維持は無料。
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
// 命名規則（Azure Cloud Adoption Framework）: id-<prefix>-<env>
// -----------------------------------------------------------------------------
resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

// -----------------------------------------------------------------------------
// 出力値（3 種類の ID の使い分け）
// - id          : ARM リソース ID（/subscriptions/.../userAssignedIdentities/...）
//                 → Container Apps の identity / registries / secrets 紐づけに使用
// - principalId : Microsoft Entra ID 上のオブジェクト ID（GUID）
//                 → Role Assignment（RBAC 権限付与）の principalId に使用
// - clientId    : アプリケーション（クライアント）ID（GUID）
//                 → コンテナ内環境変数 AZURE_CLIENT_ID に渡して SDK へ ID を明示
// -----------------------------------------------------------------------------
output id string = managedIdentity.id
output name string = managedIdentity.name
output principalId string = managedIdentity.properties.principalId
output clientId string = managedIdentity.properties.clientId
