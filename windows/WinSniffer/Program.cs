namespace WinSniffer;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        UiText.LoadLanguage();
        Theme.Load();
        Updater.LoadChannel();
        _ = Task.Run(() => Updater.CleanUpAsync(Environment.ProcessPath));
        Application.Run(new MainWindow(args.FirstOrDefault()));
    }
}
