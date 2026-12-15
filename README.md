# azure-setup

Laravel（Apache + PHP）と Svelte の Web アプリを動かすための Azure インフラ一式を、コード（**Bicep**）で自動構築するリポジトリです。

Azure Portal で画面をポチポチ操作しなくても、設定ファイルを書き換えてコマンドを実行するだけで、本番向けの安全な環境をまるごと作れます。

---

## 1. 全体のしくみ

すべてのアクセスはまず入口の **Application Gateway** が受け取り、セキュリティチェック（WAF）を通したあと、URL のパスに応じて裏側のアプリへ振り分けます。データベースやストレージはすべて社内ネットワーク（VNet）の内側に閉じ込めてあり、インターネットから直接アクセスできない構成です。

### システム構成図

![システム構成図](docs/images/system-architecture.jpg)

### ネットワーク構成図

![ネットワーク構成図](docs/images/network-topology.jpg)

> **Static Web Apps を使わない場合**  
> 設定ファイルで `enableStaticWebApp = false` にすると、Static Web Apps は作られず、すべてのアクセス（`/*`）が直接 **Container Apps（Laravel）** へ届きます。

---

## 2. はじめての手順（ステップバイステップ）

### ステップ 1：必要なツールを用意する
以下がインストールされていれば OK です。
- [Azure CLI (`az`)](https://learn.microsoft.com/cli/azure/install-azure-cli) — Azure をコマンド操作するツール
- [Bicep CLI (`bicep`)](https://learn.microsoft.com/azure/azure-resource-manager/bicep/install) — 設計図（`.bicep`）をビルドするツール
- [Visual Studio Code](https://code.visualstudio.com/) — `code azure-setup.code-workspace` で開くと推奨拡張機能が使えます

### ステップ 2：Azure にログインする
```bash
az login --use-device-code
az account list --output table
az account set --subscription "<使用するサブスクリプションIDまたは名前>"
```

### ステップ 3：設定ファイルを確認・編集する
構築する環境の名前・リージョン・各サービスのプランなどは、すべて **`infra/main.bicepparam`** 1 ファイルにまとまっています。

よく変更する設定：

| 設定名 | デフォルト値 | 意味 |
| :--- | :--- | :--- |
| `namePrefix` | `'azsetup'` | 作成されるリソース名の先頭に付く短い名前（英小文字 2〜8 文字） |
| `environmentName` | `'prod'` | 環境名（`'dev'` / `'stg'` / `'prod'`） |
| `enableStaticWebApp` | `true` | `true` で Static Web Apps を作成、`false` で Container Apps のみ構成 |
| `containerAppPaths` | `['/api/*', '/app/*']` | Laravel（Container Apps）へ振り分ける URL パス一覧 |
| `postgresAllowedIps` | `[]`（空） | 外部から PostgreSQL へ接続を許可する固定 IPv4 一覧（空なら VNet 内のみ） |
| `enableDbBackupJob` | `true` | 毎日の DB バックアップ用 Container Apps Job を作成するかどうか |
| `dbBackupCronExpression` | `'0 18 * * *'` | DB バックアップの実行スケジュール（UTC。`0 18 * * *` = 日本時間 03:00） |
| `dbBackupBlobAccessTier` | `'Cold'` | `db-backups` へアップロードする際の初期アクセス層（`'Hot'` / `'Cool'` / `'Cold'`） |
| `dbBackupBlobTierToCoolDays` | `0` | `db-backups` コンテナ内のダンプを Cool 層へ自動移動する日数（`0` で無効） |
| `dbBackupBlobTierToColdDays` | `0` | `db-backups` コンテナ内のダンプを Cold 層へ自動移動する日数（`0` で無効） |
| `dbBackupBlobRetentionDays` | `0` | `db-backups` コンテナ内のダンプを自動削除するまでの保持日数（`0` で自動削除なし） |
| `alertEmails` | `[]`（空） | 異常検知メールを送信する宛先一覧（空ならアラートを作成しない） |
| 各 `...SkuName` など | 本番向け設定 | PostgreSQL・Redis・App Gateway・Container Apps 等のプラン・スペック |

### ステップ 4：設計図にエラーがないかチェックする（Azure ログイン不要）
設定を書き換えたら、まずローカルで構文チェックを実行します。
```bash
bash scripts/validate.sh
```
`Validation succeeded.` と出れば OK です。

### ステップ 5：変更内容を事前確認する（What-If）
いきなり本番反映せず、「何が作られるか／変わるか」を事前に確認できます。  
PostgreSQL の管理者パスワードは Git に書かず、実行前に環境変数で渡します。
```bash
export POSTGRES_ADMIN_PASSWORD='<強固なパスワード>'
bash scripts/whatif.sh
```

### ステップ 6：Azure へデプロイする
```bash
export POSTGRES_ADMIN_PASSWORD='<強固なパスワード>'
bash scripts/deploy.sh
```
実行すると最初に変更内容の確認プロンプトが出るので、問題なければ承認して進めます。

### ステップ 7：自動生成されたドキュメントを確認する
デプロイが終わると、ローカル専用の **`generated/`** フォルダに 2 つの Markdown が自動生成されます（`.gitignore` 済みなので Git には載りません）。

- **`generated/system-overview.md`** — 実際に作られた構成図・リソース一覧・URL・CI/CD 用コマンド
- **`generated/cicd-credentials.md`** — ACR のログイン情報、Static Web Apps のトークン、Laravel `.env` 用スニペット（権限 `600`）

後からドキュメントだけ作り直したい場合や、ターミナルに一覧表示したい場合：
```bash
bash scripts/generate-docs.sh      # generated/ の 2 ファイルを再生成
bash scripts/show-outputs.sh       # ターミナル上に接続情報を表示
```

### 不要になった環境をまとめて削除する
リソースはすべて 1 つの Resource Group（既定: `rg-azsetup-prod`）にまとまっているため、以下のコマンドで一括削除できます。
```bash
bash scripts/destroy.sh               # rg-azsetup-prod を削除
bash scripts/destroy.sh <prefix> <env>
```

---

## 3. 作られる Azure リソース一覧

デフォルト設定（`namePrefix = 'azsetup'`、`environmentName = 'prod'`）でデプロイしたときに作られる主なリソースです。

### 入口とネットワーク
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **Application Gateway + WAF** | 外部からの窓口。攻撃（SQLi・XSS 等）を遮断し、URL パスごとに振り分け | `WAF_v2` / 最小 1〜最大 5 | `modules/app-gateway.bicep` |
| **Public IP** | Application Gateway に割り当てる固定のグローバル IP | `Standard` / 静的 / ゾーン冗長 | `modules/app-gateway.bicep` |
| **Virtual Network (VNet) + NSG** | Azure 内の専用ネットワーク（3 つのサブネットに分割し通信を制限） | `10.0.0.0/16` / NSG ×2 | `modules/network.bicep` |
| **Private Endpoint + Private DNS** | PostgreSQL・Redis・Key Vault・SWA を VNet 内部から閉域接続する仕組み | 最大 4 箇所（SWA オフ時は 3） | `modules/private-endpoint.bicep` |

### アプリとフロントエンド
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **Container Apps** | Apache + PHP + Laravel のコンテナを動かす実行基盤（自動スケール対応） | `2.0 vCPU / 4Gi` / 1〜5 台 | `modules/container-apps.bicep` |
| **Container Apps Job (DB Backup)** | 毎日 `pg_dump` して圧縮し、Managed Identity で Blob（Cold 層）へ直接保存する定期ジョブ | Cron `0 18 * * *` (JST 03:00) / `Cold` 層 | `modules/db-backup-job.bicep` |
| **Azure Container Registry (ACR)** | Docker イメージを保存する専用レジストリ（Push はキー、Pull は自動認証） | `Basic` | `modules/acr.bicep` |
| **Static Web Apps** | Svelte などの静的サイトを配信（`enableStaticWebApp = false` で作成スキップ） | `Standard` / `eastasia` | `modules/static-web-app.bicep` |

### データとファイル保管
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **PostgreSQL Flexible Server** | アプリのメインデータベース（初期 DB `appdb`・内部は Private Endpoint・外部は固定 IP 許可） | v16 / `Standard_B2s` / 32GB / バックアップ 7 日 / HA オフ | `modules/postgresql.bicep` |
| **Azure Cache for Redis** | キャッシュ・セッション・キュー用の高速メモリ DB（TLS 暗号化・完全閉域） | `Basic C0` (250MB) | `modules/redis.bicep` |
| **Blob Storage** | アップロード用 `uploads` と DB バックアップ用 `db-backups`（最初から `Cold` 層保存・自動削除なし）を保存 | `Standard_ZRS` / VNet 限定（Service Endpoint） | `modules/storage.bicep` |

### セキュリティ・管理・監視
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **Resource Group** | このプロジェクトの全リソースをひとまとめにする管理用の箱 | `rg-azsetup-prod` (`japaneast`) | `infra/main.bicep` |
| **Key Vault** | DB・Redis・Storage のパスワードやキーを安全に保管する金庫 | `Standard` / RBAC / 90 日保護 | `modules/key-vault.bicep` |
| **Managed Identity** | Container Apps がパスワードなしで ACR・Key Vault・Blob に接続するための ID | User-Assigned | `modules/identity.bicep` |
| **Log Analytics** | アプリの標準出力ログや Application Gateway のアクセスログを集約 | `PerGB2018` / 31 日保持 | `modules/log-analytics.bicep` |
| **Azure Monitor アラート** | 異常（停止・5xx・高負荷・DB バックアップ失敗・基盤障害）を検知してメール通知 | `alertEmails` 指定時のみ作成 | `modules/alerts.bicep` |

---

## 4. フォルダ構成

```text
.
├── docs/
│   └── images/                  # README 掲載用の構成図画像
│       ├── system-architecture.jpg
│       └── network-topology.jpg
├── infra/                       # Azure インフラの設計図（Bicep）
│   ├── main.bicep               # 全体をまとめるメイン設計図
│   ├── main.bicepparam          # ★ 普段編集する設定ファイル（名前・プラン・パス等）
│   └── modules/                 # リソースごとの部品ファイル（14 モジュール）
│       ├── acr.bicep
│       ├── alerts.bicep
│       ├── app-gateway.bicep
│       ├── container-apps.bicep
│       ├── db-backup-job.bicep
│       ├── identity.bicep
│       ├── key-vault.bicep
│       ├── log-analytics.bicep
│       ├── network.bicep
│       ├── postgresql.bicep
│       ├── private-endpoint.bicep
│       ├── redis.bicep
│       ├── static-web-app.bicep
│       └── storage.bicep
├── scripts/                     # よく使う操作をまとめたコマンド集
│   ├── validate.sh              # 構文チェック＆ビルド
│   ├── whatif.sh                # デプロイ前の差分確認
│   ├── deploy.sh                # デプロイ実行（完了後にドキュメント自動生成）
│   ├── generate-docs.sh         # generated/ 配下のドキュメントを再生成
│   ├── show-outputs.sh          # 接続情報をターミナルに表示
│   └── destroy.sh               # Resource Group ごと削除
├── generated/                   # デプロイ後にローカル生成されるドキュメント（.gitignore 済み）
├── README.md                    # このガイド
└── bicepconfig.json             # Bicep の静的チェックルール設定
```
