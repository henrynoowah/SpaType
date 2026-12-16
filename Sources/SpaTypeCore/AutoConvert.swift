/// How long a wrong-source run must get before it is converted without Tab. Shared by the Mac and Windows apps.
public enum AutoConvert: Int, CaseIterable {
    case off, gentle, normal, eager

    public static let defaultValue = AutoConvert.normal

    /// Keys typed in the run (spaces excluded) before converting on its own.
    public var threshold: Int? {
        switch self {
        case .off: return nil
        case .gentle: return 24
        case .normal: return 16
        case .eager: return 10
        }
    }

    public var title: String {
        switch self {
        case .off: return L("끄기", "オフ")
        case .gentle: return L("약하게", "弱")
        case .normal: return L("보통", "標準")
        case .eager: return L("강하게", "強")
        }
    }

    /// The Settings explanation for this level.
    public var caption: String {
        guard let keys = threshold else { return L("자동으로 바꾸지 않아요. 제안이 뜨면 Tab으로 바꿔요.", "自動では置き換えません。候補が表示されたらTabで置き換えます。") }
        return L("다른 입력 소스로 잘못 친 글이 \(keys)타 이상 이어지면 Tab 없이 바로 바꿔요.", "別の入力ソースで誤って入力した文字が\(keys)打鍵以上続くと、Tabなしですぐに置き換えます。")
    }

    /// The run is long enough to convert at the word boundary without Tab. Japanese, either way, is never converted
    /// on its own: into it, kanji are the user's to pick; out of it, Space converts instead of ending the word.
    public func shouldConvert(_ suggestion: Suggestion) -> Bool {
        guard let threshold, suggestion.target.kind != .japaneseRomaji, suggestion.from.kind != .japaneseRomaji
        else { return false }
        return suggestion.replay.filter { !$0.isSpace }.count >= threshold
    }
}
