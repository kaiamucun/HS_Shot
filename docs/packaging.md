# macOSインストーラの作成

```sh
./scripts/build-app.sh
# 生成したアプリで画面収録権限と撮影・編集・保存を確認する
./scripts/build-pkg.sh
```

`dist/HS-Shot-X.Y.Z.pkg` と `dist/HS-Shot-X.Y.Z.pkg.sha256` を作成します。バージョンはアプリの `Info.plist` から読み取ります。別の入力・出力先も指定できます。

```sh
./scripts/build-pkg.sh "/path/to/HS Shot.app" "/path/to/HS-Shot.pkg"
```

PKGには `/Applications/HS Shot.app` だけを含めます。インストールスクリプトはありません。別フォルダにある同じアプリのコピーへインストール先が変更されないよう、パッケージの再配置を無効にしています。既存のライブラリやユーザー設定はパッケージに含めません。

パッケージ作成時にはアプリを再ビルド・再署名しません。署名済みアプリをコピーし、PKGを展開して署名とアプリ内の全ファイルの一致を検証します。作成したMac固有のアクセス権・隔離属性などの拡張メタデータは同梱しません。生成時の検証では実際のインストールは行いません。

現在のビルドスクリプトが作成するアプリは開発用のローカル署名です。PKGは署名なしで、Appleの公証も行っていません。ダウンロード後の起動・インストールはmacOSのセキュリティ確認の対象になります。Developer IDによる署名・公証済みの製品として配布しないでください。

公開前には、実機で確認した最終アプリからPKGを生成し、次のコマンドで内容とハッシュを確認してください。

```sh
pkgutil --payload-files dist/HS-Shot-1.5.0.pkg
```

ハッシュ照合は `.sha256` とPKGがあるディレクトリで実行します。たとえば次の通りです。

```sh
cd dist
shasum -a 256 -c HS-Shot-1.5.0.pkg.sha256
```

## アプリ内の更新確認に対応する配布

アプリの `CFBundleShortVersionString` が `X.Y.Z` なら、対応するソースコミットに `vX.Y.Z` タグを付けます。[HS ShotのGitHub Releases](https://github.com/kaiamucun/HS_Shot/releases) に `HS-Shot-X.Y.Z.pkg` と `HS-Shot-X.Y.Z.pkg.sha256` を添付して公開してください。一般リリースとプレリリースの両方が対象です。公開後は両ファイルを未ログインで取得し、ダウンロードした `.sha256` でPKGを照合します。


v1.5.0では同じビルドから `./scripts/build-downloads.sh` でDMG、ZIP、各SHA-256とローカル用HTMLを作ります。`./scripts/build-pkg.sh` で従来のアプリ内更新用PKGも生成します。GitHub Releasesには3形式と各SHA-256を添付します。v1.4.1はPKGを使い、v1.5.0は同じ版のDMGを優先します。ZIPはコマンドでの更新に使えます。詳しくは[インストール方法](installation.md)を参照してください。
