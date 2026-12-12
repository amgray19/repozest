using System.Runtime.InteropServices;

namespace RepoZest.App;

/// Sends a folder to the Recycle Bin. Where Windows can't recycle it, Windows asks before deleting for good.
static class RecycleBin
{
    const uint Delete = 3;
    const ushort AllowUndo = 0x40, NoConfirmation = 0x10, WantNukeWarning = 0x4000, Silent = 0x4;

    public static bool Send(IntPtr owner, string folder)
    {
        // A network or removable drive has no Recycle Bin, so nothing there is touched.
        var root = Path.GetPathRoot(Path.GetFullPath(folder));
        if (root is null || root.StartsWith(@"\\", StringComparison.Ordinal) || new DriveInfo(root).DriveType != DriveType.Fixed) return false;
        var operation = new Operation
        {
            Window = owner, Function = Delete, From = Path.GetFullPath(folder) + "\0\0",
            Flags = AllowUndo | NoConfirmation | WantNukeWarning | Silent,
        };
        return SHFileOperation(ref operation) == 0 && !operation.Aborted && !Directory.Exists(folder);
    }

    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct Operation
    {
        public IntPtr Window;
        public uint Function;
        public string From;
        public string? To;
        public ushort Flags;
        [MarshalAs(UnmanagedType.Bool)] public bool Aborted;
        public IntPtr Mappings;
        public string? Title;
    }

    [DllImport("shell32.dll", CharSet = CharSet.Unicode, EntryPoint = "SHFileOperationW")]
    static extern int SHFileOperation(ref Operation operation);
}
