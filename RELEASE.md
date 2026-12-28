# Chika Mastering Lab 6.1.0 Beta 2 のリリース手順

タグは `v6.1.0-beta.2`、ビルド番号は 61002、識別子は `dev.hazakura.ChikaMasteringLab` です。ベータ版は macOS 15 以降の Apple Silicon 向けです。アプリ本体には [MIT License](LICENSE) を付け、FFmpeg・LAME・audio.cpp のライセンス表示とソースを同梱します。Apollo モデル（CC BY-SA 4.0）は任意アドオンで、アプリには同梱しません。既存の `v6.1.0-beta.1` と `v6.0.0-beta.1` の公開タグ・配布物は動かさず、今回の修正と追加 7 項目は新しい版として扱います。

Beta 2 は、リストア β の追加 7 項目を任意・初期値 OFF で含みます。限定 Apollo は、帯域マスク・前後フェード・無音保護を反映した実際の候補音声でピークと改善量を再判定し、4 dB を超える場合は混合率を下げ、改善 0.5 dB 未満や不合格は見送ります。曲別画面は通常の 2mix 経路と伴奏経路の秒数を区別し、限定 Apollo を見送った場合の注意を一度だけ表示します。モデル検証中は選曲の切り替えをロックします。

## 配布候補を作る

1. `build.sh` の `ChikaReleaseVersion` と `CFBundleVersion`、テスト、README、リリース本文を照合します。`git status --short --branch` と `git diff --check` を確認し、対象のコミットを記録します。未追跡の必要なヘッダとテストを取りこぼさず、`runs/`、検証素材、手順書、プレビュー生成物は公開対象に含めません。
2. 隔離コピーで `./test.sh` と `tests/check-restore.sh` を実行し、実 Apollo・実 BS-RoFormer、追加 7 項目の単独・併用、失敗・中止・復帰、4 形式を確認します。`restore_options_unit.py`、`localized_reporting_unit.py`、`prelistening_fixes_unit.py`、`StudioFlow`、`check-v6-ui.sh` も確認し、テストフックや絶対パスが配布版に混入していないことを検査します。既知の DeHarsh 再実行差は許容幅を広げず、失敗と再実行を記録します。開発ビルドで `dist/` が更新されるため署名の前に行います。`tests/standalone.py` は、同梱するすべての実行ファイルとライブラリの最低 OS が 15.0 以下であることも検査します。実機で Finder／Dock のアイコン、ウィンドウ幅による 4／3 ペイン切替、ⓘ のホバーとクリック、キーボード操作を確認します。
3. 手元の Developer ID Application 証明書の識別子を環境変数 `SIGN_IDENTITY` に設定し、次を実行します。証明書や秘密鍵をリポジトリに入れないでください。

```sh
SIGN_IDENTITY="${SIGN_IDENTITY:?Developer ID Application required}" ./build.sh
.venv/bin/python tests/standalone.py "dist/Chika Mastering Lab.app"
./package.sh
(cd dist/release && shasum -a 256 -c SHA256SUMS)
```

署名対象はアプリ本体、ヘルパー、同梱の動的ライブラリです。Apollo 最小ランタイム `audiocpp_cli` も `--timestamp --options runtime` と `codesign --verify --deep --strict` の対象です。`package.sh` は Developer ID 署名、タイムスタンプ、Hardened Runtime を確認し、アプリの ZIP、コーデック／Apollo のソース ZIP、SHA256SUMS を作ります。CodecSources ZIP には `apollo.sh` と固定 audio.cpp タールも含まれます。アップロードは行いません。配布物には Apollo／BS-RoFormer のモデル本体、テストフック、個人の素材・記録、絶対パスを含めません。

## Apple 公証

配布に使った Developer ID と同じチームの認証情報を、以下のどちらかの方法で環境変数に設定します。

- キーチェーンに登録済みの場合は `NOTARY_PROFILE` にプロファイル名を指定します。
- App Store Connect の場合は `APPLE_API_KEY_PATH` に秘密鍵ファイルのパス、`APPLE_API_KEY` にキー ID を指定します。標準の `AuthKey_<ID>.p8` 形式なら ID を省略できます。チーム用キーには `APPLE_API_ISSUER` を設定します。個人用キーの場合は未設定にします。

秘密鍵や認証情報はプロジェクト外で管理してください。キーチェーンのプロファイルを優先します。

```sh
./notarize.sh check
```

署名、同梱ライセンス、ZIP の SHA-256、展開したアプリの動作を確認し、Apple への認証をテストします。アプリの送信は行いません。

Apple に送信する配布候補が確定したら、次のコマンドでアプリ ZIP を提出します。

```sh
./notarize.sh submit
```

処理待ちで中断した場合は、同じ ZIP を保持したまま `./notarize.sh resume` で再開できます。提出記録と判定ログは `.build/notary/` 内の ZIP のハッシュ値ごとのフォルダに保存されます。

Apple が Accepted を返し、判定ログの SHA-256 が提出物と一致したら、展開したコピーにチケットを付けます。再圧縮の前後で署名、チケット、配布ポリシー、Gatekeeper を確認し、展開後のアプリで書き出しテストを実行します。検証を通った配布物だけが `dist/notarized/` に出力されます。`dist/release/` には提出前の ZIP を保持します。

## 公開前の確認

1. `(cd dist/notarized && shasum -a 256 -c SHA256SUMS)` を実行します。
2. GitHub の下書きに公証済みアプリ ZIP、コーデックのソース ZIP、SHA256SUMS を添付します。下書きから再取得し、ローカルのハッシュ値との一致を確認します。
3. ダウンロードしたアプリを別のフォルダに展開し、次を実行します。

```sh
app="Chika Mastering Lab.app"
codesign --verify --deep --strict "$app"
xcrun stapler validate "$app"
syspolicy_check distribution "$app"
spctl --assess --type execute --verbose=4 "$app"
```

4. 開発環境のない別の Mac でも、ブラウザからダウンロードし、初回起動、音源の追加、A〜D の切り替え、4 形式の書き出しを確認します。
5. README とリリース本文の公開状態、対象コミット、バージョン、動作確認環境を見直します。ベータ版には GitHub の Pre-release を指定します。公開後はタグを動かさず、修正版には新しい版番号を使います。公開 URL からもう一度 ZIP を取得し、同じ検証を行います。
