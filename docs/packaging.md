# macOSインストーラの作成

```sh
./scripts/build-app.sh
# 生成したアプリで画面収録権限と撮影・編集・保存を確認する
./scripts/build-pkg.sh
```

`dist/Waco-X.Y.Z.pkg` と `dist/Waco-X.Y.Z.pkg.sha256` を作成します。バージョンはアプリの `Info.plist` から読み取ります。別の入力・出力先も指定できます。

```sh
./scripts/build-pkg.sh "/path/to/Waco.app" "/path/to/Waco.pkg"
```

PKGには `/Applications/Waco.app` だけを含めます。インストールスクリプトはありません。別フォルダにある同じアプリのコピーへインストール先が変更されないよう、パッケージの再配置を無効にしています。既存のライブラリやユーザー設定はパッケージに含めません。

パッケージ作成時にはアプリを再ビルド・再署名しません。署名済みアプリをコピーし、PKGを展開して署名とアプリ内の全ファイルの一致を検証します。作成したMac固有のアクセス権・隔離属性などの拡張メタデータは同梱しません。生成時の検証では実際のインストールは行いません。

現在のビルドスクリプトが作成するアプリは開発用のローカル署名です。PKGは署名なしで、Appleの公証も行っていません。ダウンロード後の起動・インストールはmacOSのセキュリティ確認の対象になります。Developer IDによる署名・公証済みの製品として配布しないでください。

公開前には、実機で確認した最終アプリからPKGを生成し、次のコマンドで内容とハッシュを確認してください。

```sh
pkgutil --payload-files dist/Waco-1.5.3.pkg
```

ハッシュ照合は `.sha256` とPKGがあるディレクトリで実行します。たとえば次の通りです。

```sh
cd dist
shasum -a 256 -c Waco-1.5.3.pkg.sha256
```

## アプリ内の更新確認に対応する配布

`./scripts/build-downloads.sh` で、署名した同一のアプリから次の5ファイルとそれぞれの `.sha256`、オフライン用HTMLを作成します。対応するソースコミットに `vX.Y.Z` タグを付け、[GitHub Releases](https://github.com/kaiamucun/HS_Shot/releases) にHTML以外の10ファイルを添付します。

- `Waco-X.Y.Z.dmg`、`Waco-X.Y.Z.zip`、`Waco-X.Y.Z.pkg` は新規インストールとWacoからの更新用です。
- `HS-Shot-X.Y.Z.pkg`、`HS-Shot-X.Y.Z.zip` は旧クライアントからの更新用です。以前のアプリの場所を維持するため、外側のフォルダ名だけを `HS Shot.app` としています。v1.4.1とv1.5.0の更新機能はこのPKGを検出します。旧名のZIPはv1.5.0のコマンド更新で使います。

公開後は未ログインで各ファイルを取得し、SHA-256を照合します。ユーザー向け手順は[インストール方法](installation.md)を参照してください。
