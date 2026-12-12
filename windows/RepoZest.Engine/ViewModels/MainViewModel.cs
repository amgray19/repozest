using System.Collections.ObjectModel;
using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

/// All the main window's logic. The XAML only binds to this and forwards clicks.
public sealed partial class MainViewModel : ObservableObject, IAsyncDisposable
{
    /// The engine words a refused clean this way when both sides changed (Engine.swift, RemoteAhead.diverged).
    /// The protocol has no structured flag for it, so the text is what the window keys on.
    public const string CombineHint = "Combine with the remote";

    const int LogLimit = 200_000;
    const int LogKeep = 150_000;

    readonly Func<ServeClient> _startEngine;
    readonly Action<Action> _post;
    ServeClient? _client;
    CancellationTokenSource? _running;

    /// `startEngine` is called once, by <see cref="InitializeAsync"/>. `post` runs an action on the UI thread
    /// (engine events arrive on a background thread); tests leave it inline.
    public MainViewModel(Func<ServeClient> startEngine, Action<Action>? post = null)
    {
        _startEngine = startEngine;
        _post = post ?? (a => a());
        Repos.CollectionChanged += (_, _) =>
        {
            OnPropertyChanged(nameof(ShowWelcome));
            OnPropertyChanged(nameof(HasRepos));
            OnPropertyChanged(nameof(ShowNoSelection));
        };
    }

    public ObservableCollection<RepoItemViewModel> Repos { get; } = [];
    public ObservableCollection<RepoItemViewModel> VisibleRepos { get; } = [];
    public ObservableCollection<Change> PreviewChanges { get; } = [];

    [ObservableProperty, NotifyPropertyChangedFor(nameof(ShowWelcome), nameof(ShowNoSelection))]
    bool _loaded;

    [ObservableProperty, NotifyPropertyChangedFor(nameof(IsIdle))]
    bool _isBusy;

    [ObservableProperty] string _activity = "";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasError))] string? _errorMessage;
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasSetupNotice))] string? _setupNotice;
    [ObservableProperty] bool _needsBackupFolder;
    [ObservableProperty] string _logText = "";
    [ObservableProperty] bool _logExpanded;
    [ObservableProperty] bool _progressVisible;
    [ObservableProperty] bool _progressIndeterminate = true;
    [ObservableProperty] double _progressValue;
    [ObservableProperty] double _progressMax = 1;
    [ObservableProperty] string _identityName = "No profile found";
    [ObservableProperty] string _identityDetail = "";
    [ObservableProperty] string _engineVersion = "";

    [ObservableProperty, NotifyPropertyChangedFor(nameof(BackupLocationText), nameof(BackupButtonText))]
    string _backupFolder = "";

    public string BackupLocationText => BackupFolder.Length == 0 ? "None selected" : BackupFolder;
    public string BackupButtonText => BackupFolder.Length == 0 ? "Select..." : "Change...";

    /// Repositories a Run would clean.
    public int Runnable => Repos.Count(r => r.Included);
    public string RunText => Runnable > 0 ? $"Run {Runnable}" : "Run";
    public bool CanRun => IsIdle && Runnable > 0;

    /// 0 all, 1 needs cleaning, 2 needs you, 3 done. The names and counts are the Mac sidebar's.
    [ObservableProperty] int _filterIndex;

    public string FilterLabel => FilterIndex switch
    {
        1 => $"Needs Cleaning ({Repos.Count(r => r.Status == RepoStatus.NeedsCleaning)})",
        2 => $"Needs You ({Repos.Count(r => r.Status == RepoStatus.Problem)})",
        3 => $"Done ({Repos.Count(r => r.Status == RepoStatus.Clean)})",
        _ => $"All ({Repos.Count})",
    };

    partial void OnFilterIndexChanged(int value) => RefreshVisible();

    bool Passes(RepoStatus status) => FilterIndex switch
    {
        1 => status == RepoStatus.NeedsCleaning,
        2 => status == RepoStatus.Problem,
        3 => status == RepoStatus.Clean,
        _ => true,
    };

    public string Initials
    {
        get
        {
            var words = IdentityName is "No profile found" or "No Git identity" ? [] : IdentityName.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            return words.Length == 0 ? "?" : string.Concat(words.Take(2).Select(w => char.ToUpperInvariant(w[0])));
        }
    }

    partial void OnIdentityNameChanged(string value) => OnPropertyChanged(nameof(Initials));

    public void ClearLog() => LogText = "";

    /// The line under the window title, as on the Mac.
    public string Subtitle =>
        IsBusy && Activity.Length > 0 ? Activity
        : Repos.Count == 0 ? "No repositories"
        : $"{(Repos.Count == 1 ? "1 repository" : $"{Repos.Count} repositories")}, {Runnable} ready";

    void RaiseCounts()
    {
        OnPropertyChanged(nameof(Runnable));
        OnPropertyChanged(nameof(RunText));
        OnPropertyChanged(nameof(CanRun));
        OnPropertyChanged(nameof(FilterLabel));
        OnPropertyChanged(nameof(Subtitle));
    }

    partial void OnActivityChanged(string value) => OnPropertyChanged(nameof(Subtitle));
    [ObservableProperty] string _previewTitle = "";

    [ObservableProperty, NotifyPropertyChangedFor(nameof(ShowDetail), nameof(ShowPreviewPage))]
    bool _showPreview;

    [ObservableProperty] string _filterText = "";
    [ObservableProperty] bool _onlyNeedsCleaning;

    /// 0 sorts by name, 1 puts repositories that need attention first.
    [ObservableProperty] int _sortIndex;

    [ObservableProperty] RepoItemViewModel? _selectedRepo;

    public bool IsIdle => !IsBusy;
    public bool HasError => !string.IsNullOrEmpty(ErrorMessage);
    public bool HasSetupNotice => !string.IsNullOrEmpty(SetupNotice);
    public bool HasRepos => Repos.Count > 0;
    public bool ShowWelcome => Loaded && Repos.Count == 0;
    public bool ShowNoSelection => Loaded && Repos.Count > 0 && SelectedRepo is null;
    public bool ShowDetail => SelectedRepo is not null && !ShowPreview;
    public bool ShowPreviewPage => SelectedRepo is not null && ShowPreview;
    public bool CanActOnSelection => IsIdle && SelectedRepo is not null;
    public bool CanCleanSelected => IsIdle && SelectedRepo?.CanClean == true;
    public bool CanPushSelected => IsIdle && SelectedRepo?.CanPush == true;
    public bool ShowCombine => SelectedRepo?.NeedsCombine == true;

    ServeClient Client => _client ?? throw new EngineException("RepoZest could not reach its engine.");

    // MARK: change hooks

    partial void OnIsBusyChanged(bool value)
    {
        RaiseSelectionState();
        RaiseCounts();
    }

    partial void OnFilterTextChanged(string value) => RefreshVisible();

    partial void OnOnlyNeedsCleaningChanged(bool value) => RefreshVisible();

    partial void OnSortIndexChanged(int value) => RefreshVisible();

    partial void OnSelectedRepoChanged(RepoItemViewModel? oldValue, RepoItemViewModel? newValue)
    {
        if (oldValue is not null) oldValue.PropertyChanged -= SelectedRepoChanged;
        if (newValue is not null) newValue.PropertyChanged += SelectedRepoChanged;
        ShowPreview = false;
        ClearDetails();
        RaiseSelectionState();
    }

    void SelectedRepoChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e) => RaiseSelectionState();

    void RaiseSelectionState()
    {
        ShowGitHub();
        OnPropertyChanged(nameof(ShowDetail));
        OnPropertyChanged(nameof(ShowPreviewPage));
        OnPropertyChanged(nameof(ShowNoSelection));
        OnPropertyChanged(nameof(CanActOnSelection));
        OnPropertyChanged(nameof(CanUndo));
        RaiseDirtyState();
        OnPropertyChanged(nameof(CanCleanSelected));
        OnPropertyChanged(nameof(CanPushSelected));
        OnPropertyChanged(nameof(ShowCombine));
    }

    // MARK: running a request

    /// Runs one engine job with the busy state, the stop token, and error reporting around it.
    /// Returns true when it finished without an error or a stop.
    async Task<bool> Run(string activity, Func<CancellationToken, Task> work)
    {
        if (IsBusy) return false;
        IsBusy = true;
        ErrorMessage = null;
        Activity = activity;
        ProgressVisible = false;
        var source = _running = new CancellationTokenSource();
        try
        {
            await work(source.Token);
            return true;
        }
        catch (OperationCanceledException)
        {
            ErrorMessage = "Stopped.";
            return false;
        }
        catch (Exception e)
        {
            if (e is EngineException { Code: "worktrees" }) ShowWorktrees = true;
            if (e is EngineException { Code: "behind" or "rewritten" } ahead && SelectedRepo is { } stale) stale.RemoteGap = ahead.Code;
            ErrorMessage = e.Message; // EngineException text is the engine's own, user-facing wording
            return false;
        }
        finally
        {
            _running = null;
            source.Dispose();
            IsBusy = false;
            Activity = "";
            ProgressVisible = false;
        }
    }

    /// Stops the running request. Safe to call when nothing is running.
    public void Stop()
    {
        try { _running?.Cancel(); }
        catch (ObjectDisposedException) { }
    }

    void OnEngineEvent(EngineEvent e) => _post(() =>
    {
        switch (e)
        {
            case LogEvent log:
                AppendLog(log.Text);
                break;
            case StatusEvent status:
                Activity = status.Text;
                break;
            case ProgressEvent progress:
                ProgressVisible = true;
                if (progress.Total is > 0)
                {
                    ProgressIndeterminate = false;
                    ProgressMax = progress.Total.Value;
                    ProgressValue = Math.Min(progress.Done, progress.Total.Value);
                }
                else
                {
                    ProgressIndeterminate = true;
                }
                break;
        }
    });

    /// Where the console also goes; set by the app.
    public RotatingLog? DiskLog { get; set; }

    void AppendLog(string text)
    {
        DiskLog?.Append(text);
        var all = LogText + text;
        LogText = all.Length > LogLimit ? all[^LogKeep..] : all;
    }

    // MARK: start up

    public async Task InitializeAsync()
    {
        await Run("Starting the engine", async ct =>
        {
            _client = _startEngine();
            _client.EventReceived += OnEngineEvent;
            var hello = await _client.HelloAsync(ct);
            EngineVersion = hello.Version;
            ShowSetup(hello.Setup);
            await LoadProfileAsync(ct);
            ApplyList((await _client.ListAsync(ct)).Repos);
        });
        // Only the footer needs this, so a failure here is not a start-up error.
        if (_client is not null)
        {
            try { var s = await _client.SettingsGetAsync(); BackupFolder = s.BackupFolder ?? ""; _autoCleanAll = s.AutoCleanAll; }
            catch (EngineException) { }
        }
        Loaded = true;
        RefreshVisible();
        // After the list, so an unreachable network never delays it.
        if (_client is not null) _ = _client.RefreshAIListAsync().ContinueWith(t => _ = t.Exception, TaskScheduler.Default);
    }

    IReadOnlyList<SetupItem> _setup = [];

    void ShowSetup(IReadOnlyList<SetupItem> setup)
    {
        _setup = setup;
        var problems = setup.Where(s => !s.Ok).Select(s => $"{s.Title}: {s.Detail}").ToList();
        SetupNotice = problems.Count == 0 ? null : string.Join("\n", problems);
        NeedsBackupFolder = setup.Any(s => !s.Ok && s.Kind == "backups");
    }

    /// The saved backup settings, or null when they could not be read (the error is shown).
    public async Task<BackupSettings?> LoadSettingsAsync()
    {
        BackupSettings? settings = null;
        return await Run("Reading settings", async ct => settings = await Client.SettingsGetAsync(ct)) ? settings : null;
    }

    /// Saves every backup setting at once and updates the Setup bar to match.
    public Task<bool> SaveSettingsAsync(BackupSettings s) =>
        Run("Saving settings", async ct =>
        {
            var saved = await Client.SettingsSetAsync(s.BackupFolder ?? "", s.BackupsEnabled, s.BackupMode, s.KeepBackups, ct);
            var has = !string.IsNullOrEmpty(saved.BackupFolder);
            BackupFolder = saved.BackupFolder ?? "";
            ShowSetup(_setup.Select(i => i.Kind == "backups" ? i with { Ok = has || !saved.BackupsEnabled, Detail = has ? saved.BackupFolder! : "No backup folder chosen" } : i).ToList());
        });

    /// Saves `folder` as the backup folder. The engine refuses a path that is not a full path; its message is shown.
    public Task<bool> SetBackupFolderAsync(string folder) =>
        Run("Saving the backup folder", async ct =>
        {
            var saved = await Client.SettingsSetAsync(backupFolder: folder, ct: ct);
            BackupFolder = saved.BackupFolder ?? folder;
            ShowSetup(_setup.Select(s => s.Kind == "backups" ? s with { Ok = true, Detail = saved.BackupFolder ?? folder } : s).ToList());
        });

    async Task LoadProfileAsync(CancellationToken ct) => ShowProfile(await Client.ProfilesGetAsync(ct));

    /// The default profile in the footer; with none saved, the global Git identity the engine reported.
    void ShowProfile(ProfilesResult profiles)
    {
        var current = profiles.Profiles.FirstOrDefault(p => string.Equals(p.Id, profiles.DefaultID, StringComparison.OrdinalIgnoreCase)) ?? profiles.Profiles.FirstOrDefault();
        if (current is not null)
        {
            IdentityName = current.Identity.Name;
            IdentityDetail = $"{current.Identity.Email} ({current.Label})";
            return;
        }
        var git = _setup.FirstOrDefault(s => s.Id == "identity" && s.Ok)?.Detail;
        var open = git?.LastIndexOf('<') ?? -1;
        IdentityName = open > 0 ? git![..open].Trim() : "No Git identity";
        IdentityDetail = open > 0 ? git![(open + 1)..].TrimEnd('>') : "Cleaned commits need a name and email";
    }

    public async Task<ProfilesResult?> GetProfilesAsync()
    {
        ProfilesResult? found = null;
        return await Run("Reading profiles", async ct => found = await Client.ProfilesGetAsync(ct)) ? found : null;
    }

    /// Saves the profiles, then checks every repository again: whose commits are yours may have changed.
    public Task<bool> SaveProfilesAsync(IReadOnlyList<Profile> profiles, string defaultId) =>
        Run("Saving profiles", async ct =>
        {
            ShowProfile(await Client.ProfilesSetAsync(profiles, defaultId, ct));
            ApplyList((await Client.ListAsync(ct)).Repos);
        });

    /// "This Is Me" on the Authors card.
    public Task<bool> ClaimAsync(string email)
    {
        var repo = SelectedRepo;
        return repo is null ? Task.FromResult(false) : Run("Adding your address", async ct =>
        {
            ShowProfile(await Client.ProfilesClaimAsync(repo.Path, email, ct));
            ApplyList((await Client.ListAsync(ct)).Repos);
        });
    }

    // MARK: the list

    void ApplyList(IReadOnlyList<RepoEntry> entries)
    {
        var existing = new Dictionary<string, RepoItemViewModel>();
        foreach (var r in Repos) existing[PathText.Key(r.Path)] = r;
        var next = new List<RepoItemViewModel>();
        foreach (var entry in entries)
        {
            if (!existing.TryGetValue(PathText.Key(entry.Path), out var item)) item = new RepoItemViewModel(entry.Path);
            item.DirtyAction = entry.Choices?.DirtyAction ?? "skip";
            item.AutoClean = entry.Choices?.AutoClean;
            item.Update(entry.Inspection, entry.Inspection is null ? entry.Error ?? "not available" : entry.Error);
            next.Add(item);
        }
        Repos.Clear();
        foreach (var item in next) Repos.Add(item);
        RefreshVisible();
    }

    void RefreshVisible()
    {
        RaiseCounts();
        var selected = SelectedRepo;
        var filter = FilterText.Trim();
        var shown = Repos.Where(r =>
            (filter.Length == 0 || r.Name.Contains(filter, StringComparison.OrdinalIgnoreCase)
                || r.Path.Contains(filter, StringComparison.OrdinalIgnoreCase))
            && Passes(r.Status)
            && (!OnlyNeedsCleaning || r.Status is RepoStatus.NeedsCleaning or RepoStatus.Problem));
        shown = SortIndex == 1
            ? shown.OrderBy(r => Rank(r.Status)).ThenBy(r => r.Name, StringComparer.OrdinalIgnoreCase)
            : shown.OrderBy(r => r.Name, StringComparer.OrdinalIgnoreCase);
        var ordered = shown.ToList();
        if (ordered.SequenceEqual(VisibleRepos)) return;
        VisibleRepos.Clear();
        foreach (var r in ordered) VisibleRepos.Add(r);
        // Clearing the list unselects in the control; put the selection back if the row is still shown.
        SelectedRepo = selected is not null && ordered.Contains(selected) ? selected : null;
    }

    static int Rank(RepoStatus s) => s switch
    {
        RepoStatus.Problem => 0,
        RepoStatus.NeedsCleaning => 1,
        RepoStatus.Checking => 2,
        _ => 3,
    };

    public Task<bool> CheckAllAsync() =>
        Run("Checking every repository", async ct => ApplyList((await Client.ListAsync(ct)).Repos));

    public Task<bool> AddAsync(IEnumerable<string> paths) =>
        Run("Adding", async ct =>
        {
            await Client.AddAsync(paths, ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
        });

    /// Repositories under `folder` that are not in the list yet, or null when the scan failed (the error is shown).
    /// What the last scan learned about the repositories it offered.
    public IReadOnlyList<ScanCandidate> ScanCandidates { get; private set; } = [];

    public async Task<IReadOnlyList<string>?> ScanAsync(string folder)
    {
        IReadOnlyList<string>? found = null;
        var ok = await Run("Scanning", async ct =>
        {
            var scanned = await Client.ScanAsync(folder, ct);
            var saved = Repos.Select(r => PathText.Key(r.Path)).ToHashSet();
            found = (scanned.Needing ?? scanned.Paths).Where(p => !saved.Contains(PathText.Key(p))).ToList();
            ScanCandidates = scanned.Candidates ?? [];
        });
        return ok ? found : null;
    }

    public Task<bool> RemoveSelectedAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Removing from the list", async ct =>
        {
            await Client.RemoveAsync([repo.Path], ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
        });
    }

    // MARK: acting on a repository

    public string DescribeClean(RepoItemViewModel repo, bool push)
    {
        var inspection = repo.Inspection;
        var what = inspection is null
            ? "rewrite its history"
            : $"credit {inspection.Analysis.ToClaim} commits to you and remove {inspection.AiLines} AI lines";
        if (inspection is { Dirty: true } && repo.DirtyAction == "asIs")
            return $"Nothing is cleaned. RepoZest force-pushes {repo.Name} to {repo.Remote} as it is, and your uncommitted changes stay where they are.";
        if (inspection is { Dirty: true })
            what += repo.DirtyAction == "commit" ? ", after committing your uncommitted changes" : ", with your uncommitted changes set aside and put back";
        var text = $"RepoZest will back up {repo.Name} when backups are on, save an undo point, {what}, and check the result.";
        return push
            ? text + $" Then it will force-push every branch and tag to {repo.Remote}. Anyone with a copy will need to fetch the rewritten history."
            : text + " Nothing is pushed.";
    }

    public string DescribeCombine(RepoItemViewModel repo) =>
        $"RepoZest will back up {repo.Name}, save an undo point, and combine the branches that changed both here and on the remote.";

    /// The text for the Run confirmation, or null when no repository needs cleaning.
    public string? DescribeRun()
    {
        var targets = RunTargets();
        if (targets.Count == 0) return null;
        return targets.Any(r => r.HasRemote)
            ? "Each one gets a safety copy before it changes (a backup when backups are on, and a 7-day undo point). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends."
            : "Nothing asks again until the run ends.";
    }

    public string RunTitle => RunTargets() is [var only] ? $"Run {only.Name}?" : $"Run {RunTargets().Count} Repositories?";

    public bool RunCanPush => RunTargets().Any(r => r.HasRemote);

    List<RepoItemViewModel> RunTargets() => Repos.Where(r => r.Included).ToList();

    public async Task<bool> CleanSelectedAsync(bool push)
    {
        var repo = SelectedRepo;
        if (repo is null) return false;
        return await Run(push ? "Cleaning and pushing" : "Cleaning", async ct =>
        {
            try
            {
                var result = await Client.CleanAsync(repo.Path, push, true, ct, TickedSecrets(repo));
                if (result.Pushed) _pushed.Add(repo.Path);
                if (result.Cleaned) repo.Verified = result.Inspection.Analysis;
                _secretsOwner = null;
                Secrets = null;
                repo.Update(result.Inspection, null);
                ClearRunResults();
                Record(repo, result.Pushed ? "Pushed" : result.Cleaned ? "Cleaned, not pushed" : "Left as is, not pushed");
            }
            catch (EngineException e) when (IsPushCode(e.Code))
            {
                // The clean itself worked: read the repository again, then say why it isn't on the remote.
                repo.Update((await Client.InspectAsync(repo.Path, ct)).Inspection, null);
                repo.SetPushProblem(e.Code!, e.Message);
                throw;
            }
            catch (EngineException e) when (e is not EngineExitedException && e.Message.Contains(CombineHint, StringComparison.Ordinal))
            {
                repo.NeedsCombine = true;
                throw;
            }
        });
    }

    static bool IsPushCode(string? code) => code is "tooLarge" or "protected" or "auth" or "pushFailed";

    /// "Push Only" and "Push Again": no backup and no rewrite.
    public Task<bool> PushSelectedAsync() => Publish("Pushing", (repo, ct) => Client.PushAsync(repo.Path, ct));

    public Task<bool> StripLargeFilesAsync() => Publish("Stripping files over 95 MB", (repo, ct) => Client.StripLargeFilesAsync(repo.Path, ct));

    Task<bool> Publish(string activity, Func<RepoItemViewModel, CancellationToken, Task<CleanResult>> send)
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run($"{activity} {repo.Name}", async ct =>
        {
            try
            {
                var sent = await send(repo, ct);
                if (sent.Pushed) _pushed.Add(repo.Path);
                repo.Update(sent.Inspection, null);
            }
            catch (EngineException e) when (IsPushCode(e.Code))
            {
                repo.SetPushProblem(e.Code!, e.Message);
                throw;
            }
        });
    }

    /// Cleans every repository that needs it, one after another, never pushing. One refusal does not stop the others.
    public Task<bool> RunAsync(bool push = false) =>
        Run("Cleaning every repository that needs it", async ct =>
        {
            ClearRunResults();
            _stopAfterThis = false;
            var failures = new List<string>();
            foreach (var repo in RunTargets())
            {
                ct.ThrowIfCancellationRequested();
                if (_stopAfterThis) break;
                try
                {
                    var result = await Client.CleanAsync(repo.Path, push && repo.HasRemote, true, ct);
                    if (result.Pushed) _pushed.Add(repo.Path);
                    if (result.Cleaned) repo.Verified = result.Inspection.Analysis;
                    repo.Update(result.Inspection, null);
                    Record(repo, result.Pushed ? "Pushed" : "Cleaned, not pushed");
                }
                catch (EngineException e) when (e is not EngineExitedException)
                {
                    if (e.Message.Contains(CombineHint, StringComparison.Ordinal)) repo.NeedsCombine = true;
                    failures.Add($"{repo.Name}: {e.Message}");
                    if (e.Code is "behind" or "rewritten") repo.RemoteGap = e.Code;
                    if (IsPushCode(e.Code))
                    {
                        repo.Update((await Client.InspectAsync(repo.Path, ct)).Inspection, null);
                        repo.SetPushProblem(e.Code!, e.Message);
                    }
                    Record(repo, e.Message);
                }
            }
            if (failures.Count > 0) ErrorMessage = string.Join("\n", failures);
        });

    public Task<bool> UndoSelectedAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Undoing the last clean", async ct =>
        {
            var result = await Client.UndoAsync(repo.Path, ct);
            repo.Update(result.Inspection, null);
        });
    }

    public Task<bool> CombineSelectedAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Combining with the remote", async ct =>
        {
            var result = await Client.CombineAsync(repo.Path, true, ct);
            repo.NeedsCombine = false;
            repo.Update(result.Inspection, null);
        });
    }

    public async Task<bool> ShowPreviewAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return false;
        var ok = await Run("Reading the changes", async ct =>
        {
            var result = await Client.PreviewAsync(repo.Path, ct);
            PreviewChanges.Clear();
            foreach (var c in result.Changes) PreviewChanges.Add(c);
            PreviewTitle = result.Changes.Count == 1 ? "1 commit would change" : $"{result.Changes.Count} commits would change";
        });
        if (ok) ShowPreview = true;
        return ok;
    }

    public void ClosePreview() => ShowPreview = false;

    public void DismissError() => ErrorMessage = null;

    public async ValueTask DisposeAsync()
    {
        if (_client is null) return;
        _client.EventReceived -= OnEngineEvent;
        await _client.DisposeAsync();
    }
}
