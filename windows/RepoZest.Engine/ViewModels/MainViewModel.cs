using System.Collections.ObjectModel;
using System.Text.RegularExpressions;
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

    [ObservableProperty] bool _backupsEnabled = true;

    /// The footer's line under the path: off, or why the folder can't take a backup (a drive not connected).
    public string BackupNote => !BackupsEnabled ? "Backups off, 7-day undo only"
        : BackupFolder.Length == 0 ? ""
        : _setup.FirstOrDefault(s => s.Kind == "backups" && !s.Ok)?.Detail ?? "";
    public bool BackupOff => !BackupsEnabled;
    public bool BackupOk => BackupsEnabled && BackupFolder.Length > 0 && BackupNote.Length == 0;
    public bool BackupWarning => BackupsEnabled && !BackupOk;

    void RaiseBackup()
    {
        foreach (var name in new[] { nameof(BackupNote), nameof(BackupOk), nameof(BackupWarning), nameof(BackupOff) }) OnPropertyChanged(name);
    }

    partial void OnBackupsEnabledChanged(bool value) => RaiseBackup();
    partial void OnBackupFolderChanged(string value) => RaiseBackup();

    public string BackupLocationText => BackupFolder.Length == 0 ? "None selected" : BackupFolder;
    public string BackupButtonText => BackupFolder.Length == 0 ? "Select..." : "Change...";

    /// Repositories a Run would clean.
    public int Runnable => Repos.Count(r => r.Included);
    public string RunText => Runnable > 0 ? $"Run {Runnable}" : "Run";

    /// The toolbar's two modes. Auto-Push runs without asking unless others may hold copies.
    [ObservableProperty] bool _autoPush;
    [ObservableProperty] bool _pushOnly;

    partial void OnPushOnlyChanged(bool value)
    {
        foreach (var r in Repos) r.PushOnly = value;
        RaiseSelectionState();
        RaiseCounts();
    }
    public bool CanRun => IsIdle && Runnable > 0;

    /// 0 all, 1 needs cleaning, 2 needs you, 3 done, 4 not yours, 5 older copies, 6 one profile: the Mac sidebar's list.
    [ObservableProperty] int _filterIndex;
    string _filterProfile = "";

    /// The filters with their counts, as the menu shows them; a profile's carries its id.
    public IReadOnlyList<(int Index, string Profile, string Label)> FilterChoices()
    {
        var names = new[] { "All", "Needs Cleaning", "Needs You", "Done", "Not Yours", "Older Copies" };
        var list = names.Select((n, i) => (i, "", $"{n} ({Repos.Count(r => Matches(r, i, ""))})")).ToList();
        if (_profiles.Count > 1)
            list.AddRange(_profiles.Select(p => (6, p.Id, $"{p.Label} ({Repos.Count(r => Matches(r, 6, p.Id))})")));
        return list;
    }

    public void SetFilter(int index, string profile = "")
    {
        _filterProfile = profile;
        if (FilterIndex == index) RefreshVisible();
        else FilterIndex = index;
    }

    public bool IsFilter(int index, string profile) => FilterIndex == index && (index != 6 || profile == _filterProfile);

    public string FilterLabel => FilterChoices().FirstOrDefault(c => c.Index == FilterIndex && (FilterIndex != 6 || c.Profile == _filterProfile)).Label
        ?? $"All ({Repos.Count})";

    partial void OnFilterIndexChanged(int value) => RefreshVisible();

    static bool Matches(RepoItemViewModel r, int filter, string profile) => filter switch
    {
        1 => r.WantsCleaning,
        2 => r.NeedsYou,
        3 => r.Outcome is not null && !r.NeedsYou,
        4 => r.NotYours,
        5 => r.OlderThan is not null,
        6 => string.Equals(r.ProfileID, profile, StringComparison.OrdinalIgnoreCase),
        _ => true,
    };

    bool NothingShown => Loaded && Repos.Count > 0 && VisibleRepos.Count == 0;
    public bool ShowNoMatches => NothingShown && FilterText.Trim().Length == 0;
    public bool ShowNoResults => NothingShown && FilterText.Trim().Length > 0;
    public string NoResultsTitle => $"No Results for \u201C{FilterText.Trim()}\u201D";

    public void ShowAll()
    {
        FilterText = "";
        SetFilter(0);
    }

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
        IsBusy && _runTotal > 0 ? $"Working on {Math.Min(_runDone + 1, _runTotal)} of {_runTotal}" + (IsStopping ? ", stopping after this one" : "")
        : IsBusy && Activity.Length > 0 ? Activity
        : Repos.Count == 0 ? "No repositories"
        : $"{(Repos.Count == 1 ? "1 repository" : $"{Repos.Count} repositories")}, {Runnable} ready";

    void RaiseCounts()
    {
        OnPropertyChanged(nameof(Runnable));
        OnPropertyChanged(nameof(RunText));
        OnPropertyChanged(nameof(CanRun));
        OnPropertyChanged(nameof(FilterLabel));
        OnPropertyChanged(nameof(Subtitle));
        RaiseListState();
    }

    /// "x of N" while a run goes through several repositories; zero otherwise.
    int _runDone, _runTotal;
    RepoItemViewModel? _working;

    void Working(RepoItemViewModel repo, int done, int total)
    {
        Finished();
        (_working, _runDone, _runTotal) = (repo, done, total);
        repo.Working = "Working";
        OnPropertyChanged(nameof(Subtitle));
    }

    void Finished()
    {
        if (_working is not null) _working.Working = null;
        _working = null;
    }

    partial void OnActivityChanged(string value)
    {
        OnPropertyChanged(nameof(Subtitle));
        OnPropertyChanged(nameof(ActivityNote));
    }

    /// The detail card's line under the status, left out when the status title already says it.
    public string ActivityNote => SelectedRepo?.Working == Activity ? "" : Activity;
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
    public bool CanIncludeSelected => IsIdle && SelectedRepo?.CanTick == true;
    public bool CanPushSelected => IsIdle && SelectedRepo?.CanPush == true;
    public bool ShowCombine => SelectedRepo is { NeedsCombine: true } or { RemoteGap: "diverged" };

    ServeClient Client => _client ?? throw new EngineException("RepoZest could not reach its engine.");

    // MARK: change hooks

    partial void OnIsBusyChanged(bool value)
    {
        foreach (var r in Repos) r.Busy = value;
        RaiseSelectionState();
        if (!value && FilterIndex != 0) RefreshVisible(); // a run moves rows between filters
        RaiseCounts();
        OnPropertyChanged(nameof(CanStop));
    }

    partial void OnFilterTextChanged(string value) => RefreshVisible();

    partial void OnOnlyNeedsCleaningChanged(bool value) => RefreshVisible();

    partial void OnSortIndexChanged(int value) => RefreshVisible();

    partial void OnSelectedRepoChanged(RepoItemViewModel? oldValue, RepoItemViewModel? newValue)
    {
        if (oldValue is not null) oldValue.PropertyChanged -= SelectedRepoChanged;
        if (newValue is not null) newValue.PropertyChanged += SelectedRepoChanged;
        ShowPreview = false;
        ShowFooter();
        ClearDetails();
        RaiseSelectionState();
    }

    void SelectedRepoChanged(object? sender, System.ComponentModel.PropertyChangedEventArgs e) => RaiseSelectionState();

    void RaiseSelectionState()
    {
        ShowGitHub();
        OnPropertyChanged(nameof(ShowDetail));
        OnPropertyChanged(nameof(ActivityNote));
        OnPropertyChanged(nameof(ShowPreviewPage));
        OnPropertyChanged(nameof(ShowNoSelection));
        OnPropertyChanged(nameof(CanActOnSelection));
        OnPropertyChanged(nameof(CanUndo));
        OnPropertyChanged(nameof(CanChooseMethod));
        RaiseDirtyState();
        OnPropertyChanged(nameof(CanCleanSelected));
        OnPropertyChanged(nameof(CanPushSelected));
        OnPropertyChanged(nameof(ShowCombine));
        OnPropertyChanged(nameof(CanIncludeSelected));
        OnPropertyChanged(nameof(CanSetHook));
        OnPropertyChanged(nameof(ShowWorktrees));
        OnPropertyChanged(nameof(ShowRecycle));
    }

    // MARK: running a request

    /// Runs one engine job with the busy state, the stop token, and error reporting around it.
    /// Returns true when it finished without an error or a stop. `target` is the repository the job works on, so what
    /// it refuses is recorded there, whatever is selected by then.
    async Task<bool> Run(string activity, Func<CancellationToken, Task> work, RepoItemViewModel? target = null, StopMode stop = StopMode.Cancel)
    {
        if (IsBusy) return false;
        (_stopMode, _stopAfterThis, IsStopping) = (stop, false, false);
        IsBusy = true;
        ErrorMessage = null;
        Activity = activity;
        ProgressVisible = false;
        var source = _running = new CancellationTokenSource();
        if (target is not null) { _working = target; target.Working = activity; }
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
            if (e is EngineException { Code: "worktrees" } && target is not null) target.HasExtraWorktrees = true;
            if (e is EngineException { Code: "behind" or "rewritten" or "diverged" } ahead && target is not null) target.RemoteGap = ahead.Code;
            ErrorMessage = e.Message; // EngineException text is the engine's own, user-facing wording
            if (e is not EngineException) DiskLog?.Append(Masked(e.ToString()) + "\n");
            return false;
        }
        finally
        {
            _running = null;
            source.Dispose();
            Finished();
            (_runDone, _runTotal) = (0, 0);
            IsBusy = false;
            IsStopping = false;
            Activity = "";
            ProgressVisible = false;
        }
    }

    /// What Stop does to the running job: cancel it (reading and adding), let the repository being changed finish
    /// first (cleans and retries), or nothing (one rewrite or push that must not be cut off).
    enum StopMode { Cancel, AfterRepository, None }
    StopMode _stopMode;

    [ObservableProperty, NotifyPropertyChangedFor(nameof(CanStop), nameof(StopText))] bool _isStopping;
    public bool CanStop => IsBusy && !IsStopping && _stopMode != StopMode.None;
    public string StopText => IsStopping ? "Stopping" : "Stop";

    /// The Stop button and Ctrl+. Safe to call when nothing is running.
    public void Stop()
    {
        if (!CanStop) return;
        if (_stopMode == StopMode.AfterRepository)
        {
            (_stopAfterThis, IsStopping) = (true, true);
            return;
        }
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
                if (_working is not null) _working.Working = status.Text;   // first: ActivityNote compares against it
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

    bool _restoringError;

    /// Puts an earlier error back after a later job cleared it. It is already in the log.
    void RestoreError(string? earlier)
    {
        _restoringError = true;
        ErrorMessage ??= earlier;
        _restoringError = false;
    }

    /// Every error shown also goes to the console and the disk log: Export Diagnostics is all there is to go on.
    partial void OnErrorMessageChanged(string? value)
    {
        if (!_restoringError && value is not null and not "Stopped.") AppendLog($"ERROR: {Masked(value)}\n");
    }

    /// The engine masks what it sends; a crash's raw stderr or an unexpected exception has not been through it.
    static string Masked(string text) => Regex.Replace(
        Regex.Replace(text, @"(?i)((?:https?|ftps?|ssh)://)[^/?#\s]*@", "$1"), @"gh[pousr]_[A-Za-z0-9]+|github_pat_\w+", "***");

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
            try { var s = await _client.SettingsGetAsync(); BackupFolder = s.BackupFolder ?? ""; BackupsEnabled = s.BackupsEnabled; _autoCleanAll = s.AutoCleanAll; }
            catch (EngineException) { }
        }
        Loaded = true;
        RefreshVisible();
        // After the list, so an unreachable network never delays it.
        RefreshAIList();
    }

    /// The engine reads the list at most once a day, and not at all when it is turned off.
    public void RefreshAIList()
    {
        if (_client is not null) _ = _client.RefreshAIListAsync().ContinueWith(t => _ = t.Exception, TaskScheduler.Default);
    }

    IReadOnlyList<SetupItem> _setup = [];

    void ShowSetup(IReadOnlyList<SetupItem> setup)
    {
        _setup = setup;
        var problems = setup.Where(s => !s.Ok).Select(s => $"{s.Title}: {s.Detail}").ToList();
        SetupNotice = problems.Count == 0 ? null : string.Join("\n", problems);
        RaiseBackup();
        NeedsBackupFolder = setup.Any(s => !s.Ok && s.Kind == "backups");
    }

    /// The saved backup settings, or null when they could not be read (the error is shown).
    public async Task<BackupSettings?> LoadSettingsAsync()
    {
        BackupSettings? settings = null;
        return await Run("Reading settings", async ct => settings = await Client.SettingsGetAsync(ct)) ? settings : null;
    }

    /// Saves every backup setting at once and updates the Setup bar to match.
    /// Folders handed over while something else runs (a second "Clean with RepoZest") wait for it, however long it takes.
    public async Task AddWhenIdleAsync(IReadOnlyList<string> folders, int pollMilliseconds = 500)
    {
        while (IsBusy) await Task.Delay(pollMilliseconds);
        await AddAsync(folders);
    }

    public Task<bool> SaveSettingsAsync(BackupSettings s) =>
        RefuseBackupFolder(s.BackupFolder ?? "") ? Task.FromResult(false) : Run("Saving settings", async ct =>
        {
            var saved = await Client.SettingsSetAsync(s.BackupFolder ?? "", s.BackupsEnabled, s.BackupMode, s.KeepBackups, ct);
            var has = !string.IsNullOrEmpty(saved.BackupFolder);
            BackupFolder = saved.BackupFolder ?? "";
            BackupsEnabled = saved.BackupsEnabled;
            await ShowBackupSetupAsync(saved.BackupsEnabled, has ? saved.BackupFolder! : "No backup folder chosen", ct);
        });

    /// Whether a folder can take a backup is the engine's to say (a drive not connected): ask again. With backups off
    /// there is nothing to warn about.
    async Task ShowBackupSetupAsync(bool enabled, string folder, CancellationToken ct)
    {
        var setup = (await Client.HelloAsync(ct)).Setup;
        ShowSetup(enabled ? setup : setup.Select(i => i.Kind == "backups" ? i with { Ok = true, Detail = folder } : i).ToList());
    }

    /// Saves `folder` as the backup folder. The engine refuses a path that is not a full path; its message is shown.
    /// The folders Windows keeps private to an MSIX package and deletes with it. Empty when not packaged.
    public IReadOnlyList<string> RemovedOnUninstall { get; set; } = [];

    bool RefuseBackupFolder(string folder)
    {
        var key = PathText.Key(folder) + "/";
        if (!RemovedOnUninstall.Any(r => key.StartsWith(PathText.Key(r) + "/", StringComparison.Ordinal))) return false;
        ErrorMessage = "Windows deletes what's in AppData when RepoZest is uninstalled. Choose a backup folder outside it.";
        return true;
    }

    public Task<bool> SetBackupFolderAsync(string folder) =>
        RefuseBackupFolder(folder) ? Task.FromResult(false) : Run("Saving the backup folder", async ct =>
        {
            var saved = await Client.SettingsSetAsync(backupFolder: folder, ct: ct);
            BackupFolder = saved.BackupFolder ?? folder;
            await ShowBackupSetupAsync(saved.BackupsEnabled, saved.BackupFolder ?? folder, ct);
        });

    async Task LoadProfileAsync(CancellationToken ct) => ShowProfile(await Client.ProfilesGetAsync(ct));

    /// The default profile in the footer; with none saved, the global Git identity the engine reported.
    void ShowProfile(ProfilesResult profiles)
    {
        (_profiles, _defaultProfileId) = (profiles.Profiles, profiles.DefaultID);
        // A filter on a profile the menu no longer offers would hide everything under the name "All".
        if (FilterIndex == 6 && (_profiles.Count <= 1 || !_profiles.Any(p => string.Equals(p.Id, _filterProfile, StringComparison.OrdinalIgnoreCase))))
            SetFilter(0);
        ShowFooter();
    }

    IReadOnlyList<Profile> _profiles = [];
    string? _defaultProfileId;

    /// Whose commits the selected repository's become; with none selected, the default profile's.
    void ShowFooter()
    {
        Profile? Find(string? id) => _profiles.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
        var current = Find(SelectedRepo?.ProfileID) ?? Find(_defaultProfileId) ?? _profiles.FirstOrDefault();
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

    /// Settings' Save: each changed part in turn, stopping at the first refusal (the window then keeps the dialog's edits).
    /// Null leaves a part alone.
    public async Task<bool> SaveDialogAsync(BackupSettings backups, (IReadOnlyList<string> ExtraAI, bool ScanHidden, bool UseRemoteAI)? cleaning,
        bool? hookAll, bool? autoCleanAll, (IReadOnlyList<Profile> Profiles, string DefaultId)? profiles)
    {
        // A refusal keeps what was already saved, so it says which parts those are.
        var saved = new List<string>();
        async Task<bool> Part(string name, Task<bool> save)
        {
            if (await save) { saved.Add(name); return true; }
            if (saved.Count > 0) ErrorMessage += $"\nAlready saved: {string.Join(", ", saved)}. The rest, General included, wasn't.";
            return false;
        }
        return await Part("Backups", SaveSettingsAsync(backups))
            && (cleaning is not { } c || await Part("Cleaning", SaveCleaningAsync(c.ExtraAI, c.ScanHidden, c.UseRemoteAI)))
            && (hookAll is not { } hooks || await Part("commit hooks", ApplyHooksAsync(hooks)))
            && (autoCleanAll is not { } auto || await Part("scheduled cleaning", SetAutoCleanAllAsync(auto)))
            && (profiles is not { } p || await Part("Profiles", SaveProfilesAsync(p.Profiles, p.DefaultId)));
    }

    /// "This Is Me" on the Authors card.
    public Task<bool> ClaimAsync(string email, RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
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
            item.Method = entry.Choices?.Method ?? "rewrite";
            item.SavedInclude = entry.Choices?.Include;
            item.ProfileID = entry.ProfileID;
            item.PushOnly = PushOnly;
            item.Busy = IsBusy;
            item.Update(entry.Inspection, entry.Inspection is null ? entry.Error ?? "not available" : entry.Error);
            next.Add(item);
        }
        Repos.Clear();
        foreach (var item in next) Repos.Add(item);
        RefreshVisible();
    }

    /// After a removal: the rows that left the saved list go, and no other repository is read again.
    void KeepOnly(IReadOnlyList<string> paths)
    {
        var keep = paths.Select(PathText.Key).ToHashSet();
        foreach (var gone in Repos.Where(r => !keep.Contains(PathText.Key(r.Path))).ToList()) Repos.Remove(gone);
        // As the Mac's forgetMarks: nothing is an older copy of a repository that left the list.
        foreach (var repo in Repos.Where(r => r.OlderThan is { } live && !keep.Contains(PathText.Key(live)))) repo.OlderThan = null;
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
            && Matches(r, FilterIndex, _filterProfile)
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
        RaiseListState();
    }

    void RaiseListState()
    {
        foreach (var name in new[] { nameof(ShowNoMatches), nameof(ShowNoResults), nameof(NoResultsTitle), nameof(ShowFailedBanner), nameof(FailedTitle), nameof(FailedNames) })
            OnPropertyChanged(name);
    }

    static int Rank(RepoStatus s) => s switch
    {
        RepoStatus.Problem => 0,
        RepoStatus.NeedsCleaning => 1,
        RepoStatus.Checking => 2,
        _ => 3,
    };

    public Task<bool> CheckAllAsync() =>
        Run("Checking every repository", async ct =>
        {
            var entries = (await Client.ListAsync(ct)).Repos;
            foreach (var repo in Repos) repo.ForgetLastResult();
            ApplyList(entries);
        });

    /// The scheduled check: names what was clean before it and isn't now, in the Mac's words, or null.
    public async Task<(string Title, string Body)?> CheckAgainAsync()
    {
        var clean = Repos.Where(r => !r.NotYours && r.OlderThan is null && r.Inspection is { IsClean: true }).ToList();
        if (!await CheckAllAsync()) return null;
        var newly = clean.Where(r => Repos.Contains(r) && r.Inspection is { IsClean: false }).Select(r => r.Name).ToList();
        if (newly.Count == 0) return null;
        var names = string.Join(", ", newly.Take(4)) + (newly.Count > 4 ? " and more" : "");
        return (newly.Count == 1 ? "1 repository needs cleaning again" : $"{newly.Count} repositories need cleaning again",
            $"New AI co-author lines or commits to claim in {names}.");
    }

    public async Task<bool> AddAsync(IEnumerable<string> paths)
    {
        var added = await Run("Adding", async ct =>
        {
            await Client.AddAsync(paths, ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
        });
        if (added)
        {
            await CheckNewAsync();
            await HookNewAsync();
        }
        return added;
    }

    /// Forks and push permission of new arrivals: until they are read, Auto-Push asks first.
    async Task CheckNewAsync()
    {
        await LoadGitHubAsync();
        await CheckRemotesAsync();
    }

    /// Repositories under `folder` that are not in the list yet, or null when the scan failed (the error is shown).
    /// What the last scan learned about the repositories it offered.
    public IReadOnlyList<ScanCandidate> ScanCandidates { get; private set; } = [];

    /// Repositories the last scan found but could not read.
    public IReadOnlyList<string> ScanFailures { get; private set; } = [];

    public string ScanFailureNote => ScanFailures.Count == 0 ? ""
        : $"Couldn't read {(ScanFailures.Count == 1 ? "1 repository" : $"{ScanFailures.Count} repositories")}: {string.Join(", ", ScanFailures.Select(PathText.NameOf))}. The console has the details.";

    public async Task<IReadOnlyList<string>?> ScanAsync(string folder)
    {
        IReadOnlyList<string>? found = null;
        var ok = await Run("Scanning", async ct =>
        {
            var scanned = await Client.ScanAsync(folder, ct);
            var saved = Repos.Select(r => PathText.Key(r.Path)).ToHashSet();
            found = (scanned.Needing ?? scanned.Paths).Where(p => !saved.Contains(PathText.Key(p))).ToList();
            ScanCandidates = scanned.Candidates ?? [];
            ScanFailures = (scanned.Failed ?? []).Where(p => !saved.Contains(PathText.Key(p))).ToList();
        });
        return ok ? found : null;
    }

    public Task<bool> RemoveSelectedAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Removing from the list", async ct =>
        {
            var left = await Client.RemoveAsync([repo.Path], ct);
            DropRecycle(repo.Path);
            KeepOnly(left.Paths);
        });
    }

    // MARK: acting on a repository

    public string DescribeClean(RepoItemViewModel repo, bool push)
    {
        var inspection = repo.Inspection;
        if (repo.UsesMailmap && !(inspection is { Dirty: true } && repo.DirtyAction == "asIs"))
        {
            var first = inspection is not { Dirty: true } ? ""
                : repo.DirtyAction == "commit" ? "commits your uncommitted changes, " : "sets your uncommitted changes aside and puts them back, ";
            return $"RepoZest {first}adds a .mailmap file that credits your addresses, and commits it."
                + (push ? $" Then it pushes normally to {repo.Remote}." : " Nothing is pushed.")
                + " History isn't rewritten, so there is no backup or undo point, and nothing is force-pushed.";
        }
        var what = inspection is null
            ? "rewrite its history"
            : $"credit {inspection.Analysis.ToClaim} commits to you and remove {inspection.AiLines} AI lines";
        if (inspection is { Dirty: true } && repo.DirtyAction == "asIs")
            return $"Nothing is cleaned. RepoZest {(repo.UsesMailmap ? "pushes" : "force-pushes")} {repo.Name} to {repo.Remote} as it is, and your uncommitted changes stay where they are.";
        if (inspection is { Dirty: true })
            what += repo.DirtyAction == "commit" ? ", after committing your uncommitted changes" : ", with your uncommitted changes set aside and put back";
        var text = $"RepoZest will back up {repo.Name} when backups are on, save an undo point, {what}, and check the result.";
        return push
            ? text + $" Then it will force-push every branch and tag to {repo.Remote}. Anyone with a copy will need to fetch the rewritten history."
            : text + " Nothing is pushed.";
    }

    public string DescribeUndo(DateTimeOffset point) =>
        $"Every branch and tag goes back to where it was on {point.ToLocalTime():g}. This changes only this PC: if the clean was pushed, the remote keeps the cleaned history until you push again.";

    public string DescribeCombine(RepoItemViewModel repo) => BackupsEnabled
        ? $"RepoZest will back up {repo.Name}, save an undo point, and combine the branches that changed both here and on the remote."
        : "Backups are off, so only an undo point is saved first (Undo Last Clean restores it). Then your commits that the remote lacks are replayed on top of the remote's, branch by branch, so neither side loses work. If the same lines changed in both places, that branch is put back as it was and you're told which files. Uncommitted changes are set aside and put back. Nothing is pushed.";

    public string DescribeTakeRemote() => BackupsEnabled
        ? "This copy is backed up first, then its branches are moved to the remote's cleaned history. The files stay the same."
        : "Backups are off, so only an undo point is saved first (Undo Last Clean restores it). Then its branches are moved to the remote's cleaned history. The files stay the same.";

    public string DescribeStripLarge() => BackupsEnabled
        ? "RepoZest backs it up first, then removes every file over 95 MB from its entire history and pushes again. Only the backup can bring those files back."
        : "Backups are off, so only an undo point is saved first. RepoZest then removes every file over 95 MB from its entire history and pushes again. Undo Last Clean can bring those files back for 7 days. After that they are gone.";

    public IReadOnlyList<RepoItemViewModel> RunTargets() => Repos.Where(r => r.Included).ToList();

    /// The Mac's Done and Skipped titles.
    static string Titled(RepoItemViewModel repo, CleanResult result)
    {
        var remote = result.Inspection.Origin.Length > 0;
        return !result.Cleaned ? result.Pushed ? "Pushed as is" : remote ? "Left as is, not pushed" : "Left as is on this PC"
            : repo.UsesMailmap ? result.Pushed ? "Credited with .mailmap and pushed" : remote ? "Credited with .mailmap, not pushed" : "Credited with .mailmap on this PC"
            : result.Pushed ? "Pushed" : remote ? "Cleaned, not pushed" : "Cleaned on this PC";
    }

    public async Task<bool> CleanSelectedAsync(bool push, RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return false;
        return await Run(push ? "Cleaning and pushing" : "Cleaning", async ct =>
        {
            repo.ForgetLastResult();
            var (before, secrets, started) = (repo.Inspection, TickedSecrets(repo), DateTimeOffset.Now);
            var asIs = PushedAsIs(repo);
            try
            {
                var result = await Client.CleanAsync(repo.Path, push, true, ct, secrets);
                ClearRunResults();
                Cleaned(repo, result);
                Record(repo, repo.Outcome!, before, result.Cleaned, secrets.Count, started);
            }
            catch (EngineException e) when (IsPushCode(e.Code))
            {
                // The clean itself worked (unless this was a push as is): record it, then say why it isn't on the remote.
                ClearRunResults();
                await PushFailedAfterCleanAsync(repo, e, !asIs, ct);
                Record(repo, e.Message, before, !asIs, asIs ? 0 : secrets.Count, started);
                throw;
            }
            catch (EngineException e) when (e is not EngineExitedException && e.Message.Contains(CombineHint, StringComparison.Ordinal))
            {
                repo.NeedsCombine = true;
                throw;
            }
        }, repo, StopMode.AfterRepository);
    }

    void Cleaned(RepoItemViewModel repo, CleanResult result)
    {
        if (result.Pushed) _pushed.Add(repo.Path);
        repo.Update(result.Inspection, null);
        repo.RemoteGap = null;
        repo.SavedInclude = null; // the engine forgets it after a run, as the Mac does
        repo.Outcome = Titled(repo, result);
        if (!result.Cleaned) return; // "as is" removes nothing, so the scan still stands
        repo.Verified = result.Inspection.Analysis;
        ForgetScan(repo);
    }

    void Pushed(RepoItemViewModel repo, CleanResult sent)
    {
        if (sent.Pushed) _pushed.Add(repo.Path);
        repo.Update(sent.Inspection, null);
        repo.RemoteGap = null;
        repo.SavedInclude = null;
        repo.Outcome = !sent.Pushed ? "Left as is, not pushed" : repo.Verified is null ? "Pushed as is" : "Pushed";
    }

    static bool IsPushCode(string? code) => code is "tooLarge" or "protected" or "auth" or "pushFailed";

    static bool PushedAsIs(RepoItemViewModel repo) => repo.DirtyAction == "asIs" && repo.Inspection is { Dirty: true };

    /// A push that failed after a clean: what was verified stays with the repository, so pushing again reports a clean
    /// push (and can recycle a marked clone). A failed re-read still records the push problem.
    async Task PushFailedAfterCleanAsync(RepoItemViewModel repo, EngineException failure, bool cleaned, CancellationToken ct)
    {
        try
        {
            var now = (await Client.InspectAsync(repo.Path, ct)).Inspection;
            repo.Update(now, null);
            if (cleaned && now.IsClean) repo.Verified = now.Analysis;
        }
        catch (EngineException e) { AppendLog($"{repo.Name}: couldn't read it again: {e.Message}\n"); }
        repo.SetPushProblem(failure.Code!, failure.Message);
        if (cleaned) ForgetScan(repo);   // the secrets are out of the history
    }

    /// "Push Only" and "Push Again": no backup and no rewrite.
    public Task<bool> PushSelectedAsync(RepoItemViewModel? target = null) => Publish("Pushing", (repo, ct) => Client.PushAsync(repo.Path, ct), target);

    public Task<bool> StripLargeFilesAsync(RepoItemViewModel? target = null) => Publish("Stripping files over 95 MB", (repo, ct) => Client.StripLargeFilesAsync(repo.Path, ct), target);

    Task<bool> Publish(string activity, Func<RepoItemViewModel, CancellationToken, Task<CleanResult>> send, RepoItemViewModel? target)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run($"{activity} {repo.Name}", async ct =>
        {
            try
            {
                Pushed(repo, await send(repo, ct));
            }
            catch (EngineException e) when (IsPushCode(e.Code))
            {
                repo.SetPushProblem(e.Code!, e.Message);
                throw;
            }
        }, repo, StopMode.None);
    }

    /// Cleans every repository that needs it, one after another, never pushing. One refusal does not stop the others.
    /// `targets` is the list the confirmation described; without one, whatever is included now.
    /// `pushOnly` pushes each one without cleaning.
    public Task<bool> RunAsync(bool push = false, IReadOnlyList<RepoItemViewModel>? targets = null, bool pushOnly = false) =>
        Run(pushOnly ? "Pushing" : "Cleaning every repository that needs it", async ct =>
        {
            ClearRunResults();
            var failures = new List<string>();
            var list = targets ?? RunTargets();
            var done = 0;
            foreach (var repo in list)
            {
                ct.ThrowIfCancellationRequested();
                if (_stopAfterThis) break;
                var verified = repo.Verified;
                repo.ForgetLastResult();
                if (pushOnly) repo.Verified = verified;   // a push changes no history
                Working(repo, done++, list.Count);
                var (before, secrets, started) = (repo.Inspection, TickedSecrets(repo), DateTimeOffset.Now);
                var asIs = PushedAsIs(repo);
                try
                {
                    var cleaned = false;
                    if (pushOnly) Pushed(repo, await Client.PushAsync(repo.Path, ct));
                    else
                    {
                        var result = await Client.CleanAsync(repo.Path, push && repo.HasRemote, true, ct, secrets);
                        Cleaned(repo, result);
                        cleaned = result.Cleaned;
                    }
                    Record(repo, repo.Outcome!, before, cleaned, cleaned ? secrets.Count : 0, started);
                }
                catch (EngineException e) when (e is not EngineExitedException)
                {
                    if (e.Message.Contains(CombineHint, StringComparison.Ordinal)) repo.NeedsCombine = true;
                    failures.Add($"{repo.Name}: {e.Message}");
                    if (e.Code is "behind" or "rewritten" or "diverged") repo.RemoteGap = e.Code;
                    if (e.Code == "worktrees") repo.HasExtraWorktrees = true;
                    // A push that failed comes after the clean itself worked.
                    var ran = !pushOnly && !asIs && IsPushCode(e.Code);
                    if (IsPushCode(e.Code)) await PushFailedAfterCleanAsync(repo, e, ran, ct);
                    Record(repo, e.Message, before, ran, ran ? secrets.Count : 0, started);
                }
            }
            Finished();
            if (failures.Count > 0) ErrorMessage = string.Join("\n", failures);
        }, stop: StopMode.AfterRepository);

    /// What Undo would throw away, or null when it couldn't be read (the error is shown).
    public async Task<UndoLosses?> UndoLossesAsync(RepoItemViewModel repo)
    {
        UndoLosses? found = null;
        return await Run("Checking what Undo would change", async ct => found = await Client.UndoLossesAsync(repo.Path, ct)) ? found : null;
    }

    /// `force` is "Undo Anyway": only after the window has listed what goes.
    public Task<bool> UndoSelectedAsync(RepoItemViewModel? target = null, bool force = false)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Undoing the last clean", async ct =>
        {
            var result = await Client.UndoAsync(repo.Path, ct, force);
            repo.ForgetLastResult();
            repo.Update(result.Inspection, null);
        }, repo, StopMode.None);
    }

    public Task<bool> CombineSelectedAsync(RepoItemViewModel? target = null)
    {
        var repo = target ?? SelectedRepo;
        if (repo is null) return Task.FromResult(false);
        return Run("Combining with the remote", async ct =>
        {
            var result = await Client.CombineAsync(repo.Path, true, ct);
            repo.NeedsCombine = false;
            repo.ForgetLastResult();
            repo.SavedInclude = null;
            repo.Update(result.Inspection, null);
        }, repo, StopMode.None);
    }

    public async Task<bool> ShowPreviewAsync()
    {
        var repo = SelectedRepo;
        if (repo is null) return false;
        var ok = await Run("Reading the changes", async ct =>
        {
            var result = await Client.PreviewAsync(repo.Path, ct);
            PreviewChanges.Clear();
            MailmapLines = result.Mailmap;
            foreach (var c in result.Mailmap is null ? result.Changes.Take(PreviewLimit) : []) PreviewChanges.Add(c);
            PreviewTitle = $"What Cleaning {repo.Name} Changes";
            PreviewSubtitle = result.Mailmap is { } lines
                ? lines.Count == 0 ? ".mailmap already credits every address." : "History isn't rewritten. These lines are added to .mailmap, then pushed normally."
                : result.Changes.Count == 1 ? "1 commit changes. Every commit after the first change also gets a new hash."
                : $"{result.Changes.Count} commits change. Every commit after the first change also gets a new hash.";
            PreviewMore = result.Mailmap is null && result.Changes.Count > PreviewLimit ? $"Showing the newest {PreviewLimit}." : "";
            CanTrial = result.Mailmap is null && result.Changes.Count > 0;
        });
        if (ok) ShowPreview = true;
        return ok;
    }

    public void ClosePreview() => ShowPreview = false;

    const int PreviewLimit = 500;
    [ObservableProperty] string _previewSubtitle = "";
    [ObservableProperty] string _previewMore = "";
    [ObservableProperty, NotifyPropertyChangedFor(nameof(IsMailmapPreview), nameof(IsRewritePreview))] IReadOnlyList<string>? _mailmapLines;
    [ObservableProperty] bool _canTrial;
    public bool IsMailmapPreview => MailmapLines is not null;
    public bool IsRewritePreview => MailmapLines is null;

    public void DismissError() => ErrorMessage = null;

    public async ValueTask DisposeAsync()
    {
        if (_client is null) return;
        _client.EventReceived -= OnEngineEvent;
        await _client.DisposeAsync();
    }
}
