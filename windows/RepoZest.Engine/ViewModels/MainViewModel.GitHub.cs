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

    /// Who else might hold a copy: shown before a push that rewrites.
    public string CloneWarnings()
    {
        var lines = RunTargets().Where(r => !(r.UsesMailmap && !r.PushesAsIs) && _gitHubInfo.TryGetValue(r.Path, out var i) && (!i.Private || i.Forks > 0 || i.Parent is not null))
            .Select(r => $"{r.Name}: {Facts(_gitHubInfo[r.Path]).Split(" · ", 2)[1]}").ToList();
        return lines.Count == 0 ? "" : "Others may hold copies:\n" + string.Join("\n", lines);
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
        catch (EngineException e) { return e.Message; }
    }

    public void ShowGitHub()
    {
        LoadGraph();
        foreach (var name in new[] { nameof(OnGitHub), nameof(ShowGitHubText), nameof(ShowLiftProtection), nameof(GitHubNote), nameof(ShowUpdateFromRemote), nameof(ShowUseRemote), nameof(SelectedAutoClean), nameof(ShowCopyStatus), nameof(ShowVerification), nameof(VerifiedOk), nameof(VerificationTitle), nameof(VerificationText) }) OnPropertyChanged(name);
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
                var result = await Client.GitHubCloneAsync(names, folder, ct);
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
        return cloned;
    }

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

    /// Clones marked for recycling whose clean history reached the remote and that hold nothing uncommitted.
    public IReadOnlyList<string> ReadyToRecycle() =>
        Repos.Where(r => _recycle.Contains(r.Path) && _pushed.Contains(r.Path) && r.Inspection is { Dirty: false, IsClean: true } && !r.PushFailed)
            .Select(r => r.Path).ToList();

    readonly HashSet<string> _pushed = new(StringComparer.OrdinalIgnoreCase);

    public async Task RecycledAsync(string path)
    {
        DropRecycle(path);
        await Run("Updating the list", async ct =>
        {
            await Client.RemoveAsync([path], ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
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
        try
        {
            foreach (var repo in Repos.Where(r => r.HasRemote).ToList())
            {
                var check = await _client.CheckAccessAsync(repo.Path);
                // A probe that can't decide never clears a known Not Yours.
                if (check.Known) repo.NotYours = check.NotYours;
            }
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
    public bool ShowCopyStatus => SelectedRepo is { } r && (r.PushFailed || r.IsStopped);
    public bool ShowUseRemote => SelectedRepo?.RemoteGap == "rewritten";

    public Task<bool> TakeRemoteAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        return repo is null ? Task.FromResult(false) : Run("Updating from the remote", async ct =>
        {
            var result = await Client.TakeRemoteAsync(repo.Path, ct);
            repo.ForgetLastResult();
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

    public async Task SetAutoCleanAsync(bool on)
    {
        var repo = SelectedRepo;
        if (repo is null || IsBusy || on == SelectedAutoClean) return;
        if (await Run("Saving", async ct => await Client.SetAutoCleanAsync(repo.Path, on, ct))) repo.AutoClean = on;
        OnPropertyChanged(nameof(SelectedAutoClean));
    }

    public async Task SetAutoCleanAllAsync(bool on)
    {
        if (await Run("Saving", async ct => await Client.AutoCleanAllAsync(on, ct))) _autoCleanAll = on;
        OnPropertyChanged(nameof(SelectedAutoClean));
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

    public bool HasFailedPushes => Repos.Any(r => r.CanPushAgain);

    public Task<bool> RetryFailedPushesAsync() => Run("Retrying failed pushes", async ct =>
    {
        var failures = new List<string>();
        foreach (var repo in Repos.Where(r => r.CanPushAgain).ToList())
        {
            if (_stopAfterThis) break;
            try { repo.Update((await Client.PushAsync(repo.Path, ct)).Inspection, null); }
            catch (EngineException e) when (e is not EngineExitedException)
            {
                failures.Add($"{repo.Name}: {e.Message}");
                if (IsPushCode(e.Code)) repo.SetPushProblem(e.Code!, e.Message);
            }
        }
        if (failures.Count > 0) ErrorMessage = string.Join("\n", failures);
    }, stop: StopMode.AfterRepository);

    public Task<bool> InstallAllHooksAsync() => Run("Installing commit hooks", async ct =>
    {
        var failures = new List<string>();
        foreach (var repo in Repos.ToList())
        {
            try { await Client.HookSetAsync(repo.Path, true, ct); }
            catch (EngineException e) when (e is not EngineExitedException) { failures.Add($"{repo.Name}: {e.Message}"); }
        }
        if (failures.Count > 0) ErrorMessage = string.Join("\n", failures);
    });

    /// Run without asking: Auto-Push is on and no repository is one others may hold copies of. A .mailmap push
    /// changes nothing anyone has cloned.
    public bool RunNeedsNoQuestion => RunTargets() is { Count: > 0 } targets
        && targets.All(r => r.HasRemote && r.Inspection is not null && (r.UsesMailmap && !r.PushesAsIs || !OthersMayHaveCopies(r)));

    /// A GitHub repository whose forks haven't been read (signed out, offline, or just added) may have some.
    bool OthersMayHaveCopies(RepoItemViewModel r) =>
        r.Inspection!.KeptContributors > 0
        || (_gitHubInfo.TryGetValue(r.Path, out var g) ? g.Forks > 0 || g.Parent is not null
            : r.Inspection.Origin.Contains("github.com", StringComparison.OrdinalIgnoreCase));

    public Task<bool> PushThroughProtectionAsync(RepoItemViewModel? target = null) =>
        Publish("Pushing through branch protection:", (repo, ct) => Client.GitHubPushProtectedAsync(repo.Path, ct), target);
}
