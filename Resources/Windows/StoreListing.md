# Microsoft Store listing

Copy into Partner Center (Store listings → Korean, English, Japanese). Upload the `.msix` from the `SpaType-msix` artifact of the
Windows workflow, built with the repository variables `MSIX_IDENTITY_NAME`, `MSIX_PUBLISHER` and
`MSIX_PUBLISHER_DISPLAY_NAME` set to the values on Partner Center → Product identity.

## Properties

- Category: **Productivity** (subcategory none) · Privacy policy: https://henrynoowah.github.io/SpaType/privacy.html
- Website: https://henrynoowah.github.io/SpaType/ · Support: https://github.com/henrynoowah/SpaType/issues
- Pricing: free · Markets: all · Age rating questionnaire: no user-generated content, no data collection, no purchases.

## 한국어

**제품 이름:** SpaType

**짧은 설명:** 한/영을 잘못 두고 친 글을 알아채고, Tab 한 번으로 원래 언어로 바꿔 쳐줘요.

**설명:**

영어 자판인 줄 모르고 한글을 쳐서 `gksrmffh rkqwkrl`이 됐나요? SpaType이 커서 옆에 "한글로 갑자기"를 보여주고, Tab을 누르면 친 글을 지우고 원래 쓰려던 글로 바꾼 뒤 입력기도 한/영을 바꿔 둬요. 반대로 한글 상태로 친 영어(`ㅗ디ㅣㅐ` → hello)도 고쳐요.

- 치는 동안 알아봐요: 스페이스나 잠깐 멈췄을 때 판정하고, 문장 전체를 한 번에 고쳐요.
- 방해하지 않아요: 포커스를 뺏지 않는 작은 패널이고, Tab은 패널이 떠 있을 때만 가로채요.
- 기기 안에서만 동작해요: 입력한 내용은 메모리에서만 보고, 저장하거나 보내지 않아요.
- 비밀번호 칸, 터미널, 코드 에디터, 비밀번호 관리자에서는 동작하지 않아요.

Microsoft 한국어 입력기(IME)와 Microsoft 일본어 입력기(IME, 로마자 입력)에서 동작해요. macOS 버전도 있어요.

**기능 (Product features):**
- 한/영 잘못 친 글 실시간 감지
- 문장 단위 교정
- Tab 한 번으로 지우고 다시 입력, 입력기 모드도 전환
- 포커스를 뺏지 않는 제안 패널
- 입력 내용 저장·전송 없음 (온디바이스)

**검색어:** 한영 전환, 한영 오타, 한글 오타, 자판 오류, 입력기, IME, 키보드, 생산성

## English

**Product name:** SpaType

**Short description:** Notices text typed in the wrong 한/영 mode and retypes it in the language you meant with one Tab.

**Description:**

Typed Korean with the keyboard still in English and got `gksrmffh rkqwkrl`? SpaType shows "한글로 갑자기" next to the caret; press Tab and it deletes what you typed, types what you meant and switches the IME's 한/영 mode. English typed in 한 mode (`ㅗ디ㅣㅐ` → hello) is fixed too.

- Live detection: words are judged at a space or a short pause, and the whole sentence is fixed at once.
- Stays out of the way: a small panel that never takes focus; Tab is only intercepted while it's showing.
- On-device: keystrokes are only held in memory and are never stored or sent.
- Does nothing in password fields, terminals, code editors or password managers.

For the Microsoft Korean IME and the Microsoft Japanese IME (romaji typing). There's also a macOS version.

**Product features:**
- Live detection of text typed in the wrong 한/영 mode
- Fixes whole sentences
- One Tab deletes, retypes and switches the IME mode
- Suggestion panel that never takes focus
- Nothing you type is stored or sent (on-device)

**Search terms:** Korean, Hangul, Japanese, IME, keyboard, typo, input method, productivity

## 日本語

**製品名:** SpaType

**短い説明:** 入力モード（あ/A）を間違えて打った文字に気づいて、Tab ひとつで意図した言語に打ち直します。

**説明:**

英語入力のまま打ってしまい、`arigatou` になっていませんか？ SpaType がカーソルのそばに「ありがとう」を表示し、Tab を押すと打った文字を消して IME を あ に切り替え、同じキーを打ち直します。ひらがなは未確定のまま残るので、いつもどおりスペースで変換、Enter で確定できます。逆に、あ のまま打った英語（へっぉ → hello）も、入力中の単語なら直せます。

- 打っているうちに気づきます：スペースや少し手を止めたときに判定し、候補を表示します。
- じゃまをしません：フォーカスを奪わない小さなパネルで、Tab を横取りするのはパネルが出ているときだけです。
- デバイスの中だけで動きます：入力した内容はメモリ上で見るだけで、保存も送信もしません。
- パスワード欄、ターミナル、コードエディタ、パスワードマネージャでは動作しません。

Microsoft IME（日本語、ローマ字入力）と Microsoft 韓国語 IME に対応しています。macOS 版もあります。

**製品の機能 (Product features):**
- 入力モード（あ/A、한/영）を間違えて打った文字をリアルタイムで検出
- Tab ひとつで消して打ち直し、IME のモードも切り替え
- かな漢字変換はいつもの IME がそのまま担当
- フォーカスを奪わない候補パネル
- 入力した内容を保存・送信しない（オンデバイス）

**検索語句:** 日本語入力, 入力モード, 英数, ローマ字, 誤入力, IME, キーボード, 生産性

## Screenshots (needed)

At least one, 1366×768 or larger, from Windows: the suggestion panel under the caret in Notepad, and the tray menu.

## Notes for certification

SpaType is a typing assistant for the Microsoft Korean and Japanese IMEs. To notice text typed in the wrong 한/영 (あ/A) mode it uses a
low-level keyboard hook (WH_KEYBOARD_LL) and reads the IME mode (WM_IME_CONTROL). Keystrokes of the current line are kept
in memory only, never written to disk or sent; the app makes no network requests. It intercepts only the Tab key, and
only while its suggestion panel is showing. When Tab is pressed it applies the fix with SendInput (Backspace, the
intended text, then the 한/영 key). It does nothing in password boxes, terminals, code editors or password managers.
It runs from the tray (startup task, which the user can turn off in Settings → Apps → Startup).

How to test: add Korean (Microsoft IME) in Settings → Time & language → Language, open Notepad, switch the IME to
English mode (영), type `gksrmffh` and a space, and press Tab when "한글로" appears. Source: https://github.com/henrynoowah/SpaType
