import Foundation

enum AppLanguage: String {
    case english = "en"
    case german = "de"

    static let storageKey = "display-language"

    static var current: Self {
        let stored = UserDefaults.standard.string(forKey: storageKey)
        return stored.flatMap(Self.init(rawValue:)) ?? .english
    }
}

func L(_ english: @autoclosure () -> String, _ german: @autoclosure () -> String) -> String {
    AppLanguage.current == .german ? german() : english()
}
