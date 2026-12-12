using System.Globalization;
using System.IO.Compression;
using System.Reflection;
using System.Runtime.InteropServices;
using System.Security.Cryptography;
using System.Text.Json;
using System.Text.RegularExpressions;

namespace WinSniffer;

/// <summary>A release version such as 1.2.0 or 1.2.0-rc.1. A candidate sorts before its full release.</summary>
internal readonly record struct AppVersion(int Major, int Minor, int Patch, int? Candidate) : IComparable<AppVersion>
{
    public static AppVersion? Parse(string? text)
    {
        var match = Regex.Match(text ?? "", @"\A(\d{1,6})\.(\d{1,6})\.(\d{1,6})(?:-rc\.(\d{1,6}))?(?:\+.*)?\z", RegexOptions.CultureInvariant);
        if (!match.Success)
            return null;
        int Part(int group) => int.Parse(match.Groups[group].Value, CultureInfo.InvariantCulture);
        return new AppVersion(Part(1), Part(2), Part(3), match.Groups[4].Success ? Part(4) : null);
    }

    public int CompareTo(AppVersion other) =>
        (Major, Minor, Patch, Candidate ?? int.MaxValue).CompareTo((other.Major, other.Minor, other.Patch, other.Candidate ?? int.MaxValue));

    public override string ToString() => string.Create(CultureInfo.InvariantCulture,
        $"{Major}.{Minor}.{Patch}{(Candidate is { } number ? $"-rc.{number}" : "")}");
}

internal sealed record AppRelease(AppVersion Version, string ArchiveName, Uri Archive, Uri Checksums);

/// <summary>Finds, verifies, and installs WinSniffer releases from GitHub. It contacts GitHub only when asked.</summary>
internal static class Updater
{
    private const string Repository = "dante42lk/mac_sniffer";
    public const string ReleasesPage = $"https://github.com/{Repository}/releases";
    private const string Executable = "WinSniffer.exe";
    private const long MaximumDownload = 500L * 1024 * 1024;
    /// <summary>The first version with this updater; older ones have to be replaced by hand.</summary>
    public static readonly AppVersion FirstUpdatable = new(1, 2, 0, 2);

    private static readonly string SettingsPath = Path.Combine(
        Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "WinSniffer", "channel.txt");
    private static readonly Lazy<HttpClient> Client = new(() =>
    {
        var client = new HttpClient { Timeout = TimeSpan.FromMinutes(15) };
        client.DefaultRequestHeaders.UserAgent.ParseAdd("WinSniffer");
        return client;
    });

    public static AppVersion? Current { get; } = AppVersion.Parse(
        typeof(Updater).Assembly.GetCustomAttribute<AssemblyInformationalVersionAttribute>()?.InformationalVersion);

    /// <summary>Whether release candidates are offered. Until a choice is saved, it follows the running build.</summary>
    public static bool Candidates { get; private set; } = Current?.Candidate is not null;

    public static void LoadChannel()
    {
        try
        {
            string saved = File.ReadAllText(SettingsPath).Trim();
            if (saved is "latest" or "candidate")
                Candidates = saved == "candidate";
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public static void SetChannel(bool candidates)
    {
        Candidates = candidates;
        try
        {
            Directory.CreateDirectory(Path.GetDirectoryName(SettingsPath)!);
            File.WriteAllText(SettingsPath, candidates ? "candidate" : "latest");
        }
        catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
    }

    public static async Task<AppRelease?> FindAsync(bool candidates, CancellationToken token)
    {
        string json = await Client.Value.GetStringAsync(
            $"https://api.github.com/repos/{Repository}/releases?per_page=100", token).ConfigureAwait(false);
        return Choose(json, candidates, RuntimeInformation.ProcessArchitecture == Architecture.Arm64 ? "win-arm64" : "win-x64");
    }

    /// <summary>The newest Windows release of the channel. The candidate channel also takes a newer full release.</summary>
    public static AppRelease? Choose(string json, bool candidates, string runtime)
    {
        using var document = JsonDocument.Parse(json);
        AppRelease? newest = null;
        foreach (var release in document.RootElement.EnumerateArray())
        {
            string tag = release.GetProperty("tag_name").GetString() ?? "";
            const string prefix = "windows-v";
            if (!tag.StartsWith(prefix, StringComparison.Ordinal) || AppVersion.Parse(tag[prefix.Length..]) is not { } version)
                continue;
            bool preview = release.GetProperty("prerelease").GetBoolean() || version.Candidate is not null;
            if (release.GetProperty("draft").GetBoolean() || preview && !candidates)
                continue;
            string name = $"WinSniffer-{version}-{runtime}.zip";
            if (Asset(release, tag, name) is { } archive && Asset(release, tag, "SHA256SUMS.txt") is { } sums &&
                (newest is null || version.CompareTo(newest.Version) > 0))
                newest = new AppRelease(version, name, archive, sums);
        }
        return newest;
    }

    // Only this repository's own release files are accepted, whatever the listing says.
    private static Uri? Asset(JsonElement release, string tag, string name)
    {
        foreach (var asset in release.GetProperty("assets").EnumerateArray())
            if (asset.GetProperty("name").GetString() == name &&
                asset.GetProperty("browser_download_url").GetString() == $"{ReleasesPage}/download/{tag}/{name}")
                return new Uri($"{ReleasesPage}/download/{tag}/{name}");
        return null;
    }

    /// <summary>Why this copy cannot replace itself, or null when it can.</summary>
    public static string? Blocked(string? executable)
    {
        if (executable is null || !Path.GetExtension(executable).Equals(".exe", StringComparison.OrdinalIgnoreCase) ||
            Path.GetFileNameWithoutExtension(executable).Equals("dotnet", StringComparison.OrdinalIgnoreCase) ||
            File.Exists(Path.ChangeExtension(executable, ".dll")))
            return "This is a development build. Download a release to use updates.";
        return null;
    }

    /// <summary>Downloads the release, checks it against its published SHA-256, and swaps it in for <paramref name="executable"/>.</summary>
    public static async Task InstallAsync(AppRelease release, string executable, IProgress<int> progress, CancellationToken token)
    {
        string work = Directory.CreateTempSubdirectory("WinSniffer-update-").FullName;
        try
        {
            string sums = await Client.Value.GetStringAsync(release.Checksums, token).ConfigureAwait(false);
            string archive = Path.Combine(work, "update.zip");
            await DownloadAsync(release.Archive, archive, progress, token).ConfigureAwait(false);
            Verify(archive, release.ArchiveName, sums);
            token.ThrowIfCancellationRequested();
            Replace(archive, executable);
        }
        finally
        {
            try { Directory.Delete(work, recursive: true); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException) { }
        }
    }

    private static async Task DownloadAsync(Uri source, string target, IProgress<int> progress, CancellationToken token)
    {
        using var response = await Client.Value.GetAsync(source, HttpCompletionOption.ResponseHeadersRead, token).ConfigureAwait(false);
        response.EnsureSuccessStatusCode();
        long? total = response.Content.Headers.ContentLength;
        await using var input = await response.Content.ReadAsStreamAsync(token).ConfigureAwait(false);
        await using var output = File.Create(target);
        var buffer = new byte[128 * 1024];
        long done = 0;
        int shown = -1;
        for (int read; (read = await input.ReadAsync(buffer, token).ConfigureAwait(false)) > 0;)
        {
            if ((done += read) > MaximumDownload)
                throw new InvalidDataException("The download does not match its published checksum.");
            await output.WriteAsync(buffer.AsMemory(0, read), token).ConfigureAwait(false);
            if (total is > 0 && (int)Math.Min(100, done * 100 / total.Value) is var percent && percent != shown)
                progress.Report(shown = percent);
        }
    }

    public static void Verify(string archive, string name, string sums)
    {
        using var stream = File.OpenRead(archive);
        string actual = Convert.ToHexString(SHA256.HashData(stream));
        bool listed = sums.Split('\n').Select(line => line.Split(' ', StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries))
            .Any(parts => parts.Length == 2 && parts[1] == name && parts[0].Equals(actual, StringComparison.OrdinalIgnoreCase));
        if (!listed)
            throw new InvalidDataException("The download does not match its published checksum.");
    }

    /// <summary>Windows lets a running program be renamed but not overwritten, so the old file steps aside first.</summary>
    public static void Replace(string archive, string executable)
    {
        string fresh = executable + ".new", old = executable + ".old";
        using (var zip = ZipFile.OpenRead(archive))
        {
            var entry = zip.GetEntry(Executable) ?? throw new InvalidDataException("The update does not contain WinSniffer.exe.");
            entry.ExtractToFile(fresh, overwrite: true);
        }
        try
        {
            File.Move(executable, old, overwrite: true);
            try { File.Move(fresh, executable); }
            catch
            {
                File.Move(old, executable);
                throw;
            }
        }
        catch
        {
            File.Delete(fresh);
            throw;
        }
    }

    /// <summary>Removes the previous version left by <see cref="Replace"/> once its process has exited.</summary>
    public static async Task CleanUpAsync(string? executable)
    {
        if (Blocked(executable) is not null)
            return;
        string old = executable + ".old";
        for (int attempt = 0; attempt < 10 && File.Exists(old); attempt++)
        {
            try { File.Delete(old); }
            catch (Exception error) when (error is IOException or UnauthorizedAccessException)
            {
                await Task.Delay(1000).ConfigureAwait(false);
            }
        }
    }
}
