# Chika Mastering Lab 5.0.0 のリリース手順

ビルド番号は 50001、識別子は `dev.hazakura.ChikaMasteringLab` です。配布候補は macOS 15 以降の Apple Silicon 向けです。一般公開前にアプリ本体のライセンスと配布条件を決定してください。

## 配布候補を作る

1. `git status --short --branch` と `git diff --check` を確認し、対象のコミットを記録します。
2. [README](README.md) に従って `./test.sh` を実行します。開発ビルドで `dist/` が更新されるため署名の前に行います。
3. 手元の Developer ID Application 証明書の識別子を環境変数 `SIGN_IDENTITY` に設定し、次を実行します。証明書や秘密鍵をリポジトリに入れないでください。

```sh
SIGN_IDENTITY="${SIGN_IDENTITY:?Developer ID Application required}" ./build.sh
.venv/bin/python tests/standalone.py "dist/Chika Mastering Lab.app"
./package.sh
(cd dist/release && shasum -a 256 -c SHA256SUMS)
```

署名対象はアプリ本体、ヘルパー、同梱の動的ライブラリです。`package.sh` は Developer ID 署名、タイムスタンプ、Hardened Runtime を確認し、アプリの ZIP、コーデックのソース ZIP、SHA256SUMS を作ります。アップロードは行いません。

## 公証と公開前の確認

Apple に提出する許可と、同じチームの認証済みキーチェーンプロファイルを用意します。ZIP を提出し、公証結果が Accepted になった場合だけチケットを付けます。

```sh
xcrun notarytool submit dist/release/ChikaMasteringLab-5.0.0-macOS-arm64.zip \
  --keychain-profile "${NOTARY_PROFILE:?Keychain profile required}" --wait
```

Accepted を確認後、同じビルドに対して次の手順を実施します。

```sh
app="dist/Chika Mastering Lab.app"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=4 "$app"
./package.sh
(cd dist/release && shasum -a 256 -c SHA256SUMS)
```

- 公証後の ZIP を新しい場所に展開し、展開されたアプリに対して再度 `stapler validate`、`spctl`、`tests/standalone.py` を実行します。
- 開発環境のない別の Mac で、ダウンロードから初回起動、音源の追加、A〜D の切り替え、4 形式の書き出しをチェックします。
- GitHub の下書きに未公証の候補があれば、公証後の ZIP と SHA256SUMS に差し替えます。ソース ZIP も合わせてダウンロードし、チェックサムを再検証します。
- README とリリース本文の公開状態、バージョン、動作確認環境、制限を実態に合わせます。対象コミットと公開範囲を確認してから公開します。
