import Foundation

enum L10n {
    static func text(_ source: String) -> String {
        Bundle.main.localizedString(forKey: source, value: source, table: nil)
    }
}
