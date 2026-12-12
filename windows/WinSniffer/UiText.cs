using System.Globalization;

namespace WinSniffer;

internal static class UiText
{
    private static readonly CultureInfo SystemCulture = CultureInfo.CurrentUICulture;
    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WinSniffer", "language.txt");
    public static string Language { get; private set; } = "system";
    public static CultureInfo Culture { get; private set; } = SystemCulture;
    private static bool Russian => Culture.TwoLetterISOLanguageName == "ru";

    private static readonly Dictionary<string, string> Translations = new(StringComparer.Ordinal)
    {
        ["Open folder"] = "Открыть папку", ["Scan drive ▾"] = "Сканировать диск ▾",
        ["Rescan"] = "Повторить", ["Stop"] = "Стоп", ["Back"] = "Назад",
        ["Forward"] = "Вперёд", ["Up"] = "Вверх", ["Depth"] = "Глубина",
        ["Language ▾"] = "Язык ▾", ["System language"] = "Язык системы",
        ["Appearance ▾"] = "Оформление ▾", ["Use Windows setting"] = "Как в Windows", ["Light"] = "Светлое", ["Dark"] = "Тёмное",
        ["Updates ▾"] = "Обновления ▾", ["Version {0}"] = "Версия {0}", ["unknown"] = "неизвестна",
        ["Check for updates…"] = "Проверить обновления…", ["Open releases page"] = "Открыть страницу выпусков",
        ["Latest release"] = "Последний выпуск", ["Release candidates"] = "Предварительные выпуски",
        ["Checking…"] = "Проверка…", ["Downloading {0}%"] = "Загрузка {0}%",
        ["WinSniffer {0} is up to date."] = "Установлена последняя версия WinSniffer: {0}.",
        ["No release is available for this choice yet."] = "Подходящих выпусков пока нет.",
        ["Update WinSniffer?"] = "Обновить WinSniffer?", ["Switch version?"] = "Сменить версию?",
        ["WinSniffer {0} is available. You have {1}."] = "Доступна версия WinSniffer {0}. У вас установлена {1}.",
        ["The latest full release is WinSniffer {0}, which is older than your {1}. Go back to it?"] =
            "Последний полный выпуск — WinSniffer {0}, он старше вашей версии {1}. Вернуться к нему?",
        ["WinSniffer will download it from GitHub and restart."] = "WinSniffer загрузит её с GitHub и перезапустится.",
        ["That version cannot update itself. To get a newer one later, download it from GitHub."] =
            "Эта версия не умеет обновляться сама. Более новую придётся загрузить с GitHub вручную.",
        ["This is a development build. Download a release to use updates."] =
            "Это сборка для разработки. Чтобы получать обновления, загрузите выпуск.",
        ["Could not reach GitHub. Check your connection and try again."] =
            "Не удалось связаться с GitHub. Проверьте подключение и попробуйте снова.",
        ["The download does not match its published checksum."] = "Загруженный файл не совпадает с опубликованной контрольной суммой.",
        ["The update does not contain WinSniffer.exe."] = "В обновлении нет файла WinSniffer.exe.",
        ["The update was not installed."] = "Обновление не установлено.",
        ["Highlight by name"] = "Выделить по имени", ["Highlight tiles by name"] = "Выделить плитки по имени",
        ["Treemap depth"] = "Глубина карты", ["Disk usage treemap"] = "Карта использования диска",
        ["Use the arrow keys to select a tile, Enter to open it, and Shift+F10 for actions."] =
            "Стрелки выбирают плитку, Enter открывает её, Shift+F10 показывает действия.",
        ["Choose a folder to scan"] = "Выберите папку для сканирования",
        ["No drives available"] = "Нет доступных дисков",
        ["Scanning…"] = "Сканирование…", ["Stopping…"] = "Остановка…",
        ["Stopped · partial results"] = "Остановлено · неполные результаты",
        ["Scan progress"] = "Ход сканирования", ["Estimated scan progress"] = "Примерный ход сканирования",
        ["Estimate from folders discovered so far"] = "Оценка по уже обнаруженным папкам",
        ["{0} free"] = "Свободно: {0}", ["{0} free of {1}"] = "Свободно: {0} из {1}",
        ["Moved to Recycle Bin: {0} — empty it to free space"] = "В корзине: {0} — очистите её, чтобы освободить место",
        ["Home folder — {0}"] = "Домашняя папка — {0}", ["{0} not ready"] = "{0} не готов", ["Free space unavailable"] = "Не удалось узнать свободное место",
        ["Live updates unavailable · Rescan to refresh"] = "Автообновление недоступно · повторите сканирование",
        ["Stopped · partial results · Live updates unavailable"] = "Остановлено · неполные результаты · автообновление недоступно",
        ["{0} allocated"] = "Занято: {0}", ["{0:N0} unreadable"] = "Недоступно: {0:N0}",
        ["unreadable"] = "недоступно", ["skipped"] = "пропущено",
        ["Unreadable"] = "Недоступно", ["Skipped"] = "Пропущено",
        ["Link, mount point, or cloud placeholder skipped"] = "Ссылка, точка подключения или облачный файл пропущены",
        ["Open in treemap"] = "Открыть на карте", ["Open file"] = "Открыть файл",
        ["Opening this file runs it as a program."] = "При открытии этот файл будет запущен как программа.",
        ["Run program?"] = "Запустить программу?",
        ["Show in File Explorer"] = "Показать в Проводнике",
        ["Preview"] = "Предпросмотр", ["Copy path"] = "Копировать путь",
        ["Move to Recycle Bin…"] = "Переместить в корзину…", ["Move to Recycle Bin"] = "Переместить в корзину",
        ["Recycling is available after the scan finishes or stops."] = "Перемещение в корзину доступно после завершения или остановки сканирования.",
        ["Preview · {0}"] = "Предпросмотр · {0}",
        ["Preview unavailable for links and placeholders."] = "Предпросмотр ссылок и облачных файлов недоступен.",
        ["Text preview unavailable for this file."] = "Текстовый предпросмотр этого файла недоступен.",
        ["Move this file to the Recycle Bin?"] = "Переместить этот файл в корзину?",
        ["Move this folder and its contents to the Recycle Bin?"] = "Переместить эту папку и её содержимое в корзину?",
        ["{0} allocated in this scan"] = "Занято по данным сканирования: {0}",
        ["The item changed while the confirmation was open."] = "Объект изменился, пока было открыто окно подтверждения.",
        ["The item changed since it was scanned. Rescan and try again."] = "Объект изменился. Повторите сканирование и попробуйте снова.",
        ["The Recycle Bin action is available for items on local fixed drives."] = "Действие доступно для объектов на локальных несъёмных дисках.",
        ["This path contains a link, mount point, or cloud placeholder."] = "Путь содержит ссылку, точку подключения или облачный файл.",
        ["Windows could not verify the file identity."] = "Windows не удалось проверить идентификатор файла.",
        ["Windows did not confirm that the item reached the Recycle Bin."] = "Windows не подтвердила перемещение объекта в корзину.",
        ["Reading files…"] = "Чтение файлов…",
        ["Choose a folder or drive to begin"] = "Выберите папку или диск",
        ["Links and mounted folders are skipped"] = "Ссылки и подключённые папки пропускаются",
        ["Windows denied access or could not read this folder"] = "Windows отказала в доступе или не смогла прочитать папку",
        ["This folder has no items to display"] = "В этой папке нечего показать",
        ["Created"] = "Создан", ["Modified"] = "Изменён", ["Accessed"] = "Открыт",
        ["Unavailable"] = "Нет данных", ["just now"] = "только что",
        ["in {0}"] = "через {0}", ["{0} ago"] = "{0} назад"
    };

    public static string T(string english) => Russian && Translations.TryGetValue(english, out var value) ? value : english;
    public static string F(string english, params object[] args) => string.Format(Culture, T(english), args);

    public static void LoadLanguage()
    {
        try { SetLanguage(File.ReadAllText(SettingsPath).Trim()); }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public static void SetLanguage(string language, bool save = false)
    {
        Language = language is "en" or "ru" ? language : "system";
        Culture = Language switch
        {
            "en" => CultureInfo.GetCultureInfo("en-US"),
            "ru" => CultureInfo.GetCultureInfo("ru-RU"),
            _ => SystemCulture
        };
        if (!save)
            return;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
            File.WriteAllText(SettingsPath, Language);
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public static string Unit(long count, string english)
    {
        string noun;
        if (!Russian)
            noun = count == 1 ? english : english + "s";
        else
        {
            var forms = english switch
            {
                "file" => ("файл", "файла", "файлов"),
                "year" => ("год", "года", "лет"),
                "day" => ("день", "дня", "дней"),
                "hour" => ("час", "часа", "часов"),
                "minute" => ("минута", "минуты", "минут"),
                "second" => ("секунда", "секунды", "секунд"),
                _ => (english, english, english)
            };
            noun = count % 100 is >= 11 and <= 14 ? forms.Item3 : (count % 10) switch
            {
                1 => forms.Item1,
                >= 2 and <= 4 => forms.Item2,
                _ => forms.Item3
            };
        }
        return string.Create(Culture, $"{count:N0} {noun}");
    }
}
