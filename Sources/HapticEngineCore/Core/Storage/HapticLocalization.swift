import Foundation
import SwiftUI

enum HapticAppLanguage: String, CaseIterable, Identifiable {
    case system, simplifiedChinese = "zh-Hans", traditionalChinese = "zh-Hant"
    case english = "en", japanese = "ja", korean = "ko"
    case french = "fr", german = "de", spanish = "es", portuguese = "pt", russian = "ru"
    static let preferenceKey = "settings.hapticAppLanguage"
    var id:String {rawValue}
    var displayName:String {
        switch self {
        case .system: HapticL10n.raw("跟随系统")
        case .simplifiedChinese: "简体中文"
        case .traditionalChinese: "繁體中文"
        case .english: "English"
        case .japanese: "日本語"
        case .korean: "한국어"
        case .french: "Français"
        case .german: "Deutsch"
        case .spanish: "Español"
        case .portuguese: "Português"
        case .russian: "Русский"
        }
    }
    static func resolve(_ preferred:[String])->Self {
        for tag in preferred {
            let normalized=tag.replacingOccurrences(of:"_",with:"-").lowercased()
            if normalized.hasPrefix("zh") {
                return (normalized.contains("hant") || normalized.hasPrefix("zh-tw")
                     || normalized.hasPrefix("zh-hk") || normalized.hasPrefix("zh-mo"))
                     ? .traditionalChinese : .simplifiedChinese
            }
            for language in allCases where language != .system && language != .simplifiedChinese && language != .traditionalChinese {
                if normalized == language.rawValue || normalized.hasPrefix(language.rawValue+"-") {return language}
            }
        }
        return .english
    }
    var resolved:Self {
        self == .system ? Self.resolve(Locale.preferredLanguages) : self
    }
    var locale:Locale {Locale(identifier:resolved.rawValue)}
}

/// SwiftUI receives the same locale at the root. Text constructed by other
/// Foundation/UIKit code resolves via this explicit bundle instead of caching
/// the system language. The language choice never changes the player identity.
enum HapticL10n {
    static var language:HapticAppLanguage {
        UserDefaults.standard.string(forKey:HapticAppLanguage.preferenceKey)
            .flatMap(HapticAppLanguage.init(rawValue:)) ?? .system
    }
    private static let bundles:[HapticAppLanguage:Bundle] = Dictionary(uniqueKeysWithValues:
        HapticAppLanguage.allCases.compactMap { lang in
            guard lang != .system,
                  let url=Bundle.main.resourceURL?.appendingPathComponent(lang.rawValue + ".lproj",isDirectory:true),
                  let bundle=Bundle(url:url) else{return nil}
            return (lang,bundle)
        })
    /// SwiftUI views pass their actual environment locale, making the
    /// dependency explicit; imperative code can resolve the persisted choice.
    static func resolvedLanguage(for locale: Locale?) -> HapticAppLanguage {
        if let locale { return HapticAppLanguage.resolve([locale.identifier]) }
        return language.resolved
    }
    private static let missing = "\u{F8FF}HapticEngineMissingLocalization\u{F8FF}"
    static func raw(_ value:String, locale:Locale? = nil)->String {
        #if os(iOS)
        let lang=resolvedLanguage(for:locale)
        // A valid translation can be identical to the source, especially
        // Japanese/Chinese kanji. Only a missing-key sentinel permits fallback.
        if let found=bundles[lang]?.localizedString(forKey:value,value:missing,table:nil),found != missing {return found}
        if lang != .simplifiedChinese && lang != .traditionalChinese,
           let english=bundles[.english]?.localizedString(forKey:value,value:missing,table:nil),english != missing {return english}
        return value
        #else
        return Bundle.main.localizedString(forKey:value,value:value,table:nil)
        #endif
    }
    static func string(_ value:String.LocalizationValue, locale:Locale? = nil)->String {
        #if os(iOS)
        let lang=resolvedLanguage(for:locale)
        let bundle=bundles[lang] ?? Bundle.main
        return String(localized:value,bundle:bundle,locale:lang.locale)
        #else
        return String(localized:value)
        #endif
    }
}
