import Foundation
import os

/// The UI languages, matching WinSniffer's `UiText`: English and Russian.
enum UILanguage: Sendable {
    case english, russian
}

/// English source strings with Russian translations, kept in code (like the Windows app) so the strings need no
/// resource bundle. The language follows the system, including a per-app language set in System Settings or
/// `-AppleLanguages (ru)`.
enum Localization {
    /// Overrides the detected language for the current task (tests).
    @TaskLocal static var override: UILanguage?

    static let detected: UILanguage =
        Bundle.preferredLocalizations(from: ["en", "ru"]).first == "ru" ? .russian : .english

    /// The View > Language choice, persisted under `choiceKey`: "system", "en", or "ru".
    static let choiceKey = "UILanguage"
    private static let chosen = OSAllocatedUnfairLock<UILanguage?>(
        initialState: language(for: UserDefaults.standard.string(forKey: choiceKey)))

    static func language(for choice: String?) -> UILanguage? {
        switch choice {
        case "en": .english
        case "ru": .russian
        default: nil
        }
    }

    /// Applies a View > Language choice; the caller stores it and redraws.
    static func choose(_ choice: String) {
        chosen.withLock { $0 = language(for: choice) }
    }

    static var current: UILanguage { override ?? chosen.withLock { $0 } ?? detected }

    /// The locale numbers and dates are formatted with: the UI language in the user's region.
    static var locale: Locale {
        // The system's own locale when it speaks the UI language, else that language in the user's region.
        let region = Locale.current.region?.identifier
        switch current {
        case _ where current == detected: return Locale.current
        case .russian: return Locale(identifier: "ru_" + (region ?? "RU"))
        case .english: return Locale(identifier: "en_" + (region ?? "US"))
        }
    }

    static let russian: [String: String] = [
        // Toolbar, menus and empty state.
        "Back": "Назад", "Forward": "Вперёд", "Up": "Вверх",
        "Choose Folder\u{2026}": "Выбрать папку\u{2026}", "Scan Disk": "Сканировать диск", "Home": "Домашняя папка",
        "Rescan": "Повторить", "Stop": "Стоп", "Less Detail": "Меньше деталей", "More Detail": "Больше деталей",
        "Scan the startup disk, or pick a volume": "Сканировать загрузочный диск или выбрать том",
        "Show fewer folder levels": "Показать меньше уровней папок",
        "Show more folder levels": "Показать больше уровней папок",
        "Filter by name": "Фильтр по имени", "Scan": "Сканировать", "Scan Volume": "Сканировать том",
        "Volume": "Том", "What do you want to scan?": "Что сканировать?",
        "Appearance": "Оформление", "Use System Setting": "Как в системе", "Light": "Светлое", "Dark": "Тёмное",
        "Language": "Язык", "System Language": "Язык системы",
        "OK": "ОК", "Cancel": "Отменить", "Dismiss": "Скрыть",
        // Updates.
        "Updates": "Обновления", "Check for Updates\u{2026}": "Проверить обновления\u{2026}",
        "Latest Release": "Последний выпуск", "Release Candidates": "Предварительные выпуски",
        "Open Releases Page": "Открыть страницу выпусков",
        "Checking\u{2026}": "Проверка\u{2026}", "Downloading\u{2026}": "Загрузка\u{2026}",
        "Update and Restart": "Обновить и перезапустить",
        "MacSniffer {0} is up to date.": "Установлена последняя версия MacSniffer: {0}.",
        "No release is available for this choice yet.": "Подходящих выпусков пока нет.",
        "MacSniffer {0} is available. You have {1}.": "Доступна версия MacSniffer {0}. У вас установлена {1}.",
        "The latest full release is MacSniffer {0}, which is older than your {1}. Go back to it?":
            "Последний полный выпуск \u{2014} MacSniffer {0}, он старше вашей версии {1}. Вернуться к нему?",
        "MacSniffer will download it from GitHub and restart. If you gave it Full Disk Access, macOS will ask you to turn that on again.":
            "MacSniffer загрузит её с GitHub и перезапустится. Полный доступ к диску, если вы его давали, придётся включить заново.",
        "The update was not installed.": "Обновление не установлено.",
        "Could not reach GitHub. Check your connection and try again.":
            "Не удалось связаться с GitHub. Проверьте подключение и попробуйте снова.",
        "The download does not match its published checksum.":
            "Загруженный файл не совпадает с опубликованной контрольной суммой.",
        "The update does not contain a valid MacSniffer app.": "В обновлении нет исправного приложения MacSniffer.",
        "This is a development build. Download a release to use updates.":
            "Это сборка для разработки. Чтобы получать обновления, загрузите выпуск.",
        "MacSniffer can\u{2019}t replace itself here. Move it to the Applications folder, open it from there, and try again.":
            "MacSniffer не может обновиться в этой папке. Переместите его в \u{00AB}Программы\u{00BB}, откройте оттуда и попробуйте снова.",
        // Full Disk Access.
        "Some folders can\u{2019}t be read without Full Disk Access.":
            "Некоторые папки нельзя прочитать без полного доступа к диску.",
        "Open System Settings": "Открыть Системные настройки",
        "Full Disk Access granted. Rescan to include the folders that couldn\u{2019}t be read.":
            "Полный доступ к диску получен. Повторите сканирование, чтобы учесть недоступные папки.",
        // Status bar.
        "Estimate from folders discovered so far": "Оценка по уже обнаруженным папкам",
        "{0} files, {1} scanned": "Файлов: {0}, просканировано {1}",
        "Scan stopped \u{2014} {0} in {1}": "Сканирование остановлено \u{2014} {0} в {1}",
        "{0} in {1}": "{0} в {1}",
        "{0} folders couldn\u{2019}t be read": "Не удалось прочитать папок: {0}",
        "Changes are no longer followed \u{2014} Rescan to refresh":
            "Изменения больше не отслеживаются \u{2014} повторите сканирование",
        "Moved to Trash: {0} \u{2014} empty the Trash to free it":
            "В Корзине: {0} \u{2014} очистите Корзину, чтобы освободить место",
        "Free: {0} of {1}": "Свободно: {0} из {1}",
        "{0} unreadable": "недоступно: {0}",
        // Context menu and commands.
        "Run \u{201C}{0}\u{201D}?": "Запустить \u{00AB}{0}\u{00BB}?", "Run": "Запустить",
        "Opening this file runs it as a program or script.":
            "При открытии этот файл будет запущен как программа или скрипт.",
        "Zoom In": "Открыть на карте", "Open": "Открыть", "Reveal in Finder": "Показать в Finder",
        "Quick Look": "Быстрый просмотр", "Copy Path": "Скопировать путь",
        "Move to Trash\u{2026}": "Переместить в Корзину\u{2026}", "Move to Trash": "Переместить в Корзину",
        // Trash confirmation and errors.
        "Move \u{201C}{0}\u{201D} to the Trash?": "Переместить \u{00AB}{0}\u{00BB} в Корзину?",
        "{0} in {1}. You can restore it from the Trash.": "{0} в {1}. Объект можно вернуть из Корзины.",
        " The scan was stopped early, so the real size may be larger.":
            " Сканирование было остановлено, поэтому настоящий размер может быть больше.",
        "\u{201C}{0}\u{201D} changed since the scan; rescan first.":
            "\u{00AB}{0}\u{00BB} изменился после сканирования; повторите сканирование.",
        "\u{201C}{0}\u{201D} no longer exists on disk. It was removed from the map.":
            "\u{00AB}{0}\u{00BB} больше нет на диске. Он убран с карты.",
        "Couldn\u{2019}t move \u{201C}{0}\u{201D} to the Trash. {1}":
            "Не удалось переместить \u{00AB}{0}\u{00BB} в Корзину. {1}",
        // Map and tooltip.
        "Disk usage treemap": "Карта использования диска",
        "Use the arrow keys to select a tile, Return to open it, and Space for Quick Look.":
            "Выбирайте плитки клавишами со стрелками, открывайте клавишей Return, просматривайте клавишей Пробел.",
        "No access": "Нет доступа", "Unavailable": "Нет данных", "just now": "только что",
        "in {0}": "через {0}", "{0} ago": "{0} назад",
        "Can\u{2019}t be read without permission": "Нельзя прочитать без разрешения",
        "Created: {0}": "Создан: {0}", "Modified: {0}": "Изменён: {0}", "Accessed: {0}": "Открыт: {0}",
    ]
}

/// The UI text for an English source string; untranslated strings stay in English.
func T(_ english: String) -> String {
    Localization.current == .russian ? Localization.russian[english] ?? english : english
}

/// `T` with `{0}`, `{1}`, … replaced by the arguments.
func F(_ english: String, _ arguments: String...) -> String {
    var text = T(english)
    for (index, argument) in arguments.enumerated() {
        text = text.replacingOccurrences(of: "{\(index)}", with: argument)
    }
    return text
}

/// "1 file", "2 files"; in Russian with the three plural forms ("1 файл", "2 файла", "5 файлов").
func unit(_ count: Int, _ english: String) -> String {
    let number = count.formatted(.number.locale(Localization.locale))
    guard Localization.current == .russian else { return "\(number) \(english)\(count == 1 ? "" : "s")" }
    let forms: (String, String, String) = switch english {
    case "file": ("файл", "файла", "файлов")
    case "folder": ("папка", "папки", "папок")
    case "year": ("год", "года", "лет")
    case "day": ("день", "дня", "дней")
    case "hour": ("час", "часа", "часов")
    case "minute": ("минута", "минуты", "минут")
    case "second": ("секунда", "секунды", "секунд")
    default: (english, english, english)
    }
    let tens = count % 100, ones = count % 10
    let noun = (11...14).contains(tens) ? forms.2 : ones == 1 ? forms.0 : (2...4).contains(ones) ? forms.1 : forms.2
    return "\(number) \(noun)"
}
