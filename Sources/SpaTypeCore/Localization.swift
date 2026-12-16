import Foundation

/// The app's language: Korean, or Japanese when that's the user's first language.
/// ponytail: two languages as literal pairs; move to Localizable.strings if a third comes.
public enum UILanguage {
    /// Set at launch. The Mac reads macOS's preferred languages; Windows sets it from the user's UI language.
    public static var japanese = Locale.preferredLanguages.first?.hasPrefix("ja") ?? false
}

/// `ko`, or `ja` for Japanese users.
public func L(_ ko: String, _ ja: String) -> String { UILanguage.japanese ? ja : ko }
