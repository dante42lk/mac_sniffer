namespace WinSniffer;

internal static class Program
{
    [STAThread]
    private static void Main(string[] args)
    {
        ApplicationConfiguration.Initialize();
        UiText.LoadLanguage();
        Application.Run(new MainWindow(args.FirstOrDefault()));
    }
}
