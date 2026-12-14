namespace RepoZest.Engine.ViewModels;

public sealed record RunResultRow(string Name, string Outcome, DateTimeOffset At, string Path, int Trailers, int Footers, int Claimed,
    int Kept, int SecretsRemoved, string? Backup, DateTimeOffset Started)
{
    public string Line => $"{Name}: {Outcome}";
}

/// An address found in the list's history that looks like the user's, and a repository it was found in.
public sealed record AddressRow(string Email, string Line, string RepoPath);

/// Last Run Results, and Find My Other Addresses.
public sealed partial class MainViewModel
{
    readonly List<RunResultRow> _runResults = [];
    public IReadOnlyList<RunResultRow> RunResults => _runResults;
    public bool HasRunResults => _runResults.Count > 0;
    /// A rewrite reached a remote, so collaborators have something to do.
    public bool RunPushedRewrite => _runResults.Any(r => r.Outcome == "Pushed");

    void ClearRunResults()
    {
        _runResults.Clear();
        OnPropertyChanged(nameof(HasRunResults));
    }

    /// `before` is what the repository held going in; its counts are reported only when it was cleaned.
    void Record(RepoItemViewModel repo, string outcome, Inspection? before, bool cleaned, int secretsRemoved, DateTimeOffset started)
    {
        var was = cleaned ? before?.Analysis : null;
        var backup = cleaned && repo.Inspection?.LatestBackup is { } latest && latest != before?.LatestBackup ? latest : null;
        _runResults.Add(new RunResultRow(repo.Name, outcome, DateTimeOffset.Now, repo.Path, was?.Trailers ?? 0, was?.Footers ?? 0, was?.ToClaim ?? 0,
            before?.KeptContributors ?? 0, secretsRemoved, backup, started));
        _ranSomething = true;
        OnPropertyChanged(nameof(HasRunResults));
    }

    /// The Mac's report: Markdown to read, or CSV for a spreadsheet.
    public string RunReport(bool csv = false)
    {
        var lines = new List<string>();
        if (csv)
        {
            static string Q(string s) => "\"" + s.Replace("\"", "\"\"") + "\"";
            static string Iso(DateTimeOffset t) => t.UtcDateTime.ToString("yyyy-MM-dd'T'HH:mm:ss'Z'", System.Globalization.CultureInfo.InvariantCulture);
            lines.Add("repository,path,outcome,ai_trailers_removed,ai_footers_removed,commits_credited,others_kept,secrets_removed,backup,started,finished");
            lines.AddRange(_runResults.Select(r => string.Join(",", Q(r.Name), Q(r.Path), Q(r.Outcome), r.Trailers, r.Footers, r.Claimed, r.Kept,
                r.SecretsRemoved, Q(r.Backup ?? ""), Iso(r.Started), Iso(r.At))));
        }
        else
        {
            var now = DateTime.Now.ToString("MMMM d, yyyy 'at' h:mm tt", System.Globalization.CultureInfo.GetCultureInfo("en-US"));
            var count = _runResults.Count == 1 ? "1 repository" : $"{_runResults.Count} repositories";
            lines.AddRange(["# RepoZest run report", "", $"{now}, {count}.", "",
                "| Repository | Outcome | AI trailers removed | AI footers removed | Commits credited to you | Others kept | Secrets removed | Backup |",
                "|---|---|---|---|---|---|---|---|"]);
            // A refusal's message can hold line breaks and pipes, which would break the table.
            static string Cell(string s) => s.ReplaceLineEndings(" ").Replace("|", "\\|");
            lines.AddRange(_runResults.Select(r => $"| {Cell(r.Name)} | {Cell(r.Outcome)} | {r.Trailers} | {r.Footers} | {r.Claimed} | {r.Kept} | {r.SecretsRemoved} | {r.Backup ?? "none"} |"));
        }
        return string.Join("\r\n", lines) + "\r\n";
    }

    /// The engine marks each author that looks like you; this only gathers them across the list.
    public async Task<IReadOnlyList<AddressRow>?> FindAddressesAsync()
    {
        var found = new Dictionary<string, AddressRow>(StringComparer.OrdinalIgnoreCase);
        var ok = await Run("Looking for your other addresses", async ct =>
        {
            foreach (var repo in Repos.Where(r => r.Inspection is not null).ToList())
            {
                Activity = $"Looking in {repo.Name}";
                var result = await Client.InspectAsync(repo.Path, ct);
                foreach (var a in result.Inspection.Analysis.Authors.Where(a => a.LikelyYou))
                    found.TryAdd(a.Email, new AddressRow(a.Email, a.Line, repo.Path));
            }
        });
        return ok ? found.Values.ToList() : null;
    }

    /// The AI list decides what counts as cleaned, so every repository is read again.
    public Task<bool> SaveCleaningAsync(IReadOnlyList<string> extraAI, bool scanHidden, bool useRemoteAI = true) =>
        Run("Saving settings", async ct =>
        {
            await Client.CleaningSetAsync(extraAI, scanHidden, useRemoteAI, ct);
            if (useRemoteAI) await Client.RefreshAIListAsync(ct);
            ApplyList((await Client.ListAsync(ct)).Repos);
        });

    /// What collaborators run after a force-push, ready to paste into a message.
    public string CollaboratorNote
    {
        get
        {
            var pushed = _runResults.Where(r => r.Outcome == "Pushed").Select(r => r.Name).ToList();
            var what = pushed.Count == 0 ? "the repository" : string.Join(", ", pushed);
            return $"I rewrote the history of {what} to fix commit authors. If you have a clone, save any work you haven't pushed, then run:\r\n\r\n"
                + "    git fetch origin\r\n    git reset --hard origin/<your branch>\r\n\r\nOr delete your copy and clone it again.";
        }
    }

    public int NeedingCleaning => Needing.Count();

    public IReadOnlyList<string> NeedingNames() => Needing.Select(r => r.Name).ToList();

    /// As the Mac's tray: uncommitted changes don't make a repository clean.
    IEnumerable<RepoItemViewModel> Needing => Repos.Where(r => r.Inspection is { IsClean: false } && !r.NotYours && r.OlderThan is null);

    bool _ranSomething;

    /// True once after a run, so it is announced once.
    public bool TookRun()
    {
        var ran = _ranSomething;
        _ranSomething = false;
        return ran;
    }

    bool _stopAfterThis;

    public bool IsSelectedIncluded => SelectedRepo?.IsTicked == true;

    public void SetIncluded(bool on)
    {
        if (SelectedRepo is { } repo && repo.IsTicked != on) _ = SetIncludedAsync(repo, on);
    }

    /// The confirm dialog's line about the backups, in the Mac's words; empty when there is nothing to copy.
    public async Task<string> DescribeBackupsAsync(string? link, IReadOnlyList<string>? rewrites = null)
    {
        var paths = rewrites ?? RunTargets().Where(r => !r.UsesMailmap && !r.PushesAsIs).Select(r => r.Path).ToList(); // only rewrites are backed up
        if (paths.Count == 0 || _client is null || BackupFolder.Length == 0) return "";
        try { return EstimateText(await _client.EstimateAsync(paths), PathText.NameOf(BackupFolder), link); }
        catch (EngineException) { return ""; } // the run itself reports what is wrong
    }

    public static string EstimateText(BackupEstimate e, string folder, string? link)
    {
        if (e.Bytes <= 0) return "";
        var over = !e.Remote ? "" : link is null ? " over the network" : $" over {link}";
        var text = $"Backups copy {Size(e.Bytes)} to {folder}{over}.";
        if (e.BytesPerSecond is not { } speed || speed <= 0)
        {
            text += " The first backup measures the speed, so later runs can say how long they'll take.";
            if (e.Remote && link == "Wi-Fi" && e.Bytes > 2_000_000_000) text += "\nThat much over Wi-Fi can take a long time.";
            return text;
        }
        var seconds = e.Bytes / speed;
        text += $"\nEstimated time at the last measured {Size((long)speed)} per second: {Rough(seconds)}";
        if (seconds > 300)
            text += "\n" + (e.Remote && link == "Wi-Fi" ? "Plug in Ethernet to make it faster, or back up to a folder on this PC in Settings > Backups."
                                                      : "Choose a faster backup folder in Settings > Backups to shorten it.");
        return text;
    }

    static string Size(long bytes) => bytes >= 1_000_000_000 ? $"{bytes / 1e9:0.#} GB" : bytes >= 1_000_000 ? $"{bytes / 1e6:0.#} MB" : $"{Math.Max(1, bytes / 1000)} KB";

    static string Rough(double seconds) =>
        seconds < 60 ? "under a minute" : seconds < 3600 ? $"about {Math.Round(seconds / 60):0} min" : $"about {seconds / 3600:0.#} hours";

    public Task<bool> ClaimAllAsync(IReadOnlyList<AddressRow> picks) =>
        Run("Adding your addresses", async ct =>
        {
            foreach (var pick in picks) ShowProfile(await Client.ProfilesClaimAsync(pick.RepoPath, pick.Email, ct));
            ApplyList((await Client.ListAsync(ct)).Repos);
        });
}
