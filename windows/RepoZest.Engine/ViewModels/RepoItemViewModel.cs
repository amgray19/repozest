using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

public enum RepoStatus { Checking, Clean, NeedsCleaning, Problem }

/// Windows' own programs by full path: a bare name can also be found in the working folder, which is the repository.
public static class SystemPrograms
{
    public static string PowerShell => Path.Combine(Environment.SystemDirectory, "WindowsPowerShell", "v1.0", "powershell.exe");
    public static string Explorer => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe");
    /// The Store's app execution alias; absent when Windows Terminal isn't installed.
    public static string WindowsTerminal => Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData), "Microsoft", "WindowsApps", "wt.exe");
}

public static class PathText
{
    /// The folder's own name, whichever slash the engine used.
    public static string NameOf(string path)
    {
        var trimmed = path.TrimEnd('/', '\\');
        var cut = trimmed.LastIndexOfAny(['/', '\\']);
        return cut < 0 ? trimmed : trimmed[(cut + 1)..];
    }

    /// `name` in `folder`, numbered "name (2).ext" when something is already there, so an export never overwrites one.
    public static string Unused(string folder, string name)
    {
        var path = Path.Combine(folder, name);
        for (var n = 2; File.Exists(path) || Directory.Exists(path); n++)
            path = Path.Combine(folder, $"{System.IO.Path.GetFileNameWithoutExtension(name)} ({n}){System.IO.Path.GetExtension(name)}");
        return path;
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
        _working = null;
        _hasExtraWorktrees = false;
        if (inspection is null) (_outcome, _verified) = (null, null);   // a repository that can't be read is not Done
        if (inspection?.IsClean == true) _needsCombine = false;
        OnPropertyChanged(string.Empty); // every property
    }

    /// Only the error changed: a push problem, the running step, and the worktree mark stay.
    public void SetError(string? error)
    {
        if (error == Error) return;
        Error = error;
        OnPropertyChanged(string.Empty);
    }

    /// The saved How to Clean choice: rewrite or mailmap.
    public string Method { get; set; } = "rewrite";
    public bool UsesMailmap => Method == "mailmap";

    /// A clean or combine was refused because of extra worktrees.
    public bool HasExtraWorktrees { get => _hasExtraWorktrees; set { _hasExtraWorktrees = value; OnPropertyChanged(string.Empty); } }
    bool _hasExtraWorktrees;

    /// History moved by something other than a push: the last clean's check and remote gap no longer describe it.
    public void ForgetLastResult() => (Verified, RemoteGap, Outcome) = (null, null, null);

    /// The step running on this repository right now.
    public string? Working { get => _working; set { _working = value; OnPropertyChanged(string.Empty); } }
    string? _working;

    /// How the last run left it ("Pushed", "Cleaned, not pushed"): the Mac's Done and Skipped statuses.
    public string? Outcome { get => _outcome; set { _outcome = value; OnPropertyChanged(string.Empty); } }
    string? _outcome;

    public bool Skipped => Outcome is { } o && HasRemote && o.EndsWith("not pushed", StringComparison.Ordinal);

    /// "Force-push as is" for uncommitted changes: nothing is cleaned, but a run still pushes it.
    public bool PushesAsIs => !NotYours && HasRemote && DirtyAction == "asIs" && Inspection is { Dirty: true, IsClean: false };
    public bool CanInclude => PushOnly ? !NotYours && HasRemote
        : CanClean || PushesAsIs || (_include == true && !NotYours && Inspection is { Dirty: false });

    /// The repository's own choice about cleaning unpushed commits on a schedule; null follows the setting for all.
    public bool? AutoClean { get; set; }

    /// The id of the profile the engine resolves this repository to.
    public string? ProfileID { get; set; }

    /// The toolbar's Push Only mode: a run only pushes.
    public bool PushOnly { get => _pushOnly; set { _pushOnly = value; OnPropertyChanged(string.Empty); } }
    bool _pushOnly;

    /// Set when a push or clean found the remote ahead: "behind", "rewritten", or "diverged".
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

    /// The sidebar and Next Run checkbox: the saved choice, else as on the Mac, where older copies and repositories an
    /// earlier run backed up are left out.
    public bool IsTicked => !NotYours && (_include ?? (OlderThan is null && (PushOnly || Inspection is { IsClean: false, LatestBackup: null })));
    public bool CanTick => !NotYours && !Busy;

    /// Something is running, so the choice can't be changed.
    public bool Busy { get => _busy; set { _busy = value; OnPropertyChanged(nameof(CanTick)); } }
    bool _busy;
    public string IncludeLabel => $"Include {Name} in the next run";

    /// Ticked, and a run has something to do with it.
    public bool Included => IsTicked && CanInclude;
    bool? _include;

    public bool? SavedInclude { get => _include; set { _include = value; OnPropertyChanged(string.Empty); } }

    public void SetIncluded(bool on) => SavedInclude = on;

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
        _pushCode is not null || Error is not null ? RepoStatus.Problem
        : Inspection is null ? RepoStatus.Checking
        : Inspection.IsClean ? RepoStatus.Clean
        : Inspection.Dirty ? RepoStatus.Problem
        : RepoStatus.NeedsCleaning;

    public bool IsWorking => Working is not null;
    bool Unreadable => Error is not null;
    public bool NeedsYou => !IsWorking && (PushFailed || RemoteGap is not null || Unreadable);
    bool Settled => !IsWorking && !PushFailed;
    bool Plain => Settled && RemoteGap is null && Outcome is null;

    public bool IsBehind => Settled && RemoteGap == "behind";
    public bool IsRewrittenElsewhere => Settled && RemoteGap == "rewritten";
    public bool IsDiverged => Settled && RemoteGap == "diverged";
    public bool IsDone => Settled && RemoteGap is null && Outcome is not null && !Skipped;
    public bool IsSkipped => Settled && RemoteGap is null && Skipped;

    public bool IsChecking => Plain && Status == RepoStatus.Checking;
    public bool IsClean => Plain && Status == RepoStatus.Clean && !NotYours && OlderThan is null;
    public bool IsNeedsCleaning => Plain && Status == RepoStatus.NeedsCleaning && !NotYours && OlderThan is null && IsTicked;
    public bool IsExcluded => Plain && Status == RepoStatus.NeedsCleaning && !NotYours && OlderThan is null && !IsTicked;
    // As on the Mac, these come before clean and uncommitted changes.
    public bool IsNotYours => Plain && Inspection is not null && Error is null && NotYours;
    public bool IsOlderCopy => Plain && Inspection is not null && Error is null && !NotYours && OlderThan is not null;
    public bool IsProblem => Status == RepoStatus.Problem;

    /// Uncommitted changes and an unreadable repository are both a problem, but the Mac draws them differently.
    public bool IsDirty => Plain && Status == RepoStatus.Problem && Error is null && !NotYours && OlderThan is null;
    public bool IsStopped => !IsWorking && (PushFailed || (RemoteGap is null && Unreadable));

    /// The sidebar's Needs Cleaning filter.
    public bool WantsCleaning => Plain && Inspection is { IsClean: false } && !NotYours && OlderThan is null;

    public string StatusText => Working ?? (PushFailed ? _pushCode switch
    {
        "tooLarge" => "A file is too large for GitHub",
        "protected" => "Branch protection blocked the push",
        "auth" => "Git couldn't sign in to GitHub",
        _ => "Push failed",
    } : RemoteGap switch
    {
        "behind" => "The remote has newer commits",
        "rewritten" => "Already cleaned from another copy",
        "diverged" => "Changed here and on the remote",
        _ => Outcome ?? (IsNotYours ? "Not yours" : IsOlderCopy ? "Older copy" : IsExcluded ? "Not in the next run" : ReadStatusText),
    });

    string ReadStatusText => Status switch
    {
        RepoStatus.Checking => "Checking history",
        RepoStatus.Clean => "Already clean",
        RepoStatus.NeedsCleaning => "Ready to clean",
        _ => Error is not null ? "Stopped" : "Uncommitted changes",
    };

    public string StatusDetail => Working is not null ? "Keep RepoZest open until this finishes." : PushFailed ? _pushCode switch
    {
        "tooLarge" => "GitHub rejects files over 100 MB. Strip files over 95 MB from the history, then push again.",
        "protected" => "Allow force pushes for this repository on GitHub, push again, then turn protection back on.",
        "auth" => "Run gh auth login in Terminal or add an SSH key, then push again.",
        _ => _pushMessage!,
    } : RemoteGap switch
    {
        "behind" => "Update from the remote to bring this copy up to date, then clean. Nothing here is lost.",
        "rewritten" => "The remote has the same files with cleaned history, so this copy is out of date. Use the remote's version instead of cleaning again.",
        "diverged" => "A branch has commits both here and on the remote. Combine with the remote to keep both, then clean again.",
        _ => Outcome is not null ? OutcomeDetail
            : IsNotYours ? "The remote doesn't accept pushes from you, so this is someone else's project. RepoZest never rewrites or pushes it."
            : IsOlderCopy ? $"Another copy in your list, {OlderThan}, is up to date with the same remote. Clean that one instead."
            : ReadStatusDetail,
    };

    string OutcomeDetail => !HasRemote ? "There's no origin remote, so nothing was pushed."
        : Outcome == "Pushed as is" ? "Pushed from this PC. This was not a verified clean."
        : Outcome == "Left as is, not pushed" ? "Nothing was cleaned or pushed."
        : Skipped ? "The clean history is only on this PC. Push it when you're ready."
        : "The clean history is on the remote.";

    string ReadStatusDetail => Status switch
    {
        RepoStatus.Checking => "Reading commits and trailers.",
        RepoStatus.Clean => "Every commit from you or your AI tools is yours, and no AI co-author trailers or Finder .DS_Store files remain.",
        RepoStatus.NeedsCleaning => Summary,
        _ => Error ?? "Choose what happens to them below.\n" + Summary,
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
