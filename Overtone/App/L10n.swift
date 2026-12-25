import Foundation

/// Looks a string up in the language iOS chose for the app.
func L(_ key: String, _ args: CVarArg...) -> String {
    let s = NSLocalizedString(key, comment: "")
    return args.isEmpty ? s : String(format: s, locale: Locale.current, arguments: args)
}
