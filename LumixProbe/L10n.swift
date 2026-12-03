import Foundation

// Языки интерфейса: английский и русский, выбор по языку телефона (и по языку приложения в Настройках iOS).
// Журнал диагностики копируется разработчику и всегда пишется по-русски: здесь берётся русский вариант
// той же строки, которая на экране показана на языке телефона.
enum L10n {
    private static let russian: Bundle = {
        guard let path = Bundle.main.path(forResource: "ru", ofType: "lproj"),
              let bundle = Bundle(path: path) else { return .main }
        return bundle
    }()

    static func ru(_ value: String.LocalizationValue) -> String {
        String(localized: value, bundle: russian)
    }
}
