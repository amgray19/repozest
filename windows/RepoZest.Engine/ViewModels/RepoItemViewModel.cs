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
        if (inspection?.IsClean == true) _needsCombine = false;
        OnPropertyChanged(string.Empty); // every property
    }

    public RepoStatus Status =>
        Inspection is null ? (Error is null ? RepoStatus.Checking : RepoStatus.Problem)
        : Inspection.IsClean ? RepoStatus.Clean
        : Inspection.Dirty ? RepoStatus.Problem
        : RepoStatus.NeedsCleaning;

    public bool IsChecking => Status == RepoStatus.Checking;
    public bool IsClean => Status == RepoStatus.Clean;
    public bool IsNeedsCleaning => Status == RepoStatus.NeedsCleaning;
    public bool IsProblem => Status == RepoStatus.Problem;

    /// Uncommitted changes and an unreadable repository are both a problem, but the Mac draws them differently.
    public bool IsDirty => Status == RepoStatus.Problem && Inspection is not null;
    public bool IsStopped => Status == RepoStatus.Problem && Inspection is null;

    public string StatusText => Status switch
    {
        RepoStatus.Checking => "Checking history",
        RepoStatus.Clean => "Already clean",
        RepoStatus.NeedsCleaning => "Ready to clean",
        _ => Inspection is null ? "Stopped" : "Uncommitted changes",
    };

    public string StatusDetail => Status switch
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

    /// The engine names a backup by its time; anything it can't be read from is shown as it is.
    public string StatLastBackup => Inspection?.LatestBackup ?? "None";

    public string CaptionAiLines => Inspection is null ? "" : Inspection.Analysis.Footers > 0
        ? $"{Inspection.Analysis.Trailers} co-author, {Plural(Inspection.Analysis.Footers, "footer line")} to remove"
        : $"{Plural(Inspection.Analysis.Trailers, "co-author line")} to remove";
    public string CaptionToClaim => Inspection is null ? "" : Inspection.Analysis.Commits == 1 ? "of 1 commit" : $"of {Inspection.Analysis.Commits} commits become yours";
    public string CaptionKept => Inspection is null ? "" : Inspection.KeptContributors == 1 ? "1 other person keeps their credit" : $"{Inspection.KeptContributors} other people keep their credit";
    public string CaptionBackup => Inspection?.LatestBackup is null ? "made before each rewrite" : "";

    /// "Force-push as is" cleans nothing, so only Clean and Push applies to it.
    public bool CanClean => Inspection is { } i && (i.Dirty ? DirtyAction is "stash" or "commit" : !i.IsClean);
    public bool CanPush => Inspection is { } i && HasRemote && (!i.Dirty || DirtyAction != "skip");

    static string Plural(int n, string noun) => n == 1 ? $"1 {noun}" : $"{n} {noun}s";
}
