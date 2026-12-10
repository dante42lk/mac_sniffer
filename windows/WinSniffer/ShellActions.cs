using System.Runtime.InteropServices;
using System.Diagnostics;

namespace WinSniffer;

internal static class ShellActions
{
    private static readonly Guid RecycleFolder = new("B7534046-3ECB-4C18-BE4E-64CD4CB7D6AC");
    private static readonly Guid TransferHandler = new("D5E346A1-F753-4932-B403-4574800E2498");
    private static readonly Guid ShellItemId = typeof(IShellItem).GUID;
    private static readonly Guid TransferSourceId = typeof(ITransferSource).GUID;

    // Types Windows runs instead of showing: PATHEXT defaults plus installers, shortcuts, and script hosts.
    private static readonly HashSet<string> ProgramExtensions = new(StringComparer.OrdinalIgnoreCase)
    {
        ".exe", ".com", ".bat", ".cmd", ".vbs", ".vbe", ".js", ".jse", ".wsf", ".wsh", ".msc", ".ps1", ".psm1",
        ".lnk", ".url", ".pif", ".scr", ".cpl", ".msi", ".msp", ".mst", ".hta", ".reg", ".jar", ".appref-ms",
        ".application", ".scf", ".settingcontent-ms", ".appx", ".msix", ".appxbundle", ".msixbundle",
    };

    /// True when opening the file runs it (or what it points to) rather than showing it.
    public static bool RunsAsProgram(string path) => ProgramExtensions.Contains(Path.GetExtension(path.TrimEnd(' ', '.')));

    public static void OpenFile(string path)
    {
        var attributes = File.GetAttributes(path);
        if ((attributes & (FileAttributes.Directory | FileAttributes.ReparsePoint)) != 0)
            throw new IOException("The item changed since it was scanned. Rescan and try again.");
        using var process = Process.Start(new ProcessStartInfo(path) { UseShellExecute = true, Verb = "open" });
    }

    public static NativeFiles.FileIdentity RecycleIdentity(string path, bool directory)
    {
        string root = Path.GetPathRoot(path)!;
        if (path == root || new DriveInfo(root).DriveType != DriveType.Fixed)
            throw new IOException("The Recycle Bin action is available for items on local fixed drives.");

        for (string? current = path; current is not null; current = Path.GetDirectoryName(current))
        {
            var attributes = File.GetAttributes(current);
            if (attributes.HasFlag(FileAttributes.ReparsePoint))
                throw new IOException("This path contains a link, mount point, or cloud placeholder.");
            if (current == path && attributes.HasFlag(FileAttributes.Directory) != directory)
                throw new IOException("The item changed since it was scanned. Rescan and try again.");
        }

        using var handle = NativeFiles.OpenMetadata(path);
        if (handle.IsInvalid || !NativeFiles.TryGetIdentity(handle, out var identity))
            throw new IOException("Windows could not verify the file identity.");
        return identity;
    }

    public static void Recycle(string path)
    {
        IShellItem? item = null, parent = null, destination = null, recycled = null;
        object? transfer = null;
        try
        {
            Check(SHCreateItemFromParsingName(path, 0, in ShellItemId, out item));
            Check(item!.GetParent(out parent));
            Check(SHGetKnownFolderItem(in RecycleFolder, 0, 0, in ShellItemId, out destination));
            Check(parent.BindToHandler(0, in TransferHandler, in TransferSourceId, out transfer));
            // Invoke the dedicated recycle operation. Its result includes the new Shell item.
            Check(((ITransferSource)transfer).RecycleItem(item, destination!, 0, out recycled));
            if (recycled is null)
                throw new IOException("Windows did not confirm that the item reached the Recycle Bin.");
        }
        finally
        {
            foreach (var value in new[] { recycled, transfer, destination, parent, item })
            {
                if (value is not null)
                    Marshal.ReleaseComObject(value);
            }
        }
    }

    public static void Reveal(string path)
    {
        Check(SHParseDisplayName(path, 0, out nint idList, 0, out _));
        try
        {
            Check(SHOpenFolderAndSelectItems(idList, 0, 0, 0));
        }
        finally
        {
            Marshal.FreeCoTaskMem(idList);
        }
    }

    private static void Check(int result)
    {
        if (result < 0)
            Marshal.ThrowExceptionForHR(result);
    }

    [ComImport, Guid("43826D1E-E718-42EE-BC55-A1E261C37BFE"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IShellItem
    {
        [PreserveSig]
        int BindToHandler(nint context, in Guid handler, in Guid id, [MarshalAs(UnmanagedType.IUnknown)] out object result);
        [PreserveSig]
        int GetParent(out IShellItem parent);
    }

    [ComImport, Guid("00ADB003-BDE9-45C6-8E29-D09F9353E108"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface ITransferSource
    {
        // Earlier vtable slots declared to preserve the native interface order.
        void Advise();
        void Unadvise();
        void SetProperties();
        void OpenItem();
        void MoveItem();
        [PreserveSig]
        int RecycleItem(IShellItem source, IShellItem destination, uint flags, out IShellItem? recycled);
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SHCreateItemFromParsingName(string path, nint context, in Guid id, out IShellItem? item);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHGetKnownFolderItem(in Guid folder, uint flags, nint token, in Guid id, out IShellItem? item);

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, ExactSpelling = true)]
    private static extern int SHParseDisplayName(string path, nint context, out nint list, uint mask, out uint attributes);

    [DllImport("shell32.dll", ExactSpelling = true)]
    private static extern int SHOpenFolderAndSelectItems(nint list, uint count, nint children, uint flags);
}
