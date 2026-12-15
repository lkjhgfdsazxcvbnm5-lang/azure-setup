# azure-setup

Laravel（Apache + PHP）と静的 Web App（Static Web Apps）の Web アプリを動かすための Azure インフラ一式を、コード（**Bicep**）で自動構築するリポジトリです。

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

> **ローカル専用ファイル（`infra/main.local.bicepparam`）について（おすすめ）**  
> パスワード・実メールアドレス・独自ドメインなど Git に載せたくない値は、`infra/main.bicepparam` をコピーして **`infra/main.local.bicepparam`**（`.gitignore` 済み）を作り、そこに直接記入して使えます。  
> `infra/main.local.bicepparam` があると、VS Code の Bicep 拡張機能（`Show Deployment Pane`）からも環境変数なしでそのままデプロイでき、`scripts/whatif.sh`・`scripts/deploy.sh` 等も自動でそちらを優先使用します。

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
| `alertEmails` | `[]`（空） | 異常検知・予算アラートの通知先メールアドレス一覧（空なら作成しない） |
| `monthlyBudgetAmount` | `0` | 月額コスト予算アラート上限（請求通貨。`0` で無効。実績 80/100%・予測 100% で通知） |
| `wafMode` | `'Prevention'` | WAF モード（`'Detection'` = ログのみ / `'Prevention'` = 遮断） |
| `healthCheckPath` | `''`（空） | AppGW・Container Apps 共通のヘルスチェック URL（例: `'/up'`） |
| `msGraphClientId` 等 | `''`（空） | Microsoft Graph API メール送信設定（シークレットは環境変数 `MS_GRAPH_CLIENT_SECRET` 経由） |
| `tlsMode` | `'none'` | HTTPS / TLS モード（`'none'` / `'manual'` / `'auto'`） |
| `customDomain` | `''`（空） | 独自ドメイン名（例: `'app.example.com'`。相手先 DNS の A レコード向け） |
| `tlsCertificateName` | `'appgw-tls-cert'` | Key Vault 上の証明書名（`'manual'` / `'auto'` 共通） |
| `acmeEmail` | `''`（空） | Let's Encrypt 登録・期限通知用メールアドレス（`tlsMode = 'auto'` 時必須） |
| `acmeUseStaging` | `false` | Let's Encrypt ステージング環境（検証用）を使うかどうか |
| `certRenewCronExpression` | `'0 19 * * 0'` | 証明書更新チェックの Cron（UTC。毎週日曜 JST 04:00） |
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
# 任意（Laravel APP_KEY / Microsoft Graph API メール送信を使う場合）:
# export LARAVEL_APP_KEY='base64:...'
# export MS_GRAPH_CLIENT_SECRET='<クライアントシークレット>'
bash scripts/whatif.sh
```

### ステップ 6：Azure へデプロイする
```bash
export POSTGRES_ADMIN_PASSWORD='<強固なパスワード>'
bash scripts/deploy.sh
```
実行すると最初に変更内容の確認プロンプトが出るので、問題なければ承認して進めます。

### ステップ 7：HTTPS / TLS を有効化する（手動証明書 or Let's Encrypt 自動更新）

相手先 DNS の **A レコード** に AppGW の固定パブリック IP を設定してもらった後、`infra/main.bicepparam` の `tlsMode` で **手動証明書（`'manual'`）** または **Let's Encrypt 自動更新（`'auto'`）** を選べます（Azure DNS 不要）。

#### パターン A：手動で証明書を用意する（`tlsMode = 'manual'`）
1. 用意した PFX 証明書を Key Vault へ登録：
   ```bash
   bash scripts/import-cert.sh /path/to/cert.pfx [pfxパスワード]
   ```
2. `infra/main.bicepparam` で `tlsMode = 'manual'`、`customDomain = 'app.example.com'` を設定し、`bash scripts/deploy.sh` を実行。
3. 将来の更新時は `scripts/import-cert.sh` で新しい PFX を再登録するだけで、AppGW へ無停止で自動反映されます。

#### パターン B：Let's Encrypt で自動取得・自動更新する（`tlsMode = 'auto'`）
1. 初回のみブートストラップ用の仮証明書を Key Vault へ登録：
   ```bash
   bash scripts/import-cert.sh --self-signed app.example.com
   ```
2. `infra/main.bicepparam` で `tlsMode = 'auto'`、`customDomain = 'app.example.com'`、`acmeEmail = 'ops@example.com'` を設定し、`bash scripts/deploy.sh` を実行。
3. 自動更新ジョブを 1 回手動実行して本物の Let's Encrypt 証明書へ差し替え（以降は毎週自動で期限チェック＆更新）：
   ```bash
   az containerapp job start -n caj-cert-azsetup-prod -g rg-azsetup-prod
   ```

> **Laravel 側の設定メモ**  
> AppGW で HTTPS 終端しているため、Laravel 側で `TrustProxies`（AppGW サブネット `10.0.0.0/24` からの `X-Forwarded-*` ヘッダー信頼）を有効にしておくと `route()` / `asset()` 等が正しく `https://` で生成されます（`APP_URL` は Bicep から自動注入されます）。

### ステップ 8：自動生成されたドキュメントを確認する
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
| **Container Apps Job (TLS Cert)** | Let's Encrypt HTTP-01 で証明書を自動取得・更新し Key Vault へ登録（`tlsMode = 'auto'` 時のみ） | Cron `0 19 * * 0` (JST 日曜 04:00) | `modules/tls-cert-job.bicep` |
| **Azure Container Registry (ACR)** | Docker イメージを保存する専用レジストリ（Push はキー、Pull は自動認証） | `Basic` | `modules/acr.bicep` |
| **Static Web Apps** | 静的 Web App（フロントエンド）を配信（`enableStaticWebApp = false` で作成スキップ） | `Standard` / `eastasia` | `modules/static-web-app.bicep` |

### データとファイル保管
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **PostgreSQL Flexible Server** | アプリのメインデータベース（初期 DB `appdb`・内部は Private Endpoint・外部は固定 IP 許可） | v16 / `Standard_B2s` / 32GB / バックアップ 7 日 / HA オフ | `modules/postgresql.bicep` |
| **Azure Managed Redis** | キャッシュ・セッション・キュー用の高速メモリ DB（TLS 暗号化・ポート 10000・完全閉域） | `Balanced_B0` (0.5GB・HA 有効) | `modules/redis.bicep` |
| **Blob Storage** | アップロード用 `uploads` と DB バックアップ用 `db-backups`（最初から `Cold` 層保存・自動削除なし）を保存 | `Standard_ZRS` / VNet 限定（Service Endpoint） | `modules/storage.bicep` |

### セキュリティ・管理・監視
| リソース | 役割（ひとこと説明） | デフォルト設定 | 担当ファイル |
| :--- | :--- | :--- | :--- |
| **Resource Group** | このプロジェクトの全リソースをひとまとめにする管理用の箱 | `rg-azsetup-prod` (`japaneast`) | `infra/main.bicep` |
| **Key Vault** | DB・Redis・Storage のパスワードやキーを安全に保管する金庫 | `Standard` / RBAC / 90 日保護 | `modules/key-vault.bicep` |
| **Managed Identity** | Container Apps がパスワードなしで ACR・Key Vault・Blob に接続するための ID | User-Assigned | `modules/identity.bicep` |
| **Log Analytics** | アプリの標準出力ログや Application Gateway のアクセスログを集約 | `PerGB2018` / 31 日保持 | `modules/log-analytics.bicep` |
| **Azure Monitor アラート & 予算** | 異常（停止・5xx・高負荷・ジョブ失敗・基盤障害）および月額予算超過（80/100%）をメール通知 | `alertEmails` 指定時のみ作成 | `modules/alerts.bicep` |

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
│   └── modules/                 # リソースごとの部品ファイル（15 モジュール）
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
│       ├── storage.bicep
│       └── tls-cert-job.bicep
├── scripts/                     # よく使う操作をまとめたコマンド集
│   ├── validate.sh              # 構文チェック＆ビルド
│   ├── whatif.sh                # デプロイ前の差分確認
│   ├── deploy.sh                # デプロイ実行（完了後にドキュメント自動生成）
│   ├── import-cert.sh           # Key Vault への TLS 証明書登録（manual / auto 初期用）
│   ├── generate-docs.sh         # generated/ 配下のドキュメントを再生成
│   ├── show-outputs.sh          # 接続情報をターミナルに表示
│   └── destroy.sh               # Resource Group ごと削除
├── generated/                   # デプロイ後にローカル生成されるドキュメント（.gitignore 済み）
├── README.md                    # このガイド
└── bicepconfig.json             # Bicep の静的チェックルール設定
```
