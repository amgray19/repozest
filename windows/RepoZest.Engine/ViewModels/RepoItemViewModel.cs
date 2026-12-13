using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

public enum RepoStatus { Checking, Clean, NeedsCleaning, Problem }

public static class PathText
{
    /// The folder's own name, whichever slash the engine used.
    public static string NameOf(string path)
    {
        var trimmed = path.TrimEnd('/', '\\');
        var cut = trimmed.LastIndexOfAny(['/', '\\']);
        return cut < 0 ? trimmed : trimmed[(cut + 1)..];
    }

    /// One spelling for comparing paths from the engine, the folder picker, and the saved list.
    public static string Key(string path) => path.Replace('\\', '/').TrimEnd('/').ToUpperInvariant();

    /// Windows Terminal splits its command line at ";", even inside a quoted folder.
    public static string ForTerminal(string folder) => folder.Replace(";", "\\;");
}

/// One row of the repository list and the data behind the detail pane.
public sealed class RepoItemViewModel(string path) : ObservableObject
{
    bool _needsCombine;

    public string Path { get; } = path;

    /// The saved choice for uncommitted changes: skip, stash, asIs, or commit.
    public string DirtyAction
    {
        get => _dirtyAction;
        set
        {
            if (SetProperty(ref _dirtyAction, value)) OnPropertyChanged(string.Empty);
        }
    }
    string _dirtyAction = "skip";
    public string Name => PathText.NameOf(Path);
    public string DisplayPath => Path.Replace('/', '\\');
    public Inspection? Inspection { get; private set; }
    public string? Error { get; private set; }

    /// Set when a clean was refused because both sides changed; the engine's own wording says to combine first.
    public bool NeedsCombine
    {
        get => _needsCombine;
        set => SetProperty(ref _needsCombine, value);
    }

    public void Update(Inspection? inspection, string? error)
    {
        Inspection = inspection;
        Error = error;
        _pushCode = null;
        _hasExtraWorktrees = false;
        if (inspection?.IsClean == true) _needsCombine = false;
        OnPropertyChanged(string.Empty); // every property
    }

    /// The saved How to Clean choice: rewrite or mailmap.
    public string Method { get; set; } = "rewrite";
    public bool UsesMailmap => Method == "mailmap";

    /// A clean or combine was refused because of extra worktrees.
    public bool HasExtraWorktrees { get => _hasExtraWorktrees; set { _hasExtraWorktrees = value; OnPropertyChanged(string.Empty); } }
    bool _hasExtraWorktrees;

    /// History moved by something other than a push: the last clean's check and remote gap no longer describe it.
    public void ForgetLastResult() => (Verified, RemoteGap) = (null, null);

    /// "Force-push as is" for uncommitted changes: nothing is cleaned, but a run still pushes it.
    public bool PushesAsIs => !NotYours && HasRemote && DirtyAction == "asIs" && Inspection is { Dirty: true, IsClean: false };
    public bool CanInclude => CanClean || PushesAsIs;

    /// "Include in the next run": the user's choice for this session. Without one, as on the Mac, older copies and
    /// repositories an earlier run backed up are left out.
    /// The repository's own choice about cleaning unpushed commits on a schedule; null follows the setting for all.
    public bool? AutoClean { get; set; }

    /// Set when a push or clean found the remote ahead: "behind" or "rewritten".
    public string? RemoteGap
    {
        get => _remoteGap;
        set { _remoteGap = value; OnPropertyChanged(string.Empty); }
    }
    string? _remoteGap;

    /// The remote refuses your pushes: someone else's project, never cleaned or pushed.
    public bool NotYours { get => _notYours; set { _notYours = value; OnPropertyChanged(string.Empty); } }
    bool _notYours;

    /// The path of an up-to-date copy of the same remote, when this one is behind it.
    public string? OlderThan { get => _olderThan; set { _olderThan = value; OnPropertyChanged(string.Empty); } }
    string? _olderThan;

    /// Set after a clean: what the rewritten history was checked to hold.
    public Analysis? Verified { get => _verified; set { _verified = value; OnPropertyChanged(string.Empty); } }
    Analysis? _verified;

    public bool Included => CanInclude && (_include ?? (OlderThan is null && Inspection?.LatestBackup is null));
    bool? _include;

    public void SetIncluded(bool on)
    {
        _include = on;
        OnPropertyChanged(string.Empty);
    }

    string? _pushCode, _pushMessage;

    /// A push that didn't go through: the engine's code and message, until the repository is read again.
    public void SetPushProblem(string code, string message)
    {
        (_pushCode, _pushMessage) = (code, message);
        OnPropertyChanged(string.Empty);
    }

    public bool PushFailed => _pushCode is not null;
    public bool PushTooLarge => _pushCode == "tooLarge";
    public bool PushProtected => _pushCode == "protected";
    public bool PushSignIn => _pushCode == "auth";
    public bool CanPushAgain => _pushCode is "protected" or "auth" or "pushFailed";

    public RepoStatus Status =>
        _pushCode is not null ? RepoStatus.Problem
        : Inspection is null ? (Error is null ? RepoStatus.Checking : RepoStatus.Problem)
        : Inspection.IsClean ? RepoStatus.Clean
        : Inspection.Dirty ? RepoStatus.Problem
        : RepoStatus.NeedsCleaning;

    public bool IsChecking => Status == RepoStatus.Checking;
    public bool IsClean => Status == RepoStatus.Clean;
    public bool IsNeedsCleaning => Status == RepoStatus.NeedsCleaning && !NotYours && OlderThan is null;
    public bool IsNotYours => Status == RepoStatus.NeedsCleaning && NotYours;
    public bool IsOlderCopy => Status == RepoStatus.NeedsCleaning && !NotYours && OlderThan is not null;
    public bool IsProblem => Status == RepoStatus.Problem;

    /// Uncommitted changes and an unreadable repository are both a problem, but the Mac draws them differently.
    public bool IsDirty => Status == RepoStatus.Problem && Inspection is not null;
    public bool IsStopped => Status == RepoStatus.Problem && Inspection is null;

    bool Unclean => _pushCode is null && Status == RepoStatus.NeedsCleaning;

    public string StatusText => Unclean && NotYours ? "Not yours" : Unclean && OlderThan is not null ? "Older copy" : _pushCode switch
    {
        "tooLarge" => "A file is too large for GitHub",
        "protected" => "Branch protection blocked the push",
        "auth" => "Git couldn't sign in to GitHub",
        "pushFailed" => "Push failed",
        _ => ReadStatusText,
    };

    string ReadStatusText => Status switch
    {
        RepoStatus.Checking => "Checking history",
        RepoStatus.Clean => "Already clean",
        RepoStatus.NeedsCleaning => "Ready to clean",
        _ => Inspection is null ? "Stopped" : "Uncommitted changes",
    };

    public string StatusDetail => Unclean && NotYours ? "The remote doesn't accept pushes from you, so this is someone else's project. RepoZest never rewrites or pushes it."
        : Unclean && OlderThan is { } live ? $"Another copy in your list, {live}, is up to date with the same remote. Clean that one instead."
        : _pushCode switch
    {
        "tooLarge" => "GitHub rejects files over 100 MB. Strip files over 95 MB from the history, then push again.",
        "protected" => "Allow force pushes for this repository on GitHub, push again, then turn protection back on.",
        "auth" => "Run gh auth login in Terminal or add an SSH key, then push again.",
        "pushFailed" => _pushMessage!,
        _ => ReadStatusDetail,
    };

    string ReadStatusDetail => Status switch
    {
        RepoStatus.Checking => "Reading commits and trailers.",
        RepoStatus.Clean => "Every commit from you or your AI tools is yours, and no AI co-author trailers or Finder .DS_Store files remain.",
        RepoStatus.NeedsCleaning => Summary,
        _ => Inspection is null
            ? Error ?? "This repository is not available."
            : "Choose what happens to them below.\n" + Summary,
    };

    string Summary
    {
        get
        {
            var a = Inspection!.Analysis;
            var claim = Plural(a.ToClaim, "commit");
            var main = a.Footers > 0
                ? $"{Plural(a.Trailers, "AI co-author line")} and {Plural(a.Footers, "AI footer")} to remove and {claim} to credit to you."
                : $"{Plural(a.Trailers, "AI co-author trailer")} to remove and {claim} to credit to you.";
            return Inspection.FinderFiles > 0
                ? $"{main}\nFinder .DS_Store files in {Plural(Inspection.FinderFiles, "commit")} are removed too."
                : main;
        }
    }

    public string AccessibleName => $"{Name}, {StatusText}";

    public string Remote => string.IsNullOrEmpty(Inspection?.Origin) ? "No remote" : Inspection.Origin;
    public bool HasRemote => !string.IsNullOrEmpty(Inspection?.Origin);

    public string StatAiLines => Inspection is null ? "\u2026" : Inspection.AiLines.ToString("N0");
    public string StatToClaim => Inspection is null ? "\u2026" : Inspection.Analysis.ToClaim.ToString("N0");
    public string StatKept => Inspection is null ? "\u2026" : Inspection.KeptContributors.ToString("N0");

    /// The engine names a backup by its UTC time; shown as on the Mac: the day large, the year and time under it.
    public static DateTime? BackupTime(string? name)
    {
        var digits = System.Text.RegularExpressions.Regex.Match(name ?? "", @"\d{14}").Value;
        return DateTime.TryParseExact(digits, "yyyyMMddHHmmss", System.Globalization.CultureInfo.InvariantCulture,
            System.Globalization.DateTimeStyles.AssumeUniversal, out var time) ? time : null;
    }

    public string StatLastBackup => Inspection?.LatestBackup is not { } name ? "None"
        : BackupTime(name)?.ToString("MMM d", System.Globalization.CultureInfo.GetCultureInfo("en-US")) ?? name;

    public string CaptionAiLines => Inspection is null ? "" : Inspection.Analysis.Footers > 0
        ? $"{Inspection.Analysis.Trailers} co-author, {Plural(Inspection.Analysis.Footers, "footer line")} to remove"
        : $"{Plural(Inspection.Analysis.Trailers, "co-author line")} to remove";
    public string CaptionToClaim => Inspection is null ? "" : Inspection.Analysis.Commits == 1 ? "of 1 commit" : $"of {Inspection.Analysis.Commits} commits become yours";
    public string CaptionKept => Inspection is null ? "" : Inspection.KeptContributors == 1 ? "1 other person keeps their credit" : $"{Inspection.KeptContributors} other people keep their credit";
    public string CaptionBackup => Inspection?.LatestBackup is not { } name ? "made before each rewrite"
        : BackupTime(name)?.ToString("yyyy, h:mm tt", System.Globalization.CultureInfo.GetCultureInfo("en-US")) ?? "";

    /// "Force-push as is" cleans nothing, so only Clean and Push applies to it.
    public bool CanClean => !NotYours && Inspection is { } i && (i.Dirty ? DirtyAction is "stash" or "commit" : !i.IsClean);
    public bool CanPush => !NotYours && Inspection is { } i && HasRemote && (!i.Dirty || DirtyAction != "skip");

    static string Plural(int n, string noun) => n == 1 ? $"1 {noun}" : $"{n} {noun}s";
}
