using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

/// One scanned secret with its tick box.
public sealed partial class SecretRow(SecretItem item) : ObservableObject
{
    [ObservableProperty] bool _remove = true;

    public string Id => item.Id;
    public string Label => item.Label;
    public string Where => item.Kind == "file" ? item.Path : $"{item.Preview} in {item.Path}";
}

/// The Safety card: commit hook, backups to restore, secrets, and the test in a copy.
public sealed partial class MainViewModel
{
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HookInstalled), nameof(HookAvailable), nameof(CanSetHook), nameof(HookNote))] string _hook = "none";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HookNote))] string _hookReason = "";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasBackups))] IReadOnlyList<BackupEntry> _backups = [];
    /// Why the backup folder can't be read, so an empty restore list is not mistaken for no backups.
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasBackupProblem))] string _backupProblem = "";
    public bool HasBackupProblem => BackupProblem.Length > 0;
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasSecrets), nameof(SecretsNote), nameof(ScanText))] IReadOnlyList<SecretRow>? _secrets;
    [ObservableProperty] string _trialResult = "";

    public bool HookInstalled => Hook == "installed";
    public bool HookAvailable => Hook != "blocked";
    public bool CanSetHook => HookAvailable && IsIdle;
    public string HookNote => Hook == "blocked" ? HookReason
        : "A commit hook removes co-author lines and \"Generated with\" footers of the AI tools RepoZest recognizes from each new commit message.";
    public bool HasBackups => Backups.Count > 0;
    public bool HasSecrets => Secrets is { Count: > 0 };
    public string ScanText => Secrets is null ? "Scan History" : "Scan Again";
    public string SecretsNote => Secrets switch
    {
        null => "Keys, tokens, and credential files can be removed in the same clean.",
        { Count: 0 } => "No keys, tokens, or credential files found. Files over 1 MB and binary files aren't searched for keys.",
        _ => "Ticked items are removed in the next clean: files from every commit (your copy here stays), keys replaced with ***REMOVED***. Removing a key from history doesn't make it safe. Revoke or rotate each one.",
    };

    /// What each repository's last scan found, ticks included: every clean of it sends them, a run too.
    readonly Dictionary<RepoItemViewModel, IReadOnlyList<SecretRow>> _scans = [];
    RepoItemViewModel? _trialOwner;

    IReadOnlyList<string> TickedSecrets(RepoItemViewModel repo) =>
        _scans.GetValueOrDefault(repo)?.Where(s => s.Remove).Select(s => s.Id).ToList() ?? [];

    void ForgetScan(RepoItemViewModel repo)
    {
        _scans.Remove(repo);
        if (ReferenceEquals(repo, SelectedRepo)) Secrets = null;
    }

    void ClearSafety()
    {
        Hook = "none";
        HookReason = "";
        Backups = [];
        BackupProblem = "";
        Secrets = SelectedRepo is { } repo ? _scans.GetValueOrDefault(repo) : null;
        TrialResult = "";
    }

    async Task LoadSafetyAsync(RepoItemViewModel repo)
    {
        var safety = await _client!.SafetyAsync(repo.Path);
        if (!ReferenceEquals(repo, SelectedRepo)) return;
        ShowSafety(safety);
        // A scan and a test belong to the repository they ran on.
        Secrets = _scans.GetValueOrDefault(repo);
        if (!ReferenceEquals(repo, _trialOwner)) TrialResult = "";
    }

    void ShowSafety(SafetyResult safety)
    {
        HookReason = safety.HookReason ?? "";
        Hook = safety.Hook;
        Backups = safety.Backups;
        BackupProblem = safety.BackupProblem ?? "";
        LocalBranches = safety.Branches;
    }

    public async Task SetHookAsync(bool on)
    {
        var repo = SelectedRepo;
        if (repo is null || on == HookInstalled) return;
        if (IsBusy) { OnPropertyChanged(nameof(HookInstalled)); return; }   // put the switch back
        if (!await Run(on ? "Installing the commit hook" : "Removing the commit hook", async ct => ShowSafety(await Client.HookSetAsync(repo.Path, on, ct))))
            OnPropertyChanged(nameof(HookInstalled)); // put the switch back
    }

    public Task<bool> RestoreAsync(BackupEntry backup, RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run($"Restoring {repo.Name} from backup", async ct =>
        {
            var result = await Client.RestoreAsync(repo.Path, backup.Path, ct);
            repo.ForgetLastResult();
            ForgetScan(repo);
            repo.Update(result.Inspection, null);
            if (result.Replaced is { } left)
                ErrorMessage = $"Restored, but the replaced folder couldn't go to the Recycle Bin. It is still at {left.Replace('/', '\\')}. Delete it when you no longer need it.";
        }, repo, StopMode.None);
    }

    public Task<bool> ScanSecretsAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run($"Scanning {repo.Name} for secrets", async ct =>
        {
            var found = await Client.ScanSecretsAsync(repo.Path, ct);
            _scans[repo] = found.Findings.Select(f => new SecretRow(f)).ToList();
            if (ReferenceEquals(repo, SelectedRepo)) Secrets = _scans[repo];
        });
    }

    public Task<bool> TryInACopyAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        TrialResult = "";
        return Run($"Testing a copy of {repo.Name}", async ct =>
        {
            var t = await Client.TrialAsync(repo.Path, ct);
            _trialOwner = repo;
            TrialResult = t.Ok
                ? "The test copy came out exactly as listed, with no AI lines left."
                : $"The test copy did not come out as listed: {t.Mismatches.Count} commits differ, {t.AiLinesLeft} AI lines and {t.ToClaimLeft} commits to claim left.";
        });
    }
}
