import Foundation

/// App language, independent of the speech model (Android AppLanguage). Russian by default.
enum L {
    static var language: String {
        UserDefaults.standard.string(forKey: "interface.language") == "en" ? "en" : "ru"
    }
    static var locale: Locale { Locale(identifier: language) }

    static func s(_ key: String, _ args: CVarArg...) -> String {
        let table = language == "en" ? StringTable.en : StringTable.ru
        let format = table[key] ?? StringTable.ru[key] ?? key
        return args.isEmpty ? format : String(format: format, locale: locale, arguments: args)
    }

    static func plural(_ key: String, _ count: Int) -> String {
        let english = language == "en"
        let forms = (english ? StringTable.enPlurals : StringTable.ruPlurals)[key] ?? [:]
        let category: String
        if english { category = count == 1 ? "one" : "other" } else {
            let mod10 = count % 10, mod100 = count % 100
            category = mod10 == 1 && mod100 != 11 ? "one" : (2...4).contains(mod10) && !(12...14).contains(mod100) ? "few" : "many"
        }
        return String(format: forms[category] ?? forms["other"] ?? "%d", locale: locale, count)
    }
}
