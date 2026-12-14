using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

/// One line of the Authors card, with the Mac's role pills.
public sealed record AuthorRow(string Line, string Commits, bool IsYou, bool IsAlias, bool IsAi, bool IsKept, bool IsLikely, string Email = "")
{
    /// Only another person can be claimed.
    public bool CanClaim => IsKept || IsLikely;
}

/// How to Clean, Authors, Undo, and extra worktrees for the selected repository.
public sealed partial class MainViewModel
{
    public const int AuthorLimit = 40;

    [ObservableProperty] IReadOnlyList<AuthorRow> _authors = [];
    [ObservableProperty] string _moreAuthors = "";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(IsRewrite), nameof(IsMailmap), nameof(MethodExplanation))] string _cleanMethod = "rewrite";
    [ObservableProperty] bool _includeTags = true;
    [ObservableProperty, NotifyPropertyChangedFor(nameof(BranchesLabel), nameof(HasBranchChoice))] IReadOnlyList<string>? _branches;
    [ObservableProperty, NotifyPropertyChangedFor(nameof(CanUndo), nameof(UndoExplanation))] DateTimeOffset? _undoPoint;
    public bool ShowWorktrees => SelectedRepo?.HasExtraWorktrees == true;

    public bool IsRewrite => CleanMethod == "rewrite";
    public bool IsMailmap => CleanMethod == "mailmap";

    public string MethodExplanation => IsRewrite
        ? "Rewrites history and force-pushes. Removes AI co-author lines and footers, and anyone with a clone has to clone again."
        : "Adds a .mailmap file that credits your other addresses and AI identities to you, then pushes normally. Nothing anyone has cloned changes. git log, shortlog, and blame show the corrected names; GitHub's web pages ignore .mailmap, and AI co-author lines stay.";

    public string BranchesLabel => Branches is null ? "All branches" : Branches.Count == 1 ? Branches[0] : $"{Branches.Count} branches";
    public bool HasBranchChoice => Branches is not null;

    public bool CanUndo => IsIdle && UndoPoint is not null;

    /// False until `inspect` answers: until then the How to Clean card holds defaults, and saving would overwrite the real choice.
    bool _detailsLoaded;
    public bool CanChooseMethod => IsIdle && _detailsLoaded;

    void SetDetailsLoaded(bool loaded)
    {
        _detailsLoaded = loaded;
        OnPropertyChanged(nameof(CanChooseMethod));
    }

    public bool IsDirtySelected => SelectedRepo is { PushOnly: false, PushFailed: false, Inspection: { Dirty: true, IsClean: false } };
    public bool IsDirtySkip => SelectedRepo?.DirtyAction == "skip";
    public bool IsDirtyStash => SelectedRepo?.DirtyAction == "stash";
    public bool IsDirtyAsIs => SelectedRepo?.DirtyAction == "asIs";
    public bool IsDirtyCommit => SelectedRepo?.DirtyAction == "commit";

    public bool ShowPushAgain => SelectedRepo?.CanPushAgain == true;
    public bool ShowSignInHelp => SelectedRepo?.PushSignIn == true;
    public bool ShowStripLarge => SelectedRepo?.PushTooLarge == true;

    void RaiseDirtyState()
    {
        OnPropertyChanged(nameof(IsSelectedIncluded));
        OnPropertyChanged(nameof(CanIncludeSelected));
        OnPropertyChanged(nameof(ShowPushAgain));
        OnPropertyChanged(nameof(ShowSignInHelp));
        OnPropertyChanged(nameof(ShowStripLarge));
        OnPropertyChanged(nameof(IsDirtySelected));
        OnPropertyChanged(nameof(IsDirtySkip));
        OnPropertyChanged(nameof(IsDirtyStash));
        OnPropertyChanged(nameof(IsDirtyAsIs));
        OnPropertyChanged(nameof(IsDirtyCommit));
    }

    public async Task SetDirtyActionAsync(string action)
    {
        var repo = SelectedRepo;
        if (repo is null || IsBusy || repo.DirtyAction == action) return;
        if (await Run("Saving your choice", async ct => await Client.SetDirtyActionAsync(repo.Path, action, ct)))
            repo.DirtyAction = action;
        RaiseDirtyState();
        RaiseCounts();
    }

    public string UndoExplanation => UndoPoint is { } point
        ? $"Undo puts every branch and tag back as they were before the clean on {point.ToLocalTime():g}. It's kept for 7 days."
        : "After a clean, Undo is available here for 7 days.";

    void ClearDetails()
    {
        SetDetailsLoaded(false);
        Authors = [];
        MoreAuthors = "";
        CleanMethod = "rewrite";
        IncludeTags = true;
        Branches = null;
        UndoPoint = null;
        ClearSafety();
        ClearMore();
    }

    static AuthorRow Row(AuthorInfo a)
    {
        var likely = a.LikelyYou;
        return new AuthorRow(a.Line, a.Commits == 1 ? "1 commit" : $"{a.Commits} commits",
            !likely && a.Role == "you", !likely && a.Role == "alias", !likely && a.Role == "ai", !likely && a.Role == "kept", likely, a.Email);
    }

    /// Reads what only `inspect` returns. Quiet: it never marks the app busy, and a failure shows in the usual place.
    public async Task LoadDetailsAsync()
    {
        var repo = SelectedRepo;
        if (repo is null || _client is null) { ClearDetails(); return; }
        try
        {
            var result = await _client.InspectAsync(repo.Path);
            if (!ReferenceEquals(repo, SelectedRepo)) return; // a late answer for the previous selection
            // Set-aside changes that couldn't come back, or that now have.
            if (result.Error is not null || repo.Inspection is not null)
            {
                repo.SetError(result.Error);
                RefreshVisible();
            }
            var authors = result.Inspection.Analysis.Authors;
            Authors = authors.Take(AuthorLimit).Select(Row).ToList();
            MoreAuthors = authors.Count > AuthorLimit ? $"and {authors.Count - AuthorLimit} more" : "";
            CleanMethod = repo.Method = result.Choices?.Method ?? "rewrite";
            IncludeTags = result.Choices?.Scope?.Tags ?? true;
            Branches = result.Choices?.Scope?.Branches;
            UndoPoint = result.UndoPoint;
            SetDetailsLoaded(true);
            await LoadSafetyAsync(repo);
            await LoadMoreAsync(repo, result.Choices?.Profile);
        }
        catch (EngineException e)
        {
            ClearDetails();
            ErrorMessage = e.Message;
            // A damaged repository can't be inspected, but its backups must stay within reach.
            try { await LoadSafetyAsync(repo); }
            catch (EngineException) { }
        }
    }

    /// Saves the How to Clean choice; `allBranches` forgets a branch selection made on the Mac.
    public async Task SetMethodAsync(string method, bool tags, bool allBranches = false)
    {
        var repo = SelectedRepo;
        if (repo is null || !CanChooseMethod) return;
        var branches = allBranches ? null : Branches;
        if (method == CleanMethod && tags == IncludeTags && ReferenceEquals(branches, Branches)) return;
        if (await Run("Saving how to clean", async ct => await Client.RepoSetAsync(repo.Path, method, new RepoScope(branches, tags), ct)))
            repo.Method = method;
        await LoadDetailsAsync();
    }

    public async Task<WorktreesResult?> ListWorktreesAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return null;
        WorktreesResult? found = null;
        return await Run("Looking for extra worktrees", async ct => found = await Client.WorktreesAsync(repo.Path, remove: false, ct), repo) ? found : null;
    }

    public async Task RemoveWorktreesAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return;
        WorktreesResult? done = null;
        if (!await Run("Removing extra worktrees", async ct => done = await Client.WorktreesAsync(repo.Path, remove: true, ct), repo, StopMode.None))
            return;
        var kept = done!.Worktrees;
        repo.HasExtraWorktrees = kept.Count > 0;
        if (kept.Count > 0)
            ErrorMessage = "These stay, so the backup will still be refused until you deal with them:\n"
                + string.Join("\n", kept.Select(w => $"{w.Path.Replace('/', '\\')}: {w.Keep}"));
    }
}
