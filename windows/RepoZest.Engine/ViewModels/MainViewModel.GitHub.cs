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
        var lines = RunTargets().Where(r => _gitHubInfo.TryGetValue(r.Path, out var i) && (!i.Private || i.Forks > 0 || i.Parent is not null))
            .Select(r => $"{r.Name}: {Facts(_gitHubInfo[r.Path]).Split(" · ", 2)[1]}").ToList();
        return lines.Count == 0 ? "" : "Others may hold copies:\n" + string.Join("\n", lines);
    }

    public void ShowGitHub()
    {
        foreach (var name in new[] { nameof(OnGitHub), nameof(ShowGitHubText), nameof(ShowLiftProtection), nameof(GitHubNote) }) OnPropertyChanged(name);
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

    public async Task CloneAsync(IReadOnlyList<string> names, string folder)
    {
        var done = await Run("Cloning from GitHub", async ct =>
        {
            var result = await Client.GitHubCloneAsync(names, folder, ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
            if (result.Failed.Count > 0)
                throw new EngineException($"Couldn't clone {string.Join(", ", result.Failed)}. The console has the details. For a private repository, check that you're signed in to GitHub.");
        });
        RefreshVisible();
        if (done) await LoadGitHubAsync();
    }

    public async Task<GitHubTexts?> ReadGitHubTextAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return null;
        GitHubTexts? texts = null;
        return await Run("Reading your text on GitHub", async ct => texts = await Client.GitHubTextsAsync(repo.Path, ct)) ? texts : null;
    }

    public Task<bool> CleanGitHubTextAsync()
    {
        var repo = SelectedRepo;
        return repo is null ? Task.FromResult(false)
            : Run("Cleaning text on GitHub", async ct => await Client.GitHubCleanTextsAsync(repo.Path, ct));
    }

    public Task<bool> PushThroughProtectionAsync() => Publish("Pushing through branch protection:", (repo, ct) => Client.GitHubPushProtectedAsync(repo.Path, ct));
}
