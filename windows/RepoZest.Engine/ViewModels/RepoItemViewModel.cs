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
    public string Name => PathText.NameOf(Path);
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

    public string StatusText => Status switch
    {
        RepoStatus.Checking => "Checking",
        RepoStatus.Clean => "Clean",
        RepoStatus.NeedsCleaning => "Needs cleaning",
        _ => Inspection is null ? "Unavailable" : "Uncommitted changes",
    };

    public string StatusDetail => Status switch
    {
        RepoStatus.Checking => "RepoZest has not checked this repository yet.",
        RepoStatus.Clean => "Nothing left to clean. Every commit is already credited the way it should be.",
        RepoStatus.NeedsCleaning =>
            $"{Plural(Inspection!.Analysis.ToClaim, "commit")} to credit to you and {Plural(Inspection.AiLines, "AI line")} to remove.",
        _ => Inspection is null
            ? Error ?? "This repository is not available."
            : "Tracked files have uncommitted changes. Commit or stash them, then check again.",
    };

    public string AccessibleName => $"{Name}, {StatusText}";

    public string Remote => string.IsNullOrEmpty(Inspection?.Origin) ? "No remote" : Inspection.Origin;
    public bool HasRemote => !string.IsNullOrEmpty(Inspection?.Origin);

    public string StatAiLines => Inspection is null ? "-" : Inspection.AiLines.ToString();
    public string StatToClaim => Inspection is null ? "-" : Inspection.Analysis.ToClaim.ToString();
    public string StatKept => Inspection is null ? "-" : Inspection.KeptContributors.ToString();
    public string StatLastBackup => Inspection is null ? "-" : Inspection.LatestBackup ?? "None yet";

    public bool CanClean => Inspection is { IsClean: false };
    public bool CanPush => Inspection is not null && HasRemote;

    static string Plural(int n, string noun) => n == 1 ? $"1 {noun}" : $"{n} {noun}s";
}
