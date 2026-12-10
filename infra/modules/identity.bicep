// =============================================================================
// identity.bicep — User-Assigned Managed Identity（アプリ専用の自動認証 ID）
// =============================================================================
// 【役割】
//   Container Apps が他の Azure リソース（Key Vault / ACR / Blob Storage）へ
//   安全にアクセスするための「Azure 上の社員証（ID）」を作成します。
//
// 【なぜ SystemAssigned ではなく UserAssigned にするのか？】
//   SystemAssigned（Container App 付属の ID）だと、Container App を作る前に
//   Key Vault や ACR のアクセス権限を付与できず「鶏と卵」の依存関係エラーになります。
//   UserAssigned にして先に ID を作っておくことで、
//   1) ID 作成 → 2) Key Vault / ACR / Blob に権限付与 → 3) Container App 作成
//   の順で 1 回のデプロイで確実に成功させられます。
// =============================================================================

@description('Azure region for the user-assigned managed identity.')
param location string

@description('Short lowercase prefix used for resource naming.')
@minLength(2)
@maxLength(8)
param namePrefix string

@description('Deployment environment name.')
param environmentName string

@description('Tags applied to the managed identity.')
param tags object

// User-Assigned Managed Identity 本体
// 命名規則（CAF）: id-<prefix>-<env>
resource managedIdentity 'Microsoft.ManagedIdentity/userAssignedIdentities@2024-11-30' = {
  name: 'id-${namePrefix}-${environmentName}'
  location: location
  tags: tags
}

// 他のモジュールから参照するための出力
// - id          : Container Apps にこの ID を紐づける際に使用（ARM リソース ID）
// - principalId : RBAC（アクセス権限）を付与する際に使用（Entra ID 上のオブジェクト ID）
// - clientId    : アプリ側（AZURE_CLIENT_ID 環境変数）でどの ID を使うか指定する際に使用
output id string = managedIdentity.id
output name string = managedIdentity.name
output principalId string = managedIdentity.properties.principalId
output clientId string = managedIdentity.properties.clientId
