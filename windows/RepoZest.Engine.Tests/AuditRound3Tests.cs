using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using static RepoZest.Engine.Tests.MainViewModelTests;

namespace RepoZest.Engine.Tests;

public class AuditRound3Tests
{
    const string Zeta = "C:/work/zeta";
    const string Alpha = "C:/work/alpha";

    static RepoItemViewModel Named(MainViewModel vm, string name) => vm.Repos.Single(r => r.Name == name);

    [Fact]
    public async Task ARecheckNamesWhatWasCleanAndIsNotNow()
    {
        var alpha = Samples.Clean;
        var (vm, _) = Make(h => h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning), (Alpha, alpha))]);
        await vm.InitializeAsync();
        Assert.Null(await vm.CheckAgainAsync()); // zeta needed cleaning already

        alpha = Samples.NeedsCleaning;

        Assert.Equal(("1 repository needs cleaning again", "New AI co-author lines or commits to claim in alpha."), await vm.CheckAgainAsync());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task TheScheduleSwitchNeedsTheRecheckAndAnIdleWindow()
    {
        var (vm, _) = Make();
        await vm.InitializeAsync();
        vm.SelectedRepo = Named(vm, "zeta");
        Assert.False(vm.CanSchedule);
        Assert.EndsWith("Needs Check the list again turned on in Settings > General.", vm.ScheduleNote);

        vm.RecheckOn = true;
        Assert.True(vm.CanSchedule);
        Assert.EndsWith("nothing is pushed for you.", vm.ScheduleNote);

        vm.IsBusy = true;
        Assert.False(vm.CanSchedule);
        await vm.DisposeAsync();
    }

    static async Task<(MainViewModel, FakeTransport)> Marked(string clean, string? reason = null)
    {
        var (vm, fake) = Make(h =>
        {
            h["clean"] = _ => [clean];
            h["recycle.check"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","reason":{{{(reason is null ? "null" : $"\"{reason}\"")}}}}}"""];
            h["remove"] = _ => ["""{"result":{"paths":[]}}"""];
        });
        await vm.InitializeAsync();
        vm.MarkRecycle([Zeta]);
        await vm.CleanSelectedAsync(push: true, Named(vm, "zeta"));
        return (vm, fake);
    }

    [Fact]
    public async Task AMarkedCloneIsRecycledOnlyWhenTheEngineFindsNothingOfItsOwn()
    {
        var (vm, _) = await Marked(Samples.Result(Zeta, Samples.Clean, pushed: true), "HEAD has commits that aren't on the remote");
        var sent = new List<string>();

        await vm.RecycleReadyAsync(p => { sent.Add(p); return true; });

        Assert.Empty(sent);
        Assert.Contains("the local copy was kept", vm.LogText);
        Assert.Empty(vm.ReadyToRecycle());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARecycleIsTriedOncePerPush()
    {
        var (vm, fake) = await Marked(Samples.Result(Zeta, Samples.Clean, pushed: true));
        var tries = 0;

        await vm.RecycleReadyAsync(_ => { tries++; return false; });
        await vm.RecycleReadyAsync(_ => { tries++; return true; });

        Assert.Equal(1, tries);
        Assert.Equal(1, fake.Written.Count(l => l.Contains("recycle.check")));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task APushWithoutAVerifiedCleanRecyclesNothing()
    {
        // "As is": pushed, but nothing cleaned or checked.
        var (vm, _) = await Marked(Samples.Result(Zeta, Samples.Clean, pushed: true).Replace("\"pushed\":true", "\"pushed\":true,\"cleaned\":false"));

        Assert.Empty(vm.ReadyToRecycle());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task TheRunReportHasTheMacsColumns()
    {
        var (vm, _) = await Marked(Samples.Result(Zeta, Samples.Clean, pushed: true));

        var md = vm.RunReport();
        Assert.Contains("| Repository | Outcome | AI trailers removed | AI footers removed | Commits credited to you | Others kept | Secrets removed | Backup |", md);
        Assert.Contains("| zeta | Pushed | 1 | 1 | 1 | 1 | 0 | backup-20261208221117Z.tar |", md);
        Assert.Contains($"\"zeta\",\"{Zeta}\",\"Pushed\",1,1,1,1,0,\"backup-20261208221117Z.tar\",", vm.RunReport(csv: true));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARefusedSettingsSaveSaysWhatWasAlreadySaved()
    {
        var (vm, _) = Make(h =>
        {
            h["settings.set"] = _ => ["""{"result":{"backupFolder":"D:/Backups","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""];
            h["profiles.set"] = _ => [Samples.Error("Each profile needs a name and an email.")];
        });
        await vm.InitializeAsync();

        Assert.False(await vm.SaveDialogAsync(new BackupSettings("D:/Backups", "archive", true, 0), null, null, null, ([], "x")));

        Assert.Contains("Already saved: Backups.", vm.ErrorMessage);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARepositoryThatCannotBeInspectedStillOffersItsBackups()
    {
        var (vm, _) = Make(h =>
        {
            h["inspect"] = _ => [Samples.Error("zeta is not a Git repository")];
            h["safety.get"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","hook":"none","hookReason":null,"branches":[],"backups":[{"name":"b.tar","path":"D:/b.tar","date":null}]}}"""];
        });
        await vm.InitializeAsync();
        vm.SelectedRepo = Named(vm, "zeta");

        await vm.LoadDetailsAsync();

        Assert.True(vm.HasBackups);
        Assert.Contains("not a Git repository", vm.ErrorMessage);
        await vm.DisposeAsync();
    }
}
