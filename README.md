# azure-setup

Azure の IaC（**Bicep**）を作成してリソース構築を試すための学習・検証用リポジトリです。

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
```bash
bash scripts/whatif.sh
```

### デプロイ（What-If 確認プロンプト付き）
```bash
bash scripts/deploy.sh
```

### 片付け（Resource Group の削除）
実験が終わったら不要な課金を防ぐため、Resource Group ごと削除してください。
```bash
bash scripts/destroy.sh            # rg-azsetup-dev を削除
bash scripts/destroy.sh azsetup stg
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
