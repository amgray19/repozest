using CommunityToolkit.Mvvm.ComponentModel;

namespace RepoZest.Engine.ViewModels;

/// One AI tool's share of the history, for the "AI in This History" card.
public sealed record ShareRow(string Tool, string Count, double Percent);

/// Setup Check, the profile and branch pickers, and the AI share card.
public sealed partial class MainViewModel
{
    public IReadOnlyList<SetupItem> SetupItems => _setup;

    public async Task<bool> CheckSetupAsync() =>
        await Run("Checking setup", async ct => ShowSetup((await Client.HelloAsync(ct)).Setup));

    [ObservableProperty] IReadOnlyList<Profile> _profileList = [];
    [ObservableProperty] string _profileButton = "";
    [ObservableProperty] IReadOnlyList<string> _localBranches = [];
    [ObservableProperty, NotifyPropertyChangedFor(nameof(HasShare))] string _shareSummary = "";
    [ObservableProperty] IReadOnlyList<ShareRow> _shareRows = [];
    [ObservableProperty] ShareResult? _share;

    public bool HasShare => ShareSummary.Length > 0;

    /// The saved choice for the selected repository; null means automatic, by folder.
    public string? ProfileChoice { get; private set; }
    string _defaultProfile = "";

    void ClearMore()
    {
        ProfileList = [];
        ProfileButton = "";
        LocalBranches = [];
        ShareSummary = "";
        ShareRows = [];
        Share = null;
        ProfileChoice = null;
    }

    async Task LoadMoreAsync(RepoItemViewModel repo, string? choice)
    {
        var profiles = await _client!.ProfilesGetAsync();
        var share = await _client.ShareAsync(repo.Path);
        if (!ReferenceEquals(repo, SelectedRepo)) return;
        ProfileChoice = choice;
        ProfileList = profiles.Profiles;
        _defaultProfile = profiles.DefaultID ?? "";
        var used = Find(choice) ?? Find(repo.ProfileID) ?? Find(_defaultProfile) ?? profiles.Profiles.FirstOrDefault();
        ProfileButton = used is null ? $"{IdentityName} <{IdentityDetail}>" : $"{used.Label} · {used.Identity.Name} <{used.Identity.Email}>";
        ShareSummary = share.Commits == 0 ? ""
            : $"{share.Percent}% of {(share.Commits == 1 ? "1 commit" : $"{share.Commits} commits")} had an AI tool as author, co-author, or footer.";
        ShareRows = share.ByTool.OrderByDescending(t => t.Value)
            .Select(t => new ShareRow(t.Key, t.Value == 1 ? "1 commit" : $"{t.Value} commits", 100.0 * t.Value / Math.Max(1, share.Commits))).ToList();
        Share = share.Commits == 0 ? null : share;

        Profile? Find(string? id) => profiles.Profiles.FirstOrDefault(p => string.Equals(p.Id, id, StringComparison.OrdinalIgnoreCase));
    }

    /// An empty id goes back to automatic, by folder.
    public async Task SetProfileAsync(string id)
    {
        var repo = SelectedRepo;
        if (repo is null || IsBusy) return;
        if (await Run("Saving the profile", async ct =>
            {
                await Client.SetRepoProfileAsync(repo.Path, id, ct);
                // Only this repository's answer changed, so only it is read again.
                var read = await Client.InspectAsync(repo.Path, ct);
                repo.ProfileID = read.ProfileID;
                repo.Update(read.Inspection, read.Error);
                RefreshVisible();
            }))
            await LoadDetailsAsync();
    }

    public async Task SetBranchAsync(string? branch)
    {
        var repo = SelectedRepo;
        if (repo is null || !CanChooseMethod) return;
        Branches = branch is null ? Branches : [branch];
        var scope = new RepoScope(branch is null ? null : [branch], IncludeTags);
        await Run("Saving how to clean", async ct => await Client.RepoSetAsync(repo.Path, CleanMethod, scope, ct));
        await LoadDetailsAsync();
    }
}
