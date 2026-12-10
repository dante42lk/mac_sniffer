import AppKit
import Testing
@testable import MacSniffer

/// Runs a test or suite with the UI in one language, whatever the machine's preferred languages are.
struct UILanguageTrait: SuiteTrait, TestTrait, TestScoping {
    let language: UILanguage
    var isRecursive: Bool { true }

    func provideScope(for test: Test, testCase: Test.Case?,
                      performing function: @Sendable () async throws -> Void) async throws {
        try await Localization.$override.withValue(language) { try await function() }
    }
}

extension Trait where Self == UILanguageTrait {
    static var english: Self { UILanguageTrait(language: .english) }
    static var russian: Self { UILanguageTrait(language: .russian) }
}

@Suite(.russian) struct RussianLocalizationTests {
    @Test func pluralForms() {
        #expect(unit(1, "file") == "1 файл")
        #expect(unit(3, "file") == "3 файла")
        #expect(unit(5, "file") == "5 файлов")
        #expect(unit(11, "file") == "11 файлов")
        #expect(unit(21, "day") == "21 день")
        #expect(unit(22, "hour") == "22 часа")
        #expect(unit(112, "year") == "112 лет")
    }

    @Test func translatedTextAndFallback() {
        #expect(T("Reveal in Finder") == "Показать в Finder")
        #expect(T("Untranslated text") == "Untranslated text")
        #expect(F("Free: {0} of {1}", "1 ГБ", "2 ГБ") == "Свободно: 1 ГБ из 2 ГБ")
        #expect(relativeAge(1_000, now: 1_000 + 2 * 86_400 + 3 * 3600) == "2 дня 3 часа назад")
        #expect(relativeAge(0, now: 5) == "Нет данных")
    }

    @Test func everyFormatKeepsItsPlaceholders() {
        for (english, russian) in Localization.russian {
            for index in 0..<4 where english.contains("{\(index)}") {
                #expect(russian.contains("{\(index)}"), "\(english)")
            }
        }
    }
}

@Suite(.english) struct EnglishLocalizationTests {
    @Test func englishIsTheSource() {
        #expect(T("Reveal in Finder") == "Reveal in Finder")
        #expect(unit(1, "file") == "1 file")
        #expect(unit(2, "file") == "2 files")
    }
}

@Suite struct OpenSafetyTests {
    @Test func programsNeedConfirmation() {
        #expect(FileActions.runsAsProgram(name: "build.command", mode: 0o644))
        #expect(FileActions.runsAsProgram(name: "tool", mode: 0o755))
        #expect(FileActions.runsAsProgram(name: "Setup.PKG", mode: 0o644))
        #expect(!FileActions.runsAsProgram(name: "notes", mode: 0o644))
        #expect(!FileActions.runsAsProgram(name: "photo.jpg", mode: 0o755))
    }
}

@MainActor
@Suite struct ViewChoiceTests {
    @Test func languageChoices() {
        #expect(Localization.language(for: "ru") == .russian)
        #expect(Localization.language(for: "en") == .english)
        #expect(Localization.language(for: "system") == nil)
        #expect(Localization.language(for: nil) == nil)
    }

    @Test func appearanceChoices() {
        #expect(MacSnifferApp.appearance("light")?.name == .aqua)
        #expect(MacSnifferApp.appearance("dark")?.name == .darkAqua)
        #expect(MacSnifferApp.appearance("system") == nil)
    }
}

@Suite struct SizeLanguageTests {
    @Test func sizesFollowTheChosenLanguage() async {
        let other: UILanguage = Localization.detected == .russian ? .english : .russian
        await Localization.$override.withValue(other) {
            let text = formatBytes(494_000_000_000)
            #expect(text.contains(other == .russian ? "ГБ" : "GB"))
        }
    }
}
