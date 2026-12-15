# AGENTS.md — `azure-setup`

## プロジェクト概要
このリポジトリは、**Bicep** を使って Azure の IaC（Infrastructure as Code）を作成し、リソースの検証・構築を学ぶための実験プロジェクトです。

## ディレクトリ構成
- `infra/main.bicep`: サブスクリプションスコープのエントリーポイント（Resource Group 作成・モジュール呼び出し）
- `infra/modules/`: リソースファミリー単位の Bicep モジュール（`identity.bicep`, `network.bicep`, `private-endpoint.bicep`, `log-analytics.bicep`, `key-vault.bicep`, `acr.bicep`, `storage.bicep`, `static-web-app.bicep`, `postgresql.bicep`, `redis.bicep`, `container-apps.bicep`, `db-backup-job.bicep`, `tls-cert-job.bicep`, `app-gateway.bicep`, `alerts.bicep`）
- `infra/main.bicepparam`: 環境パラメータ定義（`dev` / `stg` / `prod`）
- `scripts/`: 検証・What-If・デプロイ・削除用シェルスクリプト
- `.vscode/` & `azure-setup.code-workspace`: VS Code ワークスペース設定と推奨拡張機能
- `.devcontainer/`: Dev Container 設定
- `bicepconfig.json`: Bicep Linter ルール設定

## ホスト環境に導入済みのツール（全ユーザー共通）
- **Azure CLI (`az`)**: `2.94.1`（`/usr/bin/az`）
- **Bicep CLI (`bicep`)**: `0.49.2`（`/usr/local/bin/bicep`、`/etc/profile.d/azure-bicep.sh` で `AZURE_BICEP_USE_BINARY_FROM_PATH=true` を設定済み）
- **GitHub CLI (`gh`)**: `2.106.1`（`/usr/bin/gh`）

## 標準コマンド
- ローカル検証（Azure ログイン不要）: `bash scripts/validate.sh`
- 差分確認（What-If）: `bash scripts/whatif.sh`
- デプロイ（What-If 確認付き）: `bash scripts/deploy.sh`
- TLS 証明書登録（Key Vault）: `bash scripts/import-cert.sh <pfx-file | --self-signed domain>`
- リソースグループ削除: `bash scripts/destroy.sh [namePrefix] [env]`（デフォルト: `azsetup` `dev`）

## エージェント向け運用ルール
1. **デプロイ前の検証と What-If 必須**:
   - リソース作成・変更を行う前には必ず `bash scripts/validate.sh` と `bash scripts/whatif.sh` を実行し、What-If の結果をユーザーに提示すること。
   - **ユーザーの明示的な承認なしにデプロイ（`deploy.sh` / `az deployment ... create`）や削除（`destroy.sh` / `az group delete`）を実行しないこと。**
2. **機密情報の保護**:
   - シークレット、パスワード、API キー、サブスクリプション ID、テナント ID、`.azure/` ディレクトリ、`.env`、`*.local.bicepparam`、`*.parameters.local.json` をコミット・出力しないこと。
   - Bicep でシークレットを受け取るパラメータには必ず `@secure()` デコレータを付けること。
3. **命名規則・タグ・リージョン**:
   - 命名規則は Microsoft Cloud Adoption Framework (CAF) の略称に従い、`<type-abbr>-<prefix>-<env>` とすること（例: `rg-azsetup-dev`、Storage Account は英小文字・数字のみ最大 24 文字の制約に合わせて `st...`）。
   - 必須タグ `{ project: 'azure-setup', env: environmentName, managedBy: 'bicep' }` をリソースグループおよび主要リソースへ付与すること。
   - デフォルトリージョンは `japaneast` を使用すること。
4. **コスト管理**:
   - 学習・検証用途のため、最小・最安の SKU（例: `Standard_LRS`）を選択すること。
   - 実験完了後は不要な課金を防ぐため、作成した Resource Group を `scripts/destroy.sh` で削除するよう案内・対応すること。
5. **モジュール設計とドキュメント同期**:
   - モジュールは `infra/modules/` 配下に配置し、1 モジュール 1 リソースファミリーを原則とすること。
   - ディレクトリ構成やコマンドを変更した場合は、`README.md` とこの `AGENTS.md` もあわせて更新すること。
6. **コミット規約**:
   - コミットメッセージは Conventional Commits（例: `feat: ...`, `fix: ...`, `chore: ...`, `docs: ...`）に従うこと。
