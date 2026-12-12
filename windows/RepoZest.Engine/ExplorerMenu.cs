using System.Runtime.Versioning;
using Microsoft.Win32;

namespace RepoZest.Engine;

/// "Clean with RepoZest" on a folder's right-click menu in File Explorer, for this user only.
[SupportedOSPlatform("windows")]
public static class ExplorerMenu
{
    public const string Verb = @"Software\Classes\Directory\shell\RepoZest";

    /// False inside an MSIX package, where Windows keeps registry writes to the package and File Explorer never sees them.
    public static bool Available { get; } = !IsPackaged();

    [System.Runtime.InteropServices.DllImport("kernel32.dll", CharSet = System.Runtime.InteropServices.CharSet.Unicode)]
    static extern int GetCurrentPackageFullName(ref int length, char[]? name);

    static bool IsPackaged()
    {
        const int noPackage = 15700; // APPMODEL_ERROR_NO_PACKAGE
        var length = 0;
        return GetCurrentPackageFullName(ref length, null) != noPackage;
    }

    public static bool IsOn(string key = Verb)
    {
        using var found = Registry.CurrentUser.OpenSubKey(key + @"\command");
        return found is not null;
    }

    public static void Set(bool on, string exe, string key = Verb)
    {
        if (!on)
        {
            Registry.CurrentUser.DeleteSubKeyTree(key, throwOnMissingSubKey: false);
            return;
        }
        using var menu = Registry.CurrentUser.CreateSubKey(key);
        menu.SetValue(null, "Clean with RepoZest");
        menu.SetValue("Icon", $"\"{exe}\"");
        using var command = menu.CreateSubKey("command");
        command.SetValue(null, $"\"{exe}\" \"%1\"");
    }
}
