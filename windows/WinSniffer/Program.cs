namespace WinSniffer;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        UiText.LoadLanguage();
        Theme.Load();
        Application.Run(new MainWindow(args.FirstOrDefault()));
    }
}
