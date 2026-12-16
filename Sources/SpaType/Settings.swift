import AppKit
import SpaTypeCore
import SwiftUI

/// What fixes spelling in the intended language once a wrong-source run is found.
enum TypoFix: Int, CaseIterable {
    case off, spell, ai, both

    static let defaultValue = TypoFix.spell

    var usesSpell: Bool { self == .spell || self == .both }
    var usesAI: Bool { self == .ai || self == .both }

    var title: String {
        switch self {
        case .off: return L("끄기", "オフ")
        case .spell: return L("맞춤법 검사기", "スペルチェッカー")
        case .ai: return "AI"
        case .both: return L("둘 다", "両方")
        }
    }
}

/// SpaType's preferences (UserDefaults). Every key here is covered by the Settings reset button.
enum Prefs {
    static let autoConvertKey = "autoConvert"
    /// Enter, while a suggestion is showing, converts and then still types Enter.
    static let enterAcceptsKey = "enterAccepts"
    /// Ask the on-device Apple model when the engine finds nothing in a paused line.
    static let aiJudgeKey = "aiJudge"
    static let typoFixKey = "typoFix"
    /// Seconds of no typing before the word being typed is fixed and the AI is asked.
    static let typoFixDelayKey = "typoFixDelay"
    static let typoFixDelayDefault = 0.5
    static let typoFixDelayRange = 0.2...2.0
    /// Keep each AI typo check's outcome and latency in the system log (never the typed text). Off by default.
    static let diagnosticLogKey = "diagnosticLog"
    /// 빠른 한/영 전환 (beta): off by default; the trigger key only matters while it's on.
    static let fastSwitchKey = "fastSwitch"
    static let fastSwitchTriggerKey = "fastSwitchTrigger"
    static let all = [autoConvertKey, enterAcceptsKey, aiJudgeKey, typoFixKey, typoFixDelayKey, diagnosticLogKey,
                      fastSwitchKey, fastSwitchTriggerKey]

    static var autoConvert: AutoConvert {
        AutoConvert(rawValue: UserDefaults.standard.integer(forKey: autoConvertKey)) ?? AutoConvert.defaultValue
    }
    static var enterAccepts: Bool { UserDefaults.standard.bool(forKey: enterAcceptsKey) }
    static var diagnosticLog: Bool { UserDefaults.standard.bool(forKey: diagnosticLogKey) }
    /// The key remapped for fast switching, or nil when the feature is off.
    static var fastSwitch: FastSwitchKey? {
        guard UserDefaults.standard.bool(forKey: fastSwitchKey) else { return nil }
        return FastSwitchKey(rawValue: UserDefaults.standard.integer(forKey: fastSwitchTriggerKey)) ?? .rightCommand
    }
    static var aiJudge: Bool { UserDefaults.standard.bool(forKey: aiJudgeKey) && AIJudge.isAvailable }
    /// AI modes fall back to the spell checker when the Apple model isn't available.
    static var typoFix: TypoFix {
        let fix = TypoFix(rawValue: UserDefaults.standard.integer(forKey: typoFixKey)) ?? TypoFix.defaultValue
        return fix.usesAI && !AIJudge.isAvailable ? .spell : fix
    }
    static var typoFixDelay: TimeInterval {
        let value = UserDefaults.standard.double(forKey: typoFixDelayKey)
        return min(max(value, typoFixDelayRange.lowerBound), typoFixDelayRange.upperBound)
    }

    static func registerDefaults() {
        UserDefaults.standard.register(defaults: [
            autoConvertKey: AutoConvert.defaultValue.rawValue, enterAcceptsKey: true, aiJudgeKey: true,
            typoFixKey: TypoFix.defaultValue.rawValue, typoFixDelayKey: typoFixDelayDefault,
            diagnosticLogKey: false, fastSwitchKey: false, fastSwitchTriggerKey: FastSwitchKey.rightCommand.rawValue,
        ])
    }
}

struct SettingsView: View {
    @AppStorage(Prefs.autoConvertKey) private var level = AutoConvert.defaultValue.rawValue
    @AppStorage(Prefs.enterAcceptsKey) private var enterAccepts = true
    @AppStorage(Prefs.aiJudgeKey) private var aiJudge = true
    @AppStorage(Prefs.typoFixKey) private var typoFix = TypoFix.defaultValue.rawValue
    @AppStorage(Prefs.typoFixDelayKey) private var typoFixDelay = Prefs.typoFixDelayDefault
    @AppStorage(Prefs.diagnosticLogKey) private var diagnosticLog = false
    @AppStorage(Prefs.fastSwitchKey) private var fastSwitch = false
    @AppStorage(Prefs.fastSwitchTriggerKey) private var fastSwitchTrigger = FastSwitchKey.rightCommand.rawValue

    private var typoCaption: String {
        switch TypoFix(rawValue: typoFix) ?? .defaultValue {
        case .off: return L("다시 친 글자 그대로 바꿔요.", "打ち直した文字をそのまま置き換えます。")
        case .spell: return L("macOS 맞춤법 검사기로 오타도 바로 고쳐요. 영어는 잘 잡고, 한국어는 일부만 잡아요.", "macOSのスペルチェッカーでタイプミスもすぐに直します。英語はよく直せますが、韓国語は一部のみです。")
        case .ai: return L("입력을 잠깐 멈추면 기기 안의 Apple 모델이 오타를 고쳐요. 한국어도 잘 잡지만 1초쯤 걸려요.", "入力を少し止めると、デバイス上のAppleのモデルがタイプミスを直します。韓国語もよく直せますが、1秒ほどかかります。")
        case .both: return L("맞춤법 검사기로 바로 고치고, 잠깐 멈추면 Apple 모델이 한 번 더 고쳐요.", "スペルチェッカーですぐに直し、少し止めるとAppleのモデルがもう一度直します。")
        }
    }

    private var caption: String { (AutoConvert(rawValue: level) ?? .defaultValue).caption }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section {
                    row(L("자동 변환", "自動変換"), caption) {
                        Picker("", selection: $level) {
                            ForEach(AutoConvert.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                        }
                    }
                    row(L("Enter로도 바꾸기", "Enterでも置き換え"), L("제안이 떠 있을 때 Enter를 누르면 바꾼 뒤 Enter를 입력해요. 채팅은 고쳐진 문장이 전송돼요.", "候補が表示されているときにEnterを押すと、置き換えてからEnterを入力します。チャットでは修正後の文が送信されます。")) {
                        Toggle("", isOn: $enterAccepts).toggleStyle(.switch)
                    }
                }
                Section {
                    row(L("오타 교정", "タイプミスの修正"), typoCaption) {
                        Picker("", selection: $typoFix) {
                            ForEach(TypoFix.allCases.filter { AIJudge.isAvailable || !$0.usesAI }, id: \.rawValue) {
                                Text($0.title).tag($0.rawValue)
                            }
                        }
                    }
                    row(L("교정 대기 시간", "修正までの待ち時間"), L("입력을 이만큼 멈추면 치던 단어까지 고치고, AI에게 물어봐요.", "入力がこの時間止まると、入力中の単語まで直してAIに確認します。")) {
                    HStack(spacing: 6) {
                        Text(String(format: L("%.1f초", "%.1f秒"), typoFixDelay)).monospacedDigit()
                        Stepper("", value: $typoFixDelay, in: Prefs.typoFixDelayRange, step: 0.1)
                    }
                }
                .disabled(typoFix == TypoFix.off.rawValue)
                row(L("AI 문맥 판정", "AIによる文脈判定"), AIJudge.isAvailable
                        ? L("감지가 안 된 문장을 잠깐 멈췄을 때 기기 안의 Apple 모델로 한 번 더 확인해요. 내용은 기기 밖으로 나가지 않아요.", "検出されなかった文も、入力を少し止めたときにデバイス上のAppleのモデルでもう一度確認します。内容がデバイスの外に送信されることはありません。")
                        : L("이 Mac에선 쓸 수 없어요: \(AIJudge.unavailableReason)", "このMacでは使用できません: \(AIJudge.unavailableReason)")) {
                        Toggle("", isOn: $aiJudge).toggleStyle(.switch).disabled(!AIJudge.isAvailable)
                    }
                }
                Section {
                    row(L("빠른 한/영 전환", "入力ソースの高速切り替え"), L("누르는 즉시 입력 소스를 바꿔서, 바꾼 직후 첫 글자가 씹히지 않아요. 고른 키는 원래 기능 대신 한/영 전환에만 쓰여요.", "キーを押した瞬間に入力ソースを切り替えるので、切り替え直後の最初の文字が抜けません。選んだキーは本来の機能の代わりに入力ソースの切り替えにのみ使われます。"), beta: true) {
                        Toggle("", isOn: $fastSwitch).toggleStyle(.switch)
                    }
                    if fastSwitch {
                        row(L("전환 키", "切り替えキー"), L("macOS의 '이전 입력 소스 선택' 단축키를 대신 눌러요.", "macOSの「前の入力ソースを選択」ショートカットを代わりに押します。")) {
                            Picker("", selection: $fastSwitchTrigger) {
                                ForEach(FastSwitchKey.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
                            }
                        }
                    }
                }
                .onChange(of: fastSwitch) { _ in FastSwitch.apply(Prefs.fastSwitch) }
                .onChange(of: fastSwitchTrigger) { _ in FastSwitch.apply(Prefs.fastSwitch) }
                Section {
                    row(L("진단 기록 남기기", "診断ログを記録"), L("AI 오타 확인 결과와 걸린 시간을 이 Mac의 시스템 로그에 남겨요. 입력한 글자는 남지 않고, 기기 밖으로 나가지 않아요.", "AIによるタイプミス確認の結果と所要時間を、このMacのシステムログに記録します。入力した文字は記録されず、デバイスの外に送信されることもありません。")) {
                        Toggle("", isOn: $diagnosticLog).toggleStyle(.switch)
                    }
                }
            }
            .formStyle(.grouped)
            .scrollDisabled(true)
            .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button(L("기본값으로 초기화", "デフォルトに戻す")) {
                    // Every SpaType preference; registered defaults take over again.
                    Prefs.all.forEach(UserDefaults.standard.removeObject(forKey:))
                    level = AutoConvert.defaultValue.rawValue
                    enterAccepts = true
                    aiJudge = true
                    typoFix = TypoFix.defaultValue.rawValue
                    typoFixDelay = Prefs.typoFixDelayDefault
                    diagnosticLog = false
                    fastSwitch = false
                    fastSwitchTrigger = FastSwitchKey.rightCommand.rawValue
                    FastSwitch.apply(nil)
                }
            }
            .padding([.horizontal, .bottom], 20)
        }
        .frame(width: 480)
    }

    /// Title and explanation on the left, the control on the right (System Settings style).
    private func row(_ title: String, _ detail: String, beta: Bool = false,
                     @ViewBuilder control: () -> some View) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(title)
                    if beta {
                        Text(L("베타", "ベータ")).font(.caption2.weight(.semibold)).foregroundStyle(.orange)
                            .padding(.horizontal, 6).padding(.vertical, 1)
                            .background(Capsule().fill(.orange.opacity(0.15)))
                    }
                }
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            control().labelsHidden().fixedSize()
        }
    }
}

enum SettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let window = NSWindow(contentViewController: NSHostingController(rootView: SettingsView()))
            window.title = L("SpaType 설정", "SpaType設定")
            window.styleMask = [.titled, .closable]
            window.isReleasedWhenClosed = false
            window.center()
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
