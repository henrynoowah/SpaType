<p align="center">
  <img src="Resources/AppIcon.png" width="160" alt="SpaType icon">
</p>

<h1 align="center">SpaType</h1>

<p align="center">入力ソースを間違えて打った文字に気づいて、本当に打ちたかった言語で打ち直してくれる macOS メニューバーアプリ</p>

<p align="center"><a href="https://henrynoowah.github.io/SpaType/ja.html">ウェブサイト</a> · <a href="README.md">English</a> · <a href="README.ko.md">한국어</a> · <b>日本語</b></p>

> 名前の由来は、韓国語ユーザーがいちばんよくやるミスから。「넴」（うん）を英語配列のまま打つと `spa` になります。

英語入力のまま打った `arigatou` → **ありがとう**。オンにしている別の入力ソースでしか意味をなさない文字を見つけると、直した結果をカーソルのそばに表示します。**Tab** を押すと、打った文字を消して入力ソースを切り替え、同じキーを打ち直します。

逆向きも直せます。日本語入力のまま `hello` と打って へっぉ になったら、少し手を止める（または 6 キー以上打つ）と `hello` を提案し、Tab で入力中のかなを消して ABC に切り替え、打ち直します。

日本語と英語だけではありません。オンにしている入力ソースの組み合わせなら、どれでも動きます（en↔ja、en↔ko、en↔ru、en↔el …）。アプリの表示は、システムの言語が日本語なら日本語になります。

## 機能

- **文単位で修正**：最初に検出したあとも打ち続ければ、文全体をまとめて一度に直します。途中のタイプミスや数字、短い単語もいっしょに。
- **リアルタイム検出**：通常はスペースを打ったときか、少し手を止めたとき（0.35 秒）に単語を判定します。一度検出したあとはキーを打つたびにプレビューが更新され、Enter のあとも次の行に引き継がれます。
- **自動変換**：間違えた入力が長くなると（初期設定は 16 キー）、Tab を押さなくても次のスペースで直します。その間に打ったキーも新しい入力ソースで打ち直します。メニュー → **設定…** で オフ／弱（24）／標準（16）／強（10）から選べ、初期設定に戻すボタンもあります。候補が出ているときに **Enter** を押すと、直したうえで Enter も入力します（設定でオン/オフ）。日本語が絡む変換は、どちら向きでも自動では行いません（漢字は自分で選ぶものなので）。
- **タイプミス修正**：入力ソースを直すついでに、意図した言語のスペルも直します（`rkqwlrl` → 갑자기、`teh` → the）。設定で オフ／スペルチェッカー（即時）／AI（手を止めたとき。韓国語に強い）／両方 から選べます。直すのは打ち終わった単語だけで、Enter で確定すると入力中の単語も直します。通常の配列で打った場合だけで、日本語への変換や韓国語入力から始めた場合は対象外です。
- **AI による文脈判定**（任意）：何も検出されなかった行で手を止めると、Apple のデバイス上のモデル（Apple Intelligence）が行全体をもう一度見ます。提案だけで、自動では置き換えません。macOS 26 以降、Apple シリコン、Apple Intelligence のオンが必要で、設定でオン/オフできます。
- **選択して変換**：すでに打った文字（`dltkdgks`）をドラッグやダブルクリックで選択すると、パネルに `이상한` と出ます。**Tab** で選択部分を置き換え、入力ソースも切り替えます。通常の配列（ABC など）で打った文字が対象です。
- **よくあるミス**：`spa`（넴）、`spq`（넵）、`sp`（네）、`dmd`（응）、`gjf`（헐）のような韓国語の短い返事は、たまたま英単語でも提案します。
- **じゃまをしない**：フォーカスを奪わないパネルで、無視して打ち続ければ消えます。Tab を横取りするのはパネルが出ているときだけです。
- **オンデバイス**：入力した内容はどこにも保存・送信しません。ネットワークを使うのはアップデートの確認（GitHub、1 日 1 回）だけです。

## インストール

1. [Releases](https://github.com/henrynoowah/SpaType/releases/latest) から `SpaType-<version>.zip` をダウンロードして展開し、`SpaType.app` を `Applications`（アプリケーション）に移動します。
2. Apple の公証を受けていないため、初回は macOS にブロックされます。**右クリック → 開く** を選ぶか、システム設定 →「プライバシーとセキュリティ」の下のほうにある **このまま開く** をクリックします。
3. **アクセシビリティ** と **入力監視** で SpaType を許可します。メニューバーのキーキャップのアイコンが薄い表示からくっきりした表示に変わったら動作中です。

ユニバーサルアプリなので、Apple シリコンの Mac でも Intel の Mac でも動きます。

日本語で使うには、システム設定 → キーボード → 入力ソースに「日本語 - ローマ字入力」と英字配列（ABC など）を追加しておいてください。

新しいバージョンが出ると、メニューバーのメニューに **SpaType <version>をインストール…** が表示されます。リリースをダウンロードして署名を確認し、入れ替えて再起動します。許可の設定は引き継がれます。

## Windows

Microsoft の韓国語 IME と日本語 IME 用のトレイアプリです。한/영（あ/A）のモードを間違えて打った文字を検出し、**Tab** で直します。エンジン（`SpaTypeCore`）は Mac アプリと共通で、Windows のコードは `Sources/SpaTypeWin/` にあります。

1. [Windows のリリース](https://github.com/henrynoowah/SpaType/releases?q=windows&expanded=true) から `SpaType-Windows-<version>.zip` をダウンロードし、好きな場所に展開して `SpaTypeWin.exe` を実行します（DLL は同じフォルダに置いたままにしてください）。署名がないため、SmartScreen が出たら **詳細情報 → 実行** をクリックします。**スマート アプリ コントロール** がオンの Windows 11 PC では、そのままブロックされます（アプリごとの例外はありません）。署名版を準備中です。
2. トレイアイコンをクリックすると **設定** が開きます：自動変換（オフ／弱／標準／強）、Enter でも変換、Windows のスペルチェックによる英語の入力ミス修正とその待ち時間、オン/オフ、サインイン時に起動、任意の診断ログ（入力した内容は記録しません）。右クリックでメニュー：オン/オフ、設定、アップデート、問題の報告、終了。
3. アップデート（zip 版、0.1.0-beta.4 以降）：起動時と 1 日 1 回 GitHub を確認し、新しいバージョンが出ると通知を表示します。クリックひとつでダウンロードし、その場でファイルを入れ替えて（古いファイルは再起動まで `*.old` として残ります）再起動します。Store 版は Store が更新します。

韓国語では 한↔영 の検出、Tab / Enter、自動変換、英語の入力ミス修正、選択した文字の変換（`dltkdgks` を選択 → Tab → 이상한。UI Automation のテキストに対応したアプリ：メモ帳、Edge、Chrome、Office）ができます。Microsoft 日本語 IME（ローマ字入力）では、A→あ（`arigatou` → ありがとう。未確定のまま残るのでスペースで変換）と、入力中の単語に限った あ→A を、Mac と同じく Tab か Enter でのみ行います。AI やほかの言語には対応していません。パネルは Win32 キャレット、MSAA（Chrome、Edge、Electron）、UI Automation（WinUI、Office）でカーソルを追い、その取得はキーボードフックのスレッドとは別に行います。どれも使えないときはフォーカスのある入力欄の下、それもだめならマウスの近くに出ます。管理者として実行しているウィンドウには届きません。

Windows 版は[コード署名ポリシー](CODE_SIGNING_POLICY.md)に基づいて署名されます（free code signing by SignPath.io, certificate by SignPath Foundation。申請中）。ビルドとセルフテスト（Windows スペルチェック + エンジン）は `.github/workflows/windows.yml` で動きます。`Sources/SpaTypeWin/Controller.swift` の `version` を上げて main にマージすると、GitHub リリース（`windows-v<version>`）として公開されます。Mac のアップデーターは latest リリースの最初の zip をインストールするため、このリリースは latest にしません（`--latest=false`）。Windows のアップデーターは、GitHub の並び順に関係なく、いちばん新しい `windows-v*` のバージョンを選びます。

## 動作環境

- macOS 13 以降
- ビルドには Xcode（Swift 5.9 以降）。Command Line Tools だけでは `swift test` 用の XCTest が入っていないので、`sudo xcode-select -s /Applications/Xcode.app/Contents/Developer` を実行してください。

## ソースからビルド

```bash
swift test                    # engine unit tests (judging, 2-set Korean, romaji)
./scripts/make-dev-cert.sh    # (once) create a local signing certificate, see below
./scripts/bundle.sh --run     # build build/SpaType.app and launch it
```

初回起動時に **アクセシビリティ** と **入力監視** の許可を求められます。システム設定 →「プライバシーとセキュリティ」で許可すると、2 秒以内に検出が始まります（メニューバーのキーキャップのアイコンが薄い表示からくっきりした表示に変わります）。

> **許可はアプリの署名に結びついています。** アドホック署名はビルドのたびに変わるので、macOS が許可を忘れてしまいます。`scripts/make-dev-cert.sh` を一度実行すると、自己署名の「SpaType Dev」証明書がキーチェーンに入り、`bundle.sh` がそれで署名するので、リビルドしても許可が残ります。別の証明書を使うには `SPATYPE_SIGN_IDENTITY="Apple Development: …" ./scripts/bundle.sh`。許可をリセットするには `tccutil reset Accessibility dev.spatype.SpaType`。

`./scripts/release.sh` でユニバーサルのリリース zip をビルドします。アプリ内アップデーターは実行中のアプリと同じ証明書で署名されたビルドしかインストールしないので、すべてのリリースを同じ `SpaType` 証明書で署名する必要があります（スクリプトはアドホックビルドを拒否します）。`CFBundleShortVersionString`（`Resources/Info.plist`）を上げて main にマージすると、GitHub Actions がその証明書（シークレット `SPATYPE_CERT_P12`、`SPATYPE_CERT_PASSWORD`）で署名し、リリース `v<version>` を公開します。タグを手で push しても同じです。証明書をなくすと、ユーザーは手で入れ直して許可もやり直すことになります。アプリアイコンは `scripts/make-icon.sh` で作り直せます（描画は `scripts/make-icon.swift`）。

## しくみ

```
Key events (event tap — only Tab is intercepted, and only while the panel is up)
  → store the physical keyCode + Shift, not the character
  → judge at a space, a pause, or (after a detection) on every keystroke
  → re-render the same keys through every enabled input source
       plain layouts: UCKeyTranslate (ABC, Russian, Greek …)
       2-set Korean: built-in automaton
       Japanese (romaji): built-in romaji → hiragana
  → score each rendering for its language
       layouts: NSSpellChecker (falls back to NLLanguageRecognizer)
       Korean: share of leftover jamo / Japanese: share of keys consumed as romaji
  → suggest when it's nonsense in the current source but makes sense in another
  → consecutive words form one run (gksrmffh rkqwkrl qkRuTdmf Eo → fixed at once)
  → show a non-activating panel under the caret
  → Tab: Backspace × N → TISSelectInputSource → replay the same keyCodes
```

修正は完成した文字を挿入するのではなく **キーを打ち直す** ので、ハングルの組み立てやかな漢字変換は本物のシステム IME が担当します。日本語に切り替えるときはスペース（変換キー）を除いて打ち直すので、ひらがなは未確定のまま残ります。スペースで変換、Return で確定してください。

## コード構成

| パス | 役割 |
|---|---|
| `Sources/SpaTypeCore/` | プラットフォームに依存しないエンジン：`Engine`（判定 + ラン）、`Dubeolsik`、`Romaji`、`KeyStroke`/`USLayout` |
| `Sources/SpaType/InputSourceCatalog.swift` | オンになっている入力ソース、UCKeyTranslate による描画、切り替え |
| `Sources/SpaType/SpellJudge.swift` | 単語のスコア（NSSpellChecker。ふつうのタイプミスはでたらめ扱いしない） |
| `Sources/SpaType/KeyMonitor.swift` | CGEventTap：入力を監視し、パネル表示中だけ Tab を横取り |
| `Sources/SpaType/CaretLocator.swift` | アクセシビリティによるカーソル位置の取得（Electron では AXManualAccessibility をオン） |
| `Sources/SpaType/SuggestionPanel.swift` | フォーカスを奪わない半透明のパネル |
| `Sources/SpaType/Corrector.swift` | 削除 → 切り替え → 打ち直し |
| `Sources/SpaType/AppController.swift` | イベントの振り分け、Tab での確定、選択した文字の変換、メニューバー |

## 安全策

- パスワード欄（セキュア入力）では何もしません。
- ターミナル、VS Code、Cursor、JetBrains の IDE、Zed、パスワードマネージャは初期設定で除外しています（`AppController.excludedBundlePrefixes`）。
- 数字や記号を含む単語（コード、URL）と 3 文字未満の単語は、単独では提案しません（よくあるミスのリストは除く）。
- `teh` のような編集距離 1 のタイプミスは、入力ソースの間違いとして扱いません。
- クリック、矢印キー、ショートカット、Tab、アプリの切り替え、手動での入力ソース切り替えで追跡をリセットします。Return は打った文字をそのまま残しますが、「入力ソース違い」の状態は次の行に引き継ぎます。
- 入力した内容は保存・送信しません。ネットワークを使うのは GitHub Releases でのアップデート確認だけです。

## 既知の制限（MVP）

- **現在の入力ソースが日本語のとき**（日本語 IME に英語を打った場合）、スペースは変換キーなので、判定するのは入力中の単語だけです。手を止める（または 6 キー以上打つ）と提案し、Tab で入力中のかなを消して入力ソースを切り替え、キーを打ち直します。スペースで変換済みの文字はそのままで、大文字を含む単語と自動変換は対象外です。
- 対応している IME：韓国語 2 ボル式と日本語のローマ字入力。3 ボル式、ピンイン、かな入力、サードパーティ製 IME はスキップします。
- 2 ボル式とローマ字は US QWERTY のキー配置を前提にしています。
- 一部のアプリでは、CJK への `TISSelectInputSource` の切り替えが遅れて反映されます（macOS のバグ）。SpaType は切り替えが確認できるまで待ちます（その IME を初めて使うときは長めに）。それでも打ち直しが古い配列のまま出る場合は、`Corrector.switchInputSource` の待ち時間を増やしてください。
- Electron アプリがカーソル位置を伝えない場合、パネルはフォーカスのある入力欄かマウスの近くに出ます。
- アプリ自身が文字を変える場合（自動修正）、消す文字数がずれることがあります。

## アイデア

- 日本語 IME が現在の入力ソースのとき、スペースで変換済みの単語も直す
- ユーザー辞書／「この単語は今後聞かない」
- 除外アプリと確定ショートカットの設定 UI
- 確信度が高いケースの自動修正モード
- Developer ID 署名 + 公証
- 言語ごとの n-gram モデルによる短い単語の判定の改善

## ライセンス

[MIT](LICENSE)
