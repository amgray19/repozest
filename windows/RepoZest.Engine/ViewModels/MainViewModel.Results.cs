namespace RepoZest.Engine.ViewModels;

public sealed record RunResultRow(string Name, string Outcome, DateTimeOffset At)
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

    void ClearRunResults()
    {
        _runResults.Clear();
        OnPropertyChanged(nameof(HasRunResults));
    }

    void Record(RepoItemViewModel repo, string outcome)
    {
        _runResults.Add(new RunResultRow(repo.Name, outcome, DateTimeOffset.Now));
        _ranSomething = true;
        OnPropertyChanged(nameof(HasRunResults));
    }

    public string RunReport() =>
        "RepoZest run report\r\n" + string.Join("\r\n", _runResults.Select(r => $"{r.At:yyyy-MM-dd HH:mm}  {r.Line}")) + "\r\n";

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
    public Task<bool> SaveCleaningAsync(IReadOnlyList<string> extraAI, bool scanHidden) =>
        Run("Saving settings", async ct =>
        {
            await Client.CleaningSetAsync(extraAI, scanHidden, ct);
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

    public int NeedingCleaning => Repos.Count(r => r.Status == RepoStatus.NeedsCleaning);

    bool _ranSomething;

    /// True once after a run, so it is announced once.
    public bool TookRun()
    {
        var ran = _ranSomething;
        _ranSomething = false;
        return ran;
    }

    bool _stopAfterThis;

    /// Ctrl+.: a run stops once the current repository is finished; nothing is cut off mid-rewrite.
    public void StopAfterThisRepository() => _stopAfterThis = true;

    public bool IsSelectedIncluded => SelectedRepo?.Included == true;

    public void SetIncluded(bool on)
    {
        if (SelectedRepo is not { } repo || repo.Included == on) return;
        repo.SetIncluded(on);
        OnPropertyChanged(nameof(Runnable));
        OnPropertyChanged(nameof(RunText));
        OnPropertyChanged(nameof(CanRun));
    }

    public Task<bool> ClaimAllAsync(IReadOnlyList<AddressRow> picks) =>
        Run("Adding your addresses", async ct =>
        {
            foreach (var pick in picks) ShowProfile(await Client.ProfilesClaimAsync(pick.RepoPath, pick.Email, ct));
            ApplyList((await Client.ListAsync(ct)).Repos);
        });
}
