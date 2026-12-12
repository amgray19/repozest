using System.Runtime.Versioning;
using Microsoft.Win32;

namespace RepoZest.Engine;

/// "Clean with RepoZest" on a folder's right-click menu in File Explorer, for this user only.
[SupportedOSPlatform("windows")]
public static class ExplorerMenu
{
    public const string Verb = @"Software\Classes\Directory\shell\RepoZest";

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
