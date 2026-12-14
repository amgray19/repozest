using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

/// GitHub: the account, what GitHub says about a remote, adding repositories, text cleanup, and branch protection.
public sealed partial class MainViewModel
{
    [ObservableProperty, NotifyPropertyChangedFor(nameof(GitHubSignedIn), nameof(GitHubNote), nameof(ShowLiftProtection))]
    GitHubAccount _gitHubAccount = new(false, null, null, false);

    readonly Dictionary<string, GitHubInfo> _gitHubInfo = new(StringComparer.OrdinalIgnoreCase);

    public bool GitHubSignedIn => GitHubAccount.SignedIn;
    GitHubInfo? SelectedInfo => SelectedRepo is { } r && _gitHubInfo.TryGetValue(r.Path, out var info) ? info : null;
    public bool OnGitHub => SelectedRepo?.Inspection?.Origin.Contains("github.com", StringComparison.OrdinalIgnoreCase) == true;
    public bool ShowGitHubText => OnGitHub && SelectedInfo is not null;
    public bool ShowLiftProtection => GitHubSignedIn && SelectedRepo?.PushProtected == true && SelectedInfo?.Admin == true;

    public string GitHubNote => SelectedInfo is { } info ? Facts(info)
        : GitHubSignedIn ? "GitHub didn't return details for this repository."
        : "Sign in to GitHub in Settings to see forks and visibility, clean pull request descriptions, and push through branch protection.";

    static string Facts(GitHubInfo info)
    {
        var facts = new List<string> { info.Private ? "Private" : "Public" };
        if (info.Forks > 0) facts.Add(info.Forks == 1 ? "1 fork" : $"{info.Forks} forks");
        if (info.Parent is { } parent) facts.Add($"Fork of {parent}");
        return $"{info.FullName} · {string.Join(" · ", facts)}";
    }

    [ObservableProperty] string _graphText = "";
    string _graphPath = "";

    public static string DescribeGraph(GraphNote n)
    {
        if (n.Fork) return "Commits in a fork count toward your contribution graph only after they're merged into the original repository.";
        if (n.Yours <= 0) return "";
        var commits = n.Yours == 1 ? "1 commit" : $"{n.Yours} commits";
        if (n.Verified == true) return $"{commits} on {n.Branch} will count toward your contribution graph.";
        return n.Known
            ? $"{n.Email} isn't a verified address on your GitHub account, so {commits} on {n.Branch} won't show on your contribution graph. Add it in GitHub's email settings."
            : $"{commits} on {n.Branch} will be yours. {(n.Yours == 1 ? "It counts" : "They count")} toward your contribution graph if {n.Email} is a verified address on your GitHub account.";
    }

    async void LoadGraph()
    {
        var path = ShowGitHubText ? SelectedRepo!.Path : "";
        if (path == _graphPath) return;
        _graphPath = path;
        GraphText = "";
        if (path.Length == 0 || _client is null) return;
        try
        {
            var note = await _client.GitHubGraphAsync(path);
            if (_graphPath == path) GraphText = DescribeGraph(note);
        }
        catch (EngineException) { }
    }

    public async Task<string?> MeasureBackupsAsync()
    {
        if (_client is null) return null;
        try
        {
            var use = (await _client.BackupUsageAsync()).Repos;
            return use.Count == 0 ? "No backups yet." : string.Join("\n", use.OrderByDescending(u => u.Bytes)
                .Select(u => $"{u.Name}: {u.Count} {(u.Count == 1 ? "backup" : "backups")}, {Size(u.Bytes)}")) + $"\nTotal: {Size(use.Sum(u => u.Bytes))}";
        }
        catch (EngineException e)
        {
            AppendLog($"ERROR: {Masked(e.Message)}\n");
            return e.Message;
        }
    }

    public void ShowGitHub()
    {
        LoadGraph();
        foreach (var name in new[] { nameof(OnGitHub), nameof(ShowGitHubText), nameof(ShowLiftProtection), nameof(GitHubNote), nameof(ShowUpdateFromRemote), nameof(ShowUseRemote), nameof(SelectedAutoClean), nameof(CanSchedule), nameof(ShowCopyStatus), nameof(ShowVerification), nameof(VerifiedOk), nameof(VerificationTitle), nameof(VerificationText) }) OnPropertyChanged(name);
    }

    /// The account and repository facts. Quiet on failure: offline must not raise an error at launch.
    public async Task LoadGitHubAsync()
    {
        if (_client is null) return;
        try
        {
            GitHubAccount = await _client.GitHubStatusAsync();
            await LoadGitHubInfoAsync();
        }
        catch (EngineException) { }
        ShowGitHub();
    }

    async Task LoadGitHubInfoAsync()
    {
        _gitHubInfo.Clear();
        if (!GitHubSignedIn) return;
        var paths = Repos.Where(r => r.Inspection?.Origin.Contains("github.com", StringComparison.OrdinalIgnoreCase) == true).Select(r => r.Path).ToList();
        if (paths.Count == 0) return;
        foreach (var info in (await Client.GitHubInfoAsync(paths)).Repos) _gitHubInfo[info.Path] = info;
    }

    /// Protection an interrupted push left off goes back on; returns what to tell the user.
    public async Task<IReadOnlyList<string>> RestoreProtectionAsync()
    {
        if (_client is null) return [];
        try { return (await _client.GitHubRestoreProtectionAsync()).Warnings; }
        catch (EngineException) { return []; }
    }

    public async Task<bool> SignInAsync(string token)
    {
        if (!await Run("Signing in to GitHub", async ct => GitHubAccount = await Client.GitHubSignInAsync(token, ct))) return false;
        await LoadGitHubAsync();
        return true;
    }

    public Task<DeviceSignIn> StartDeviceSignInAsync(CancellationToken ct) => Client.GitHubDeviceStartAsync(ct);

    /// Waits for the code to be approved in the browser.
    public async Task FinishDeviceSignInAsync(CancellationToken ct)
    {
        GitHubAccount = await Client.GitHubDeviceWaitAsync(ct);
        await LoadGitHubAsync();
    }

    public async Task SignOutAsync()
    {
        if (await Run("Signing out", async ct => GitHubAccount = await Client.GitHubSignOutAsync(ct)))
        {
            _gitHubInfo.Clear();
            ShowGitHub();
        }
    }

    public async Task<IReadOnlyList<GitHubListed>?> ListGitHubAsync()
    {
        IReadOnlyList<GitHubListed>? repos = null;
        return await Run("Reading your GitHub repositories", async ct => repos = (await Client.GitHubReposAsync(ct)).Repos) ? repos : null;
    }

    public async Task<IReadOnlyList<LocalCopy>> FindLocalCopiesAsync()
    {
        try { return (await Client.GitHubLocalAsync()).Repos; }
        catch (EngineException) { return []; } // without them, everything chosen is cloned
    }

    /// Adds the copies already on this PC and clones the rest; returns the folders that were cloned.
    public async Task<IReadOnlyList<string>> CloneAsync(IReadOnlyList<string> names, string? folder, IReadOnlyList<string>? existing = null, bool recycle = false)
    {
        IReadOnlyList<string> cloned = [];
        await Run("Adding from GitHub", async ct =>
        {
            if (existing is { Count: > 0 }) await Client.AddAsync(existing, ct);
            var failed = new List<string>();
            if (names.Count > 0 && folder is not null)
            {
                var had = Repos.Select(r => PathText.Key(r.Path)).Concat((existing ?? []).Select(PathText.Key)).ToHashSet();
                CloneResult result;
                try { result = await Client.GitHubCloneAsync(names, folder, ct); }
                catch (OperationCanceledException)
                {
                    // The engine listed the copies finished before the stop: show them, and mark them like the rest.
                    var entries = (await Client.ListAsync(CancellationToken.None)).Repos;
                    cloned = entries.Select(e => e.Path).Where(p => !had.Contains(PathText.Key(p)) && ClonedHere(p, folder, names)).ToList();
                    if (recycle) MarkRecycle(cloned);
                    ApplyList(entries);
                    throw;
                }
                cloned = result.Paths;
                // Only copies RepoZest just made are ever recycled. Marked at once: the checks after adding take a while.
                if (recycle) MarkRecycle(cloned);
                failed.AddRange(result.Failed);
            }
            ApplyList((await Client.ListAsync(ct)).Repos);
            if (failed.Count > 0)
                throw new EngineException($"Couldn't clone {string.Join(", ", failed)}. The console has the details. For a private repository, check that you're signed in to GitHub.");
        });
        RefreshVisible();
        // Even after a failed clone, the ones that worked are in the list.
        await CheckNewAsync();
        await HookNewAsync();
        return cloned;
    }

    /// `path` is the folder a clone of one of `names` ("owner/name") goes to under `folder`.
    static bool ClonedHere(string path, string folder, IReadOnlyList<string> names) =>
        names.Any(n => PathText.Key(path) == PathText.Key($"{folder.TrimEnd('/', '\\')}/{n[(n.LastIndexOf('/') + 1)..]}"));

    // MARK: clones to recycle once their clean history is pushed

    readonly HashSet<string> _recycle = new(StringComparer.OrdinalIgnoreCase);

    public IReadOnlyCollection<string> RecycleAfterPush => _recycle;

    /// The Safety card's switch, shown for a clone that is marked.
    public bool ShowRecycle => SelectedRepo is { } r && _recycle.Contains(r.Path);

    public void SetRecycleSelected(bool on)
    {
        if (!on && SelectedRepo is { } r) DropRecycle(r.Path);
    }

    void DropRecycle(string path)
    {
        _pushed.Remove(path);
        if (_recycle.Remove(path)) RaiseRecycle();
    }

    /// The window saves the marks whenever RecycleAfterPush is raised.
    void RaiseRecycle()
    {
        OnPropertyChanged(nameof(RecycleAfterPush));
        OnPropertyChanged(nameof(ShowRecycle));
    }

    public void SetRecycle(IEnumerable<string> paths)
    {
        _recycle.Clear();
        _recycle.UnionWith(paths);
        OnPropertyChanged(nameof(ShowRecycle));
    }

    public void MarkRecycle(IEnumerable<string> paths)
    {
        _recycle.UnionWith(paths);
        RaiseRecycle();
    }

    /// Marked clones whose verified clean was just pushed, as the Mac requires.
    public IReadOnlyList<string> ReadyToRecycle() =>
        Repos.Where(r => _recycle.Contains(r.Path) && _pushed.Contains(r.Path) && r.Outcome == "Pushed"
                && r.Verified is { Trailers: 0, ToClaim: 0, Footers: 0 } && r.Inspection is { Dirty: false, IsClean: true } && !r.PushFailed)
            .Select(r => r.Path).ToList();

    readonly HashSet<string> _pushed = new(StringComparer.OrdinalIgnoreCase);

    /// One try per push; the engine must find nothing that is only in the folder. `send` moves it to the Recycle Bin.
    public async Task RecycleReadyAsync(Func<string, bool> send)
    {
        foreach (var path in ReadyToRecycle())
        {
            if (IsBusy) return;
            _pushed.Remove(path);
            var (name, error, reason) = (PathText.NameOf(path), ErrorMessage, (string?)null);
            var asked = await Run("Checking before recycling", async ct => reason = (await Client.RecycleCheckAsync(path, ct)).Reason);
            RestoreError(error); // the run's own message stays
            if (!asked) continue;
            if (reason is not null) AppendLog($"{name}: the local copy was kept, because {reason}.\n");
            else if (!send(path)) AppendLog($"{name}: couldn't move the local copy to the Recycle Bin.\n");
            else
            {
                AppendLog($"{name}: cleaned and pushed, so the local copy was moved to the Recycle Bin.\n");
                await RecycledAsync(path);
                RestoreError(error);
            }
        }
    }

    public async Task RecycledAsync(string path)
    {
        DropRecycle(path);
        await Run("Updating the list", async ct =>
        {
            KeepOnly((await Client.RemoveAsync([path], ct)).Paths);
        });
        RefreshVisible();
    }

    public async Task<GitHubTexts?> ReadGitHubTextAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return null;
        GitHubTexts? texts = null;
        return await Run("Reading your text on GitHub", async ct => texts = await Client.GitHubTextsAsync(repo.Path, ct)) ? texts : null;
    }

    public Task<bool> CleanGitHubTextAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        return repo is null ? Task.FromResult(false)
            : Run("Cleaning text on GitHub", async ct => await Client.GitHubCleanTextsAsync(repo.Path, ct), repo, StopMode.None);
    }

    // MARK: not yours, older copies, and verification

    /// Asked one repository at a time, so anything you do goes between the questions. Quiet when offline.
    public async Task CheckRemotesAsync()
    {
        if (_client is null) return;
        foreach (var repo in Repos.Where(r => r.HasRemote).ToList())
        {
            try
            {
                var check = await _client.CheckAccessAsync(repo.Path);
                // A probe that can't decide never clears a known Not Yours.
                if (check.Known) repo.NotYours = check.NotYours;
            }
            catch (EngineException) { }   // this one can't be asked now; the rest still are
        }
        try
        {
            var older = (await _client.CheckCopiesAsync()).Older;
            foreach (var repo in Repos) repo.OlderThan = older.GetValueOrDefault(repo.Path);
        }
        catch (EngineException) { }
        RaiseSelectionState();
        RefreshVisible();
    }

    public bool ShowVerification => SelectedRepo?.Verified is not null;
    public bool VerifiedOk => SelectedRepo?.Verified is { Trailers: 0, ToClaim: 0, Footers: 0 };
    public string VerificationTitle => VerifiedOk ? "Verified Clean" : "Verification Failed";

    public string VerificationText
    {
        get
        {
            if (SelectedRepo?.Verified is not { } v) return "";
            static string Line(bool ok, string text) => (ok ? "✓  " : "✗  ") + text;
            var mine = v.ToClaim == 0 ? "Sole author of your commits" : v.ToClaim == 1 ? "1 commit is still not yours" : $"{v.ToClaim} commits are still not yours";
            return string.Join("\n",
                Line(v.Trailers == 0, $"{v.Trailers} Co-Authored-By trailers remain from AI tools or you"),
                Line(v.Footers == 0, $"{v.Footers} \"Generated with\" footer lines remain"),
                Line(v.ToClaim == 0, mine),
                Line(true, $"Other people whose credit is kept: {v.Authors.Count(a => a.Role == "kept")}"));
        }
    }

    // MARK: the remote is ahead

    public bool ShowUpdateFromRemote => SelectedRepo?.RemoteGap == "behind";
    public bool ShowCopyStatus => SelectedRepo?.NeedsYou == true;
    public bool ShowUseRemote => SelectedRepo?.RemoteGap == "rewritten";

    public Task<bool> TakeRemoteAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        return repo is null ? Task.FromResult(false) : Run("Updating from the remote", async ct =>
        {
            var result = await Client.TakeRemoteAsync(repo.Path, ct);
            repo.ForgetLastResult();
            repo.SavedInclude = null;
            repo.Update(result.Inspection, null);
        }, repo, StopMode.None);
    }

    /// The web page of the selected repository's GitHub remote, or null.
    public Uri? RemoteUrl => WebUrl(SelectedRepo?.Inspection?.Origin);

    public static Uri? WebUrl(string? origin)
    {
        var match = System.Text.RegularExpressions.Regex.Match(origin ?? "", @"^(?:https://(?:[^@/]+@)?|git@|ssh://git@)github\.com[:/]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?$");
        return match.Success ? new Uri($"https://github.com/{match.Groups[1].Value}/{match.Groups[2].Value}") : null;
    }

    // MARK: cleaning on a schedule

    public bool SelectedAutoClean => SelectedRepo?.AutoClean ?? _autoCleanAll;
    bool _autoCleanAll;

    /// Set by the window: whether "Check the list again" is on, without which nothing runs the schedule.
    [ObservableProperty, NotifyPropertyChangedFor(nameof(ScheduleNote), nameof(CanSchedule))] bool _recheckOn;

    /// As on the Mac: off while busy, for someone else's project, and while there is no schedule to turn on.
    public bool CanSchedule => IsIdle && SelectedRepo is { NotYours: false } && (RecheckOn || SelectedAutoClean);

    public string ScheduleNote => "When RepoZest rechecks your list, it cleans the commits you haven't pushed yet, here on this PC. Your next push is a normal push. Nothing already on GitHub changes, and nothing is pushed for you."
        + (RecheckOn ? "" : " Needs Check the list again turned on in Settings > General.");

    public async Task SetAutoCleanAsync(bool on)
    {
        var repo = SelectedRepo;
        if (repo is null || IsBusy || on == SelectedAutoClean) return;
        if (await Run("Saving", async ct => await Client.SetAutoCleanAsync(repo.Path, on, ct))) repo.AutoClean = on;
        OnPropertyChanged(nameof(SelectedAutoClean));
        OnPropertyChanged(nameof(CanSchedule));
    }

    public async Task<bool> SetAutoCleanAllAsync(bool on)
    {
        var saved = await Run("Saving", async ct => await Client.AutoCleanAllAsync(on, ct));
        if (saved) _autoCleanAll = on;
        OnPropertyChanged(nameof(SelectedAutoClean));
        return saved;
    }

    /// The scheduled run: commits not yet pushed, on this PC only. Returns what to announce, or null.
    public async Task<string?> AutoCleanAsync()
    {
        if (_client is null || IsBusy || !(_autoCleanAll || Repos.Any(r => r.AutoClean == true))) return null;
        AutoCleanResult? result = null;
        await Run("Cleaning new commits", async ct =>
        {
            result = await Client.AutoCleanAsync(ct);
            if (result.Cleaned.Count > 0) ApplyList((await Client.ListAsync(ct)).Repos);
        }, stop: StopMode.None);
        RefreshVisible();
        if (result is null) return null;
        var parts = new List<string>();
        if (result.Cleaned.Count > 0) parts.Add($"Cleaned on this PC, not pushed: {string.Join(", ", result.Cleaned.Select(c => $"{PathText.NameOf(c.Path)} ({c.Commits})"))}.");
        if (result.Failed.Count > 0) parts.Add($"Couldn't clean: {string.Join(", ", result.Failed.Select(PathText.NameOf))}. See the console.");
        return parts.Count == 0 ? null : string.Join(" ", parts);
    }

    // MARK: several at once

    public bool HasFailedPushes => Repos.Any(r => r.PushFailed);
    public bool ShowFailedBanner => HasFailedPushes && IsIdle;
    public string FailedTitle => FailedRepos() is { Count: var n } && n == 1 ? "1 Failed Push" : $"{FailedRepos().Count} Failed Pushes";
    public string FailedNames => string.Join(", ", FailedRepos().Select(r => r.Name));
    public IReadOnlyList<RepoItemViewModel> FailedRepos() => Repos.Where(r => r.PushFailed).ToList();

    /// "Keep it clean as you commit" for every repository; `on` changes the setting, without it new arrivals get their hook.
    public Task<bool> ApplyHooksAsync(bool? on = null) => Run("Installing commit hooks", async ct =>
    {
        var failed = (await Client.ApplyHooksAsync(on, ct)).Failed;
        if (failed.Count > 0) ErrorMessage = $"The commit hook couldn't be changed in {string.Join(", ", failed.Select(PathText.NameOf))}. See the console.";
    });

    /// New arrivals get the commit hook if the every-repository setting says so; an error already shown stays.
    async Task HookNewAsync()
    {
        var error = ErrorMessage;
        await ApplyHooksAsync();
        ErrorMessage ??= error;
    }

    // MARK: include and the run plan

    /// Saved at once, so the choice survives a restart.
    public async Task SetIncludedAsync(RepoItemViewModel repo, bool on)
    {
        if (IsBusy || _client is null) return;
        repo.SetIncluded(on);
        RaiseSelectionState();
        RaiseCounts();
        try { await _client.SetIncludeAsync(repo.Path, on); }
        catch (EngineException e) { ErrorMessage = e.Message; }
    }

    public async Task<RunPlan?> PlanRunAsync(IReadOnlyList<RepoItemViewModel> targets, bool pushOnly)
    {
        RunPlan? plan = null;
        return await Run("Preparing the run", async ct => plan = await Client.RunPlanAsync(targets.Select(r => r.Path).ToList(), pushOnly, ct)) ? plan : null;
    }

    /// The Mac's RunConfirmSheet wording, from the engine's summary.
    public static string PlanIntro(RunPlan plan)
    {
        const string end = "Nothing asks again until the run ends.";
        var safety = plan.BackupsEnabled ? "a backup and a 7-day undo point" : "a 7-day undo point";
        return plan.Summary switch
        {
            "noPush" => end,
            "rewrite" => $"Each one gets a safety copy before it changes ({safety}). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends.",
            "mailmapOnly" => "Each one gets a .mailmap file that credits your addresses, committed and pushed normally. History isn't rewritten, so there is no backup or undo point, and nothing is force-pushed. " + end,
            "plainPushOnly" => "Each one is pushed normally. Nothing is force-pushed, and nothing asks again until the run ends.",
            _ => string.Join(" ", new[]
            {
                plan.SafetyCopies > 0 ? $"Repositories whose history changes get a safety copy first ({safety})." : null,
                plan.ForcePushes > 0 ? "Force-pushing replaces branches and tags on the remote." : null,
                plan.ForcePushes > 0 && plan.Jobs.Any(j => !j.Mailmap && j.Job is "push" or "asIs") ? "A push on its own takes no safety copy." : null,
                plan.MailmapCleans + plan.PlainPushes > 0 ? "Repositories set to add a .mailmap are pushed normally, with no backup, undo point, or force-push." : null,
                end,
            }.Where(t => t is not null)),
        };
    }

    public static string PlanPushLabel(RunPlan plan) =>
        plan.ForcePushes + plan.PlainPushes == 0 ? "Start"
        : plan.ForcePushes > 0 ? plan.Cleans ? "Clean and Force-Push" : "Force-Push"
        : plan.Cleans ? "Clean and Push" : "Push";

    public static string DescribeJob(string job) => job switch
    {
        "commitClean" => "Commit changes, then clean",
        "asIs" => "Push as is",
        "push" => "Push only",
        _ => "Clean",
    };

    /// "Public · 2 forks · 1 other contributor": who else might hold a copy, or empty. Shown before a force-push.
    public string CloneWarning(RepoItemViewModel r)
    {
        var w = new List<string>();
        if (_gitHubInfo.TryGetValue(r.Path, out var i))
        {
            if (!i.Private) w.Add("Public");
            if (i.Forks > 0) w.Add(i.Forks == 1 ? "1 fork" : $"{i.Forks} forks");
            if (i.Parent is { } parent) w.Add($"Fork of {parent}");
        }
        var kept = r.Inspection?.KeptContributors ?? 0;
        if (kept > 0) w.Add(kept == 1 ? "1 other contributor" : $"{kept} other contributors");
        return string.Join(" · ", w);
    }

    /// Run without asking: Auto-Push is on and no repository is one others may hold copies of. A .mailmap push
    /// changes nothing anyone has cloned.
    public bool NeedsNoQuestion(IReadOnlyList<RepoItemViewModel> targets) => targets.Count > 0
        && targets.All(r => r.HasRemote && r.Inspection is not null && (r.UsesMailmap && !r.PushesAsIs || !OthersMayHaveCopies(r)));

    /// A GitHub repository whose forks haven't been read (signed out, offline, or just added) may have some.
    bool OthersMayHaveCopies(RepoItemViewModel r) =>
        r.Inspection!.KeptContributors > 0
        || (_gitHubInfo.TryGetValue(r.Path, out var g) ? g.Forks > 0 || g.Parent is not null
            : r.Inspection.Origin.Contains("github.com", StringComparison.OrdinalIgnoreCase));

    public Task<bool> PushThroughProtectionAsync(RepoItemViewModel? target = null) =>
        Publish("Pushing through branch protection:", (repo, ct) => Client.GitHubPushProtectedAsync(repo.Path, ct), target);
}
