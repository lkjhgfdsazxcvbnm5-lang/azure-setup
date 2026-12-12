# azure-setup

Apache + PHP + Laravel アプリの本番構成を想定し、Azure の IaC（**Bicep**）でリソース一式を自動構築するためのリポジトリです。

## 構成イメージ

```text
[ユーザー]
   └─► Application Gateway + WAF_v2 (パブリック入口・パスベースルーティング)
          └─► [VNet: 10.0.0.0/16]
                ├─► (/* ルート) Static Web Apps (Svelte / Private Endpoint 経由で完全閉域)
                └─► (/api/*, /app/* 等) Container Apps (Apache + PHP + Laravel / 内部限定)
                      ├─► ACR (Docker イメージ取得: Managed Identity 認証)
                      ├─► Key Vault (Private Endpoint 経由でパスワード取得)
                      ├─► PostgreSQL Flexible Server (snet-db に完全閉域)
                      ├─► Redis (Private Endpoint 経由で完全閉域)
                      ├─► Blob Storage (Private Endpoint 経由で完全閉域)
                      └─► Log Analytics (アプリ＆AppGW ログ集約)
```

## 作成される Azure リソース一覧

デフォルト設定（`namePrefix = 'azsetup'`、`environmentName = 'prod'`、`location = 'japaneast'`）でデプロイした際に作成されるリソースです。

| カテゴリ | Azure リソース | 命名パターン | 主な SKU / 設定 | 役割 | モジュール |
| :--- | :--- | :--- | :--- | :--- | :--- |
| 管理 | Resource Group | `rg-azsetup-prod` | `japaneast` | 全リソースをまとめる箱（削除も一括） | `infra/main.bicep` |
| 認証・権限 | User-Assigned Managed Identity | `id-azsetup-prod` | RBAC 付与先 | Container Apps から Key Vault / ACR / Blob への自動認証 ID | `modules/identity.bicep` |
| 監視・ログ | Log Analytics Workspace | `log-azsetup-prod` | `PerGB2018` / 90 日保持 | Container Apps・AppGW のログ集約 | `modules/log-analytics.bicep` |
| ネットワーク | Virtual Network | `vnet-azsetup-prod` | `10.0.0.0/16`（4 サブネット） | 閉域ネットワーク基盤（`snet-appgw` / `snet-aca` / `snet-db` / `snet-pe`） | `modules/network.bicep` |
| ネットワーク | Network Security Group (×3) | `nsg-{appgw,aca,db}-azsetup-prod` | 最小権限ルール | サブネット単位の通信制御（80/443・5432 等） | `modules/network.bicep` |
| ネットワーク | Private Endpoint & Private DNS (×4) | `pe-{blob,redis,kv,swa}-azsetup-prod` | `snet-pe` 配置 | Blob / Redis / Key Vault / Static Web Apps の VNet 完全閉域化と名前解決 | `modules/private-endpoint.bicep` |
| 入口・防御 | Public IP Address | `pip-agw-azsetup-prod` | `Standard` / 静的 / ゾーン冗長 | Application Gateway の外部公開 IP | `modules/app-gateway.bicep` |
| 入口・防御 | WAF Policy | `waf-azsetup-prod` | `OWASP 3.2` / `Prevention` | SQLi・XSS 等の Web 攻撃を自動遮断 | `modules/app-gateway.bicep` |
| 入口・防御 | Application Gateway (+ 診断設定) | `agw-azsetup-prod` | `WAF_v2` / パスベース / ゾーン冗長 / min 1〜max 5 | `/*` → Svelte (Static Web Apps)、`containerAppPaths`（`/api/*`, `/app/*` 等）→ Laravel へ振り分け | `modules/app-gateway.bicep` |
| アプリ基盤 | Container Apps Environment | `cae-azsetup-prod` | 内部限定 (`internal: true`) / ゾーン冗長 | VNet 統合されたコンテナ実行環境 | `modules/container-apps.bicep` |
| アプリ基盤 | Container App | `ca-azsetup-prod` | `0.5 vCPU / 1Gi` / min 1〜max 5 | Apache + PHP + Laravel コンテナ実行（`/api/*`, `/app/*` 等） | `modules/container-apps.bicep` |
| コンテナ | Azure Container Registry (+ RBAC) | `crazsetupprod<hash>` | `Standard` / 管理者キー有効 + `AcrPull` | Docker イメージ保管（キーで Push、Managed Identity で Pull） | `modules/acr.bicep` |
| フロント | Static Web Apps | `stapp-azsetup-prod` | `Standard` / `eastasia` / 公開遮断 | Svelte フロントエンド配信（AppGW ルート `/*` → Private Endpoint 経由） | `modules/static-web-app.bicep` |
| DB | PostgreSQL Flexible Server (+ DB / Private DNS) | `psql-azsetup-prod-<hash>` | `Standard_D2ds_v4` / v16 / ゾーン冗長 HA / 64GB | メイン DB（初期 DB `appdb`、`snet-db` 委任で完全閉域） | `modules/postgresql.bicep` |
| キャッシュ | Azure Cache for Redis | `redis-azsetup-prod-<hash>` | `Standard C1` / TLS 1.2 / 公開遮断 | セッション・キャッシュ・キュー用ストア（Private Endpoint 接続） | `modules/redis.bicep` |
| ストレージ | Storage Account & Blob Container (+ RBAC) | `stazsetup<hash>` (`uploads`) | `Standard_ZRS` / 公開遮断 + `Blob Data Contributor` | アップロード画像・ファイル保存（Private Endpoint 接続） | `modules/storage.bicep` |
| 機密管理 | Key Vault (+ Secrets / RBAC) | `kv-azsetup-prod-<hash>` | `Standard` / RBAC / パージ保護 90 日 / 公開遮断 | DB・Redis・Storage のパスワード／キー保管と安全参照 | `modules/key-vault.bicep` |

## 前提条件
- [Azure CLI (`az`)](https://learn.microsoft.com/cli/azure/install-azure-cli)
- [Bicep CLI (`bicep`)](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install)
- [Visual Studio Code](https://code.visualstudio.com/) + 推奨拡張機能（`azure-setup.code-workspace` または `.vscode/extensions.json` に定義済み）

## セットアップ

### 1. VS Code ワークスペースを開く
```bash
code azure-setup.code-workspace
```

### 2. Azure へログイン・サブスクリプション選択
```bash
az login --use-device-code
az account list --output table
az account set --subscription "<SUBSCRIPTION_ID_OR_NAME>"
```

## 使い方

### ローカル構文チェック・ビルド（Azure ログイン不要）
```bash
bash scripts/validate.sh
```

### 変更差分の事前確認（What-If）
デプロイ・What-If 実行前に、PostgreSQL 管理者パスワードを環境変数へセットしてください。
```bash
export POSTGRES_ADMIN_PASSWORD='<STRONG_PASSWORD>'
bash scripts/whatif.sh
```

### デプロイ（What-If 確認プロンプト付き）
デプロイ完了後、ローカル確認用のシステム構成ドキュメント（`generated/system-overview.md`）と CI/CD 接続情報（`generated/cicd-credentials.md`）が自動生成されます（`generated/` は `.gitignore` 済み）。
```bash
export POSTGRES_ADMIN_PASSWORD='<STRONG_PASSWORD>'
bash scripts/deploy.sh
```

### ドキュメント・接続情報の再生成／確認
```bash
bash scripts/generate-docs.sh      # generated/ 配下の Markdown 2 ファイルを再生成
bash scripts/show-outputs.sh       # ターミナル上に接続情報を一覧表示
```

### 片付け（Resource Group の削除）
不要になった環境を削除する場合は、課金を防ぐため Resource Group ごと削除してください。
```bash
bash scripts/destroy.sh               # rg-azsetup-prod を削除
bash scripts/destroy.sh <prefix> <env>
```

## ディレクトリ構成
```text
.
├── .devcontainer/
│   └── devcontainer.json
├── .vscode/
│   ├── extensions.json
│   └── settings.json
├── infra/
│   ├── main.bicep
│   ├── main.bicepparam
│   └── modules/
│       ├── acr.bicep
│       ├── app-gateway.bicep
│       ├── container-apps.bicep
│       ├── identity.bicep
│       ├── key-vault.bicep
│       ├── log-analytics.bicep
│       ├── network.bicep
│       ├── postgresql.bicep
│       ├── private-endpoint.bicep
│       ├── redis.bicep
│       ├── static-web-app.bicep
│       └── storage.bicep
├── scripts/
│   ├── deploy.sh
│   ├── destroy.sh
│   ├── show-outputs.sh
│   ├── validate.sh
│   └── whatif.sh
├── .editorconfig
├── .gitignore
├── AGENTS.md
├── README.md
├── azure-setup.code-workspace
└── bicepconfig.json
```
