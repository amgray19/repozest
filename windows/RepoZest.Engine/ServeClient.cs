using System.Collections.Concurrent;
using System.Text.Json;

namespace RepoZest.Engine;

/// One line in, one line out, with the engine on the other end (or a fake in tests).
public interface IServeTransport : IAsyncDisposable
{
    /// Writes `line` followed by a single LF.
    Task WriteLineAsync(string line);

    /// The next stdout line, or null once the engine's stdout has ended.
    Task<string?> ReadLineAsync();

    /// Closes the engine's stdin, which asks it to finish the running request and exit.
    void CloseInput();

    /// What the engine wrote to stderr (the start of it), for error messages.
    string ErrorOutput { get; }
}

/// Speaks the `repozest serve` protocol. Requests run one at a time, in order; cancel goes out at once.
public sealed class ServeClient : IAsyncDisposable
{
    static readonly JsonSerializerOptions Json = new(JsonSerializerDefaults.Web);

    readonly IServeTransport _transport;
    readonly SemaphoreSlim _turn = new(1, 1);
    readonly SemaphoreSlim _writer = new(1, 1);
    readonly ConcurrentDictionary<int, TaskCompletionSource<JsonElement>> _pending = new();
    readonly Task _reader;
    int _lastId;
    int _exited;

    public ServeClient(IServeTransport transport)
    {
        _transport = transport;
        _reader = Task.Run(ReadLoop);
    }

    /// Starts the engine. `enginePath` defaults to <see cref="EngineLocator.Find"/>.
    public static ServeClient Start(string? dataFolder = null, string? enginePath = null) =>
        new(new ProcessTransport(enginePath ?? EngineLocator.Find(), dataFolder));

    /// Raised on the engine's reader thread for events of a request that is waiting for its reply.
    public event Action<EngineEvent>? EventReceived;

    public async Task<HelloResult> HelloAsync(CancellationToken ct = default)
    {
        var hello = await CallAsync<HelloResult>("hello", null, ct).ConfigureAwait(false);
        if (hello.Protocol != 1)
            throw new EngineException($"This engine speaks protocol {hello.Protocol}, but RepoZest needs protocol 1. Update RepoZest.");
        return hello;
    }

    public Task<ListResult> ListAsync(CancellationToken ct = default) => CallAsync<ListResult>("list", null, ct);

    public Task<PathsResult> AddAsync(IEnumerable<string> paths, CancellationToken ct = default) =>
        CallAsync<PathsResult>("add", new { paths = paths.ToArray() }, ct);

    public Task<PathsResult> RemoveAsync(IEnumerable<string> paths, CancellationToken ct = default) =>
        CallAsync<PathsResult>("remove", new { paths = paths.ToArray() }, ct);

    public Task<PathsResult> ScanAsync(string folder, CancellationToken ct = default) =>
        CallAsync<PathsResult>("scan", new { folder }, ct);

    public Task<InspectResult> InspectAsync(string path, CancellationToken ct = default) =>
        CallAsync<InspectResult>("inspect", new { path }, ct);

    public Task RepoSetAsync(string path, string method, RepoScope scope, CancellationToken ct = default)
    {
        // A branch list left out means every branch, so null is never sent.
        var s = new Dictionary<string, object> { ["tags"] = scope.Tags };
        if (scope.Branches is not null) s["branches"] = scope.Branches;
        return CallAsync<JsonElement>("repo.set", new { path, method, scope = s }, ct);
    }

    public Task<ProfilesResult> ProfilesSetAsync(IReadOnlyList<Profile> profiles, string defaultID, CancellationToken ct = default) =>
        CallAsync<ProfilesResult>("profiles.set", new { profiles = JsonSerializer.SerializeToElement(profiles, Json), defaultID }, ct);

    public Task<ProfilesResult> ProfilesClaimAsync(string path, string email, CancellationToken ct = default) =>
        CallAsync<ProfilesResult>("profiles.claim", new { path, email }, ct);

    public Task<RecycleCheck> RecycleCheckAsync(string path, CancellationToken ct = default) =>
        CallAsync<RecycleCheck>("recycle.check", new { path }, ct);

    public Task<CleanResult> PushAsync(string path, CancellationToken ct = default) => CallAsync<CleanResult>("push", new { path }, ct);

    public Task<GitHubAccount> GitHubStatusAsync(CancellationToken ct = default) => CallAsync<GitHubAccount>("github.status", null, ct);

    public Task<GitHubAccount> GitHubSignInAsync(string token, CancellationToken ct = default) => CallAsync<GitHubAccount>("github.signIn", new { token }, ct);

    public Task<DeviceSignIn> GitHubDeviceStartAsync(CancellationToken ct = default) => CallAsync<DeviceSignIn>("github.deviceStart", null, ct);

    public Task<GitHubAccount> GitHubDeviceWaitAsync(CancellationToken ct = default) => CallAsync<GitHubAccount>("github.deviceWait", null, ct);

    public Task<GitHubAccount> GitHubSignOutAsync(CancellationToken ct = default) => CallAsync<GitHubAccount>("github.signOut", null, ct);

    public Task<GitHubInfoResult> GitHubInfoAsync(IEnumerable<string> paths, CancellationToken ct = default) =>
        CallAsync<GitHubInfoResult>("github.info", new { paths = paths.ToArray() }, ct);

    public Task<LocalCopies> GitHubLocalAsync(string? folder = null, CancellationToken ct = default) => CallAsync<LocalCopies>("github.local", new { folder }, ct);

    public Task<AccessCheck> CheckAccessAsync(string path, CancellationToken ct = default) => CallAsync<AccessCheck>("access.check", new { path }, ct);

    public Task<CopiesCheck> CheckCopiesAsync(CancellationToken ct = default) => CallAsync<CopiesCheck>("copies.check", null, ct);

    public Task<GraphNote> GitHubGraphAsync(string path, CancellationToken ct = default) => CallAsync<GraphNote>("github.graph", new { path }, ct);

    public Task<BackupUsageResult> BackupUsageAsync(CancellationToken ct = default) => CallAsync<BackupUsageResult>("backup.usage", null, ct);

    public Task<GitHubListResult> GitHubReposAsync(CancellationToken ct = default) => CallAsync<GitHubListResult>("github.repos", null, ct);

    public Task<CloneResult> GitHubCloneAsync(IEnumerable<string> repos, string folder, CancellationToken ct = default) =>
        CallAsync<CloneResult>("github.clone", new { repos = repos.ToArray(), folder }, ct);

    public Task<GitHubTexts> GitHubTextsAsync(string path, CancellationToken ct = default) => CallAsync<GitHubTexts>("github.texts", new { path }, ct);

    public Task<CleanedTexts> GitHubCleanTextsAsync(string path, CancellationToken ct = default) => CallAsync<CleanedTexts>("github.cleanTexts", new { path }, ct);

    public Task<CleanResult> GitHubPushProtectedAsync(string path, CancellationToken ct = default) => CallAsync<CleanResult>("github.pushProtected", new { path }, ct);

    public Task<ProtectionWarnings> GitHubRestoreProtectionAsync(CancellationToken ct = default) =>
        CallAsync<ProtectionWarnings>("github.restoreProtection", null, ct);

    public Task<CleanResult> TakeRemoteAsync(string path, CancellationToken ct = default) =>
        CallAsync<CleanResult>("takeRemote", new { path, backup = true }, ct);

    public Task<AutoCleanResult> AutoCleanAsync(CancellationToken ct = default) => CallAsync<AutoCleanResult>("autoClean", new { backup = true }, ct);

    public Task SetAutoCleanAsync(string path, bool autoClean, CancellationToken ct = default) =>
        CallAsync<JsonElement>("repo.set", new { path, autoClean }, ct);

    public Task<BackupSettings> AutoCleanAllAsync(bool autoCleanAll, CancellationToken ct = default) =>
        CallAsync<BackupSettings>("settings.set", new { autoCleanAll }, ct);

    public Task<CleanResult> StripLargeFilesAsync(string path, CancellationToken ct = default) =>
        CallAsync<CleanResult>("largeFiles.strip", new { path, backup = true }, ct);

    public Task SetDirtyActionAsync(string path, string dirtyAction, CancellationToken ct = default) =>
        CallAsync<JsonElement>("repo.set", new { path, dirtyAction }, ct);

    public Task<WorktreesResult> WorktreesAsync(string path, bool remove, CancellationToken ct = default) =>
        CallAsync<WorktreesResult>(remove ? "worktrees.remove" : "worktrees.list", new { path }, ct);

    public Task<PreviewResult> PreviewAsync(string path, CancellationToken ct = default) =>
        CallAsync<PreviewResult>("preview", new { path }, ct);

    public Task<CleanResult> CleanAsync(string path, bool push = false, bool backup = true, CancellationToken ct = default, IReadOnlyList<string>? removeSecrets = null) =>
        CallAsync<CleanResult>("clean", new { path, push, backup, removeSecrets = removeSecrets ?? [] }, ct);

    public Task<SafetyResult> SafetyAsync(string path, CancellationToken ct = default) => CallAsync<SafetyResult>("safety.get", new { path }, ct);

    public Task<SafetyResult> HookSetAsync(string path, bool on, CancellationToken ct = default) => CallAsync<SafetyResult>("hook.set", new { path, on }, ct);

    public Task<RestoreResult> RestoreAsync(string path, string folder, CancellationToken ct = default) => CallAsync<RestoreResult>("restore", new { path, folder }, ct);

    public Task<SecretsResult> ScanSecretsAsync(string path, CancellationToken ct = default) => CallAsync<SecretsResult>("secrets.scan", new { path }, ct);

    public Task<ShareResult> ShareAsync(string path, CancellationToken ct = default) => CallAsync<ShareResult>("share", new { path }, ct);

    public Task SetRepoProfileAsync(string path, string profile, CancellationToken ct = default) =>
        CallAsync<JsonElement>("repo.set", new { path, profile }, ct);

    public Task<TrialOutcome> TrialAsync(string path, CancellationToken ct = default) => CallAsync<TrialOutcome>("trial", new { path }, ct);

    public Task<UndoResult> UndoAsync(string path, CancellationToken ct = default, bool force = false) =>
        CallAsync<UndoResult>("undo", new { path, force }, ct);

    public Task<UndoLosses> UndoLossesAsync(string path, CancellationToken ct = default) => CallAsync<UndoLosses>("undo.losses", new { path }, ct);

    public Task SetIncludeAsync(string path, bool include, CancellationToken ct = default) =>
        CallAsync<JsonElement>("repo.set", new { path, include }, ct);

    public Task<RunPlan> RunPlanAsync(IReadOnlyList<string> paths, bool pushOnly, CancellationToken ct = default) =>
        CallAsync<RunPlan>("run.plan", new { paths, pushOnly }, ct);

    public Task<HooksResult> ApplyHooksAsync(bool? on = null, CancellationToken ct = default) =>
        CallAsync<HooksResult>("hooks.apply", on is null ? new { } : (object)new { on }, ct);

    public Task<CombineResult> CombineAsync(string path, bool backup = true, CancellationToken ct = default) =>
        CallAsync<CombineResult>("combine", new { path, backup }, ct);

    public Task<ProfilesResult> ProfilesGetAsync(CancellationToken ct = default) =>
        CallAsync<ProfilesResult>("profiles.get", null, ct);

    public Task<BackupSettings> SettingsGetAsync(CancellationToken ct = default) =>
        CallAsync<BackupSettings>("settings.get", null, ct);

    /// Saves the backup settings given (the others stay as they are) and returns the stored ones. `backupFolder` must be a full path.
    public Task<BackupSettings> SettingsSetAsync(string? backupFolder = null, bool? backupsEnabled = null, string? backupMode = null, int? keepBackups = null, CancellationToken ct = default) =>
        CallAsync<BackupSettings>("settings.set", new { backupFolder, backupsEnabled, backupMode, keepBackups }, ct);

    public Task<BackupSettings> CleaningSetAsync(IReadOnlyList<string> extraAI, bool scanHidden, bool useRemoteAI = true, CancellationToken ct = default) =>
        CallAsync<BackupSettings>("settings.set", new { extraAI, scanHidden, useRemoteAI }, ct);

    public Task<BackupSettings> RefreshAIListAsync(CancellationToken ct = default) => CallAsync<BackupSettings>("ai.refresh", new { }, ct);

    public Task<BackupEstimate> EstimateAsync(IReadOnlyList<string> paths, CancellationToken ct = default) =>
        CallAsync<BackupEstimate>("backup.estimate", new { paths }, ct);

    /// Stops request `target` if it is running. Cancelling the token passed to a method does this for you.
    public async Task<bool> CancelAsync(int target)
    {
        var reply = await RoundTripAsync("cancel", new { target }, default).ConfigureAwait(false);
        return Parse<CancelResult>(reply).Canceled;
    }

    internal sealed record CancelResult(bool Canceled);

    async Task<T> CallAsync<T>(string method, object? args, CancellationToken ct)
    {
        await _turn.WaitAsync(ct).ConfigureAwait(false);
        try
        {
            var reply = await RoundTripAsync(method, args, ct).ConfigureAwait(false);
            return Parse<T>(reply, ct);
        }
        finally
        {
            _turn.Release();
        }
    }

    static T Parse<T>(JsonElement reply, CancellationToken ct = default)
    {
        if (reply.TryGetProperty("error", out var error))
        {
            var message = error.ValueKind == JsonValueKind.Object && error.TryGetProperty("message", out var m)
                && m.ValueKind == JsonValueKind.String ? m.GetString()! : "The engine reported an error.";
            // The engine answers a cancel with "Stopped."; the caller asked for it, so it is not a failure.
            if (ct.IsCancellationRequested && message == "Stopped.") throw new OperationCanceledException(ct);
            var code = error.ValueKind == JsonValueKind.Object && error.TryGetProperty("code", out var c)
                && c.ValueKind == JsonValueKind.String ? c.GetString() : null;
            throw new EngineException(message, code);
        }
        if (!reply.TryGetProperty("result", out var result))
            throw new EngineException("The engine's reply had no result.");
        try
        {
            return result.Deserialize<T>(Json) ?? throw new EngineException("The engine's reply was empty.");
        }
        catch (JsonException e)
        {
            throw new EngineException($"The engine's reply was not in the expected form: {e.Message}");
        }
    }

    async Task<JsonElement> RoundTripAsync(string method, object? args, CancellationToken ct)
    {
        var id = Interlocked.Increment(ref _lastId);
        var waiting = new TaskCompletionSource<JsonElement>(TaskCreationOptions.RunContinuationsAsynchronously);
        _pending[id] = waiting;
        try
        {
            if (Volatile.Read(ref _exited) == 1) throw Exited();
            var request = new Dictionary<string, object?> { ["id"] = id, ["method"] = method };
            if (args is not null) request["params"] = args;
            await WriteAsync(JsonSerializer.Serialize(request)).ConfigureAwait(false);
            // Registered after the write, so a cancel can never reach the engine before its request does.
            using var registration = ct.CanBeCanceled ? ct.Register(() => _ = CancelQuietly(id)) : default;
            return await waiting.Task.ConfigureAwait(false);
        }
        finally
        {
            _pending.TryRemove(id, out _);
        }
    }

    async Task CancelQuietly(int target)
    {
        try { await CancelAsync(target).ConfigureAwait(false); }
        catch (EngineException) { /* the engine is gone or refused; the request's own reply says which */ }
    }

    async Task WriteAsync(string line)
    {
        await _writer.WaitAsync().ConfigureAwait(false);
        try
        {
            await _transport.WriteLineAsync(line).ConfigureAwait(false);
        }
        catch (Exception e) when (e is IOException or ObjectDisposedException or InvalidOperationException)
        {
            throw Exited();
        }
        finally
        {
            _writer.Release();
        }
    }

    EngineExitedException Exited()
    {
        var detail = _transport.ErrorOutput.Trim();
        return new EngineExitedException(detail.Length == 0
            ? "The RepoZest engine stopped unexpectedly."
            : "The RepoZest engine stopped unexpectedly: " + detail);
    }

    async Task ReadLoop()
    {
        try
        {
            while (await _transport.ReadLineAsync().ConfigureAwait(false) is { } line) Dispatch(line);
        }
        catch (Exception)
        {
            // A broken pipe means the same as the engine ending: every waiting request is failed below.
        }
        Volatile.Write(ref _exited, 1);
        foreach (var waiting in _pending.Values) waiting.TrySetException(Exited());
    }

    void Dispatch(string line)
    {
        JsonDocument doc;
        try { doc = JsonDocument.Parse(line); }
        catch (JsonException) { return; } // A line that is not JSON belongs to no request.

        using (doc)
        {
            var root = doc.RootElement;
            if (root.ValueKind != JsonValueKind.Object) return;
            if (!root.TryGetProperty("id", out var idElement) || idElement.ValueKind != JsonValueKind.Number
                || !idElement.TryGetInt32(out var id)) return;
            if (!_pending.TryGetValue(id, out var waiting)) return;

            if (root.TryGetProperty("event", out var kind))
            {
                var e = ReadEvent(id, kind, root);
                if (e is null) return;
                try { EventReceived?.Invoke(e); }
                catch (Exception) { /* a faulty listener must not end the reader */ }
                return;
            }
            waiting.TrySetResult(root.Clone());
        }
    }

    static EngineEvent? ReadEvent(int id, JsonElement kind, JsonElement root)
    {
        string Text() => root.TryGetProperty("text", out var s) && s.ValueKind == JsonValueKind.String ? s.GetString()! : "";
        switch (kind.ValueKind == JsonValueKind.String ? kind.GetString() : null)
        {
            case "log": return new LogEvent(id, Text());
            case "status": return new StatusEvent(id, Text());
            case "progress":
                long done = root.TryGetProperty("done", out var d) && d.ValueKind == JsonValueKind.Number && d.TryGetInt64(out var dv) ? dv : 0;
                long? total = root.TryGetProperty("total", out var t) && t.ValueKind == JsonValueKind.Number && t.TryGetInt64(out var tv) ? tv : null;
                return new ProgressEvent(id, done, total);
            default: return null;
        }
    }

    /// Closes stdin so the engine finishes what it is doing and exits. It is never killed: a clean may be running.
    public async ValueTask DisposeAsync()
    {
        _transport.CloseInput();
        await Task.WhenAny(_reader, Task.Delay(TimeSpan.FromSeconds(10))).ConfigureAwait(false);
        await _transport.DisposeAsync().ConfigureAwait(false);
    }
}
