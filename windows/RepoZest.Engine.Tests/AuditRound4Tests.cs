using System.Text.Json;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using static RepoZest.Engine.Tests.MainViewModelTests;
using static RepoZest.Engine.Tests.Samples;

namespace RepoZest.Engine.Tests;

public class AuditRound4Tests
{
    const string Zeta = "C:/work/zeta", Alpha = "C:/work/alpha";

    const string PushRefused = """{"error":{"message":"Sign in failed.","code":"auth"}}""";

    static string Inspect(string path, string inspection) =>
        $$$"""{"result":{"path":"{{{path}}}","inspection":{{{inspection}}},"undoPoint":null,"choices":null}}""";

    static string CleanReply(string path) =>
        $$$"""{"result":{"path":"{{{path}}}","inspection":{{{Samples.Clean}}},"pushed":true,"cleaned":false}}""";

    static async Task<(MainViewModel Vm, FakeTransport Fake)> Started(Action<Dictionary<string, Func<JsonElement, string[]>>> change)
    {
        var made = Make(change);
        await made.Vm.InitializeAsync();
        return made;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task AFailedPushIsRecordedAndARetryReportsAVerifiedPush(bool run)
    {
        var (vm, _) = await Started(h =>
        {
            h["repo.inspect"] = h["inspect"] = _ => [Inspect(Zeta, Samples.Clean)];
            h["clean"] = _ => [PushRefused];
            h["push"] = _ => [CleanReply(Zeta)];
        });
        var repo = vm.Repos.Single(r => r.Path == Zeta);

        if (run) await vm.RunAsync(push: true, targets: [repo]);
        else await vm.CleanSelectedAsync(true, repo);
        Assert.True(vm.HasRunResults);
        Assert.NotNull(repo.Verified);

        if (run) await vm.RunAsync(targets: [repo], pushOnly: true);
        else await vm.PushSelectedAsync(repo);
        Assert.Equal("Pushed", repo.Outcome);
    }

    [Fact]
    public async Task ARereadThatFailsDoesNotEndTheRun()
    {
        var (vm, fake) = await Started(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning), (Alpha, Samples.NeedsCleaning))];
            h["inspect"] = _ => ["""{"error":{"message":"gone"}}"""];
            h["clean"] = _ => [PushRefused];
        });

        await vm.RunAsync(push: true, targets: vm.Repos.ToList());

        Assert.Equal(2, fake.Written.Count(l => l.Contains("\"clean\"")));
        Assert.All(vm.Repos, r => Assert.True(r.PushFailed));
        Assert.Contains("Sign in failed.", vm.ErrorMessage);
    }

    [Fact]
    public void ARepositoryThatCanNoLongerBeReadIsNotDone()
    {
        var repo = new RepoItemViewModel(Zeta) { Outcome = "Pushed" };

        repo.Update(null, "not available");

        Assert.False(repo.IsDone);
        Assert.True(repo.IsStopped);
    }

    [Fact]
    public async Task SavingSettingsKeepsTheEnginesWordOnTheBackupFolder()
    {
        var down = false;
        var (vm, _) = await Started(h =>
        {
            h["hello"] = _ => [down
                ? """{"result":{"protocol":1,"version":"1","platform":"windows","setup":[{"id":"backups","kind":"backups","title":"Backup folder","detail":"E:\\ is not connected","ok":false}]}}"""
                : Samples.Hello];
            h["settings.set"] = _ => ["""{"result":{"backupFolder":"E:/B","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""];
        });
        down = true;

        await vm.SaveSettingsAsync(new BackupSettings("E:/B", "archive", true, 0));

        Assert.Equal(@"E:\ is not connected", vm.BackupNote);
        Assert.True(vm.NeedsBackupFolder);
    }

    [Fact]
    public async Task AHookToggleDuringAJobPutsTheSwitchBack()
    {
        var (vm, fake) = await Started(h => h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning))]);
        vm.SelectedRepo = vm.Repos[0];
        var raised = new List<string?>();
        vm.PropertyChanged += (_, e) => raised.Add(e.PropertyName);
        vm.IsBusy = true;

        await vm.SetHookAsync(true);

        Assert.Contains(nameof(vm.HookInstalled), raised);
        Assert.False(vm.CanSetHook);
        Assert.DoesNotContain(fake.Written, l => l.Contains("hook.set"));
    }

    [Fact]
    public async Task OneRepositoryThatCannotBeAskedDoesNotStopTheOthers()
    {
        var (vm, fake) = await Started(h =>
        {
            h["access.check"] = _ => ["""{"error":{"message":"not a Git repository"}}"""];
            h["copies.check"] = _ => ["""{"result":{"older":{}}}"""];
        });

        await vm.CheckRemotesAsync();

        Assert.Equal(vm.Repos.Count(r => r.HasRemote), fake.Written.Count(l => l.Contains("access.check")));
        Assert.Contains(fake.Written, l => l.Contains("copies.check"));
    }

    const string WorkId = "9D1C4B7A-0000-4000-8000-000000000001";

    static readonly string TwoProfiles = Samples.Profiles.Replace("\"setRepoEmail\":false}]",
        "\"setRepoEmail\":false},{\"aliases\":[],\"folders\":[],\"id\":\"" + WorkId + "\",\"identity\":{\"email\":\"w@example.com\",\"name\":\"Sam Work\"},\"label\":\"Work\",\"setRepoEmail\":false}]");

    [Fact]
    public async Task AFilterOnADeletedProfileGoesBackToAll()
    {
        var (vm, _) = await Started(h =>
        {
            h["profiles.get"] = _ => [TwoProfiles];
            h["profiles.claim"] = _ => [Samples.Profiles];
        });
        vm.SetFilter(6, WorkId);
        Assert.Empty(vm.VisibleRepos);

        await vm.ClaimAsync("x@example.com", vm.Repos[0]);

        Assert.Equal(0, vm.FilterIndex);
        Assert.Equal(2, vm.VisibleRepos.Count);
    }

    [Fact]
    public async Task TheProfileButtonShowsTheProfileTheEngineResolved()
    {
        var (vm, _) = await Started(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning)).Replace("\"path\":", "\"profileID\":\"" + WorkId + "\",\"path\":")];
            h["profiles.get"] = _ => [TwoProfiles];
            h["inspect"] = _ => [Inspect(Zeta, Samples.NeedsCleaning)];
            h["safety.get"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","hook":"none","hookReason":null,"branches":[],"backups":[]}}"""];
            h["share"] = _ => ["""{"result":{"commits":0,"aiCommits":0,"percent":0,"byTool":{},"months":[]}}"""];
        });
        vm.SelectedRepo = vm.Repos[0];

        await vm.LoadDetailsAsync();

        Assert.StartsWith("Work", vm.ProfileButton);
    }

    [Fact]
    public async Task AStoppedCloneListsAndMarksTheCopiesThatFinished()
    {
        MainViewModel? model = null;
        var cloned = false;
        var (vm, _) = await Started(h =>
        {
            h["list"] = _ => [cloned ? Samples.List((Zeta, Samples.NeedsCleaning), ("C:/clones/first", Samples.NeedsCleaning)) : Samples.List((Zeta, Samples.NeedsCleaning))];
            h["cancel"] = _ => ["""{"result":{"canceled":true,"reason":null}}"""];
            h["github.clone"] = _ =>
            {
                cloned = true;
                model!.Stop();
                return [Samples.Error("Stopped.")];
            };
        });
        model = vm;

        await vm.CloneAsync(["sam/first", "sam/second"], @"C:\clones", recycle: true);

        Assert.Contains(vm.Repos, r => r.Path == "C:/clones/first");
        Assert.Equal(["C:/clones/first"], vm.RecycleAfterPush);
    }
}
