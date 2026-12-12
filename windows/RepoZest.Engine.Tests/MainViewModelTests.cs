using System.Text.Json;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;

namespace RepoZest.Engine.Tests;

public class MainViewModelTests
{
    const string Alpha = "C:/work/alpha";
    const string Zeta = "C:/work/zeta";

    /// Alpha is clean, zeta needs cleaning; every method the window uses has an answer.
    static (MainViewModel Vm, FakeTransport Fake) Make(Action<Dictionary<string, Func<JsonElement, string[]>>>? change = null)
    {
        var handlers = new Dictionary<string, Func<JsonElement, string[]>>
        {
            ["hello"] = _ => [Samples.Hello],
            ["profiles.get"] = _ => [Samples.Profiles],
            ["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning), (Alpha, Samples.Clean))],
        };
        change?.Invoke(handlers);
        var fake = new FakeTransport();
        fake.Respond(handlers);
        return (new MainViewModel(() => new ServeClient(fake)), fake);
    }

    [Fact]
    public async Task StartingLoadsTheIdentityTheListAndAnySetupProblem()
    {
        var (vm, _) = Make();

        await vm.InitializeAsync();

        Assert.True(vm.Loaded);
        Assert.False(vm.HasError);
        Assert.Equal("Sam Owner", vm.IdentityName);
        Assert.Equal("sam@example.com (Personal)", vm.IdentityDetail);
        Assert.Contains("Backup folder: No backup folder chosen", vm.SetupNotice);
        Assert.Equal(new[] { "alpha", "zeta" }, vm.VisibleRepos.Select(r => r.Name).ToArray());
        Assert.Equal(RepoStatus.NeedsCleaning, vm.Repos.Single(r => r.Name == "zeta").Status);
        Assert.Equal(RepoStatus.Clean, vm.Repos.Single(r => r.Name == "alpha").Status);
        Assert.False(vm.ShowWelcome);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ChoosingABackupFolderSavesItAndClearsTheSetupBar()
    {
        var (vm, fake) = Make(h => h["settings.set"] = _ => ["""{"result":{"backupFolder":"D:/Backups","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""]);
        await vm.InitializeAsync();
        Assert.True(vm.NeedsBackupFolder);

        var ok = await vm.SetBackupFolderAsync("D:/Backups");

        Assert.True(ok);
        Assert.False(vm.NeedsBackupFolder);
        Assert.False(vm.HasSetupNotice);
        Assert.Contains("\"backupFolder\":\"D:/Backups\"", fake.Written.Last(l => l.Contains("settings.set")));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARefusedBackupFolderShowsTheEnginesMessageAndKeepsTheBar()
    {
        var (vm, _) = Make(h => h["settings.set"] = _ => ["""{"error":{"message":"backupFolder must be a full path."}}"""]);
        await vm.InitializeAsync();

        var ok = await vm.SetBackupFolderAsync("backups");

        Assert.False(ok);
        Assert.True(vm.NeedsBackupFolder);
        Assert.Contains("must be a full path", vm.ErrorMessage);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task SavingSettingsSendsEveryKeyAndClearsTheSetupBar()
    {
        var (vm, fake) = Make(h =>
        {
            h["settings.get"] = _ => ["""{"result":{"backupFolder":null,"backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""];
            h["settings.set"] = _ => ["""{"result":{"backupFolder":"D:/B","backupMode":"files","backupsEnabled":true,"keepBackups":3}}"""];
        });
        await vm.InitializeAsync();

        var loaded = await vm.LoadSettingsAsync();
        var ok = await vm.SaveSettingsAsync(new BackupSettings("D:/B", "files", true, 3));

        Assert.Equal("archive", loaded!.BackupMode);
        Assert.True(ok);
        Assert.False(vm.NeedsBackupFolder);
        var sent = fake.Written.Last(l => l.Contains("settings.set"));
        Assert.Contains("\"backupMode\":\"files\"", sent);
        Assert.Contains("\"keepBackups\":3", sent);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AnEmptyListShowsTheWelcome()
    {
        var (vm, _) = Make(h => h["list"] = _ => ["""{"result":{"repos":[]}}"""]);

        await vm.InitializeAsync();

        Assert.True(vm.ShowWelcome);
        Assert.False(vm.ShowNoSelection);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AnEngineThatCannotStartShowsItsMessage()
    {
        var vm = new MainViewModel(() => throw new EngineException("RepoZest could not find its engine."));

        await vm.InitializeAsync();

        Assert.Equal("RepoZest could not find its engine.", vm.ErrorMessage);
        Assert.False(vm.IsBusy);
        Assert.True(vm.Loaded);
    }

    [Fact]
    public async Task SortAndFilterChangeWhatTheListShows()
    {
        var (vm, _) = Make();
        await vm.InitializeAsync();

        vm.SortIndex = 1; // needs attention first
        Assert.Equal(new[] { "zeta", "alpha" }, vm.VisibleRepos.Select(r => r.Name).ToArray());

        vm.SortIndex = 0;
        vm.FilterText = "ALP";
        Assert.Equal(new[] { "alpha" }, vm.VisibleRepos.Select(r => r.Name).ToArray());

        vm.FilterText = "";
        vm.OnlyNeedsCleaning = true;
        Assert.Equal(new[] { "zeta" }, vm.VisibleRepos.Select(r => r.Name).ToArray());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task FilteringKeepsTheSelectionWhileItsRowIsStillShown()
    {
        var (vm, _) = Make();
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        vm.FilterText = "z";
        Assert.Same(vm.Repos.Single(r => r.Name == "zeta"), vm.SelectedRepo);

        vm.FilterText = "alpha";
        Assert.Null(vm.SelectedRepo);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task CleaningShowsEngineEventsAndUpdatesTheRepository()
    {
        var (vm, fake) = Make(h => h["clean"] = _ =>
        [
            """{"event":"status","text":"Backing up"}""",
            """{"event":"progress","done":50,"total":100}""",
            """{"event":"log","text":"Backup saved\n"}""",
            Samples.Result(Zeta, Samples.Clean),
        ]);
        await vm.InitializeAsync();
        var repo = vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        var ok = await vm.CleanSelectedAsync(push: false);

        Assert.True(ok);
        Assert.Contains("Backup saved", vm.LogText);
        Assert.Equal(RepoStatus.Clean, repo.Status);
        Assert.Equal("backup-20261208221117Z.tar", repo.Inspection!.LatestBackup);
        Assert.False(vm.IsBusy);
        Assert.False(vm.ProgressVisible);
        Assert.Contains("\"push\":false", fake.Written.Last());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARefusalToCleanBecauseBothSidesChangedOffersCombine()
    {
        var (vm, _) = Make(h => h["clean"] = _ =>
            [Samples.Error("main changed both here and on the remote. Combine with the remote, then clean.")]);
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        var ok = await vm.CleanSelectedAsync(push: true);

        Assert.False(ok);
        Assert.Contains("Combine with the remote", vm.ErrorMessage);
        Assert.True(vm.ShowCombine);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task StopCancelsTheRunningRequest()
    {
        FakeTransport? fake = null;
        var (vm, f) = Make(h =>
        {
            h["clean"] = _ => []; // never answers on its own
            h["cancel"] = args =>
            {
                fake!.Send("{\"id\":" + args.GetProperty("target").GetInt32() + ",\"error\":{\"message\":\"Stopped.\"}}");
                return ["""{"result":{"canceled":true}}"""];
            };
        });
        fake = f;
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        var cleaning = vm.CleanSelectedAsync(push: false);
        await fake.WaitForWrites(4); // hello, profiles.get, list, clean
        vm.Stop();

        Assert.False(await cleaning);
        Assert.Equal("Stopped.", vm.ErrorMessage);
        Assert.False(vm.IsBusy);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ScanOffersOnlyRepositoriesNotAlreadySaved()
    {
        var (vm, _) = Make(h => h["scan"] = _ => ["""{"result":{"paths":["C:\\work\\zeta","C:/work/gamma"]}}"""]);
        await vm.InitializeAsync();

        var found = await vm.ScanAsync("C:/work");

        Assert.Equal(new[] { "C:/work/gamma" }, found!.ToArray());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task RemoveSendsTheSavedPathAndRefreshesTheList()
    {
        var lists = 0;
        var (vm, fake) = Make(h =>
        {
            h["remove"] = _ => ["""{"result":{"paths":["C:/work/alpha"]}}"""];
            h["list"] = _ => [lists++ == 0
                ? Samples.List((Zeta, Samples.NeedsCleaning), (Alpha, Samples.Clean))
                : Samples.List((Alpha, Samples.Clean))];
        });
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        Assert.True(await vm.RemoveSelectedAsync());

        Assert.Contains("\"paths\":[\"C:/work/zeta\"]", fake.Written.First(l => l.Contains("\"remove\"")));
        Assert.Equal(new[] { "alpha" }, vm.Repos.Select(r => r.Name).ToArray());
        Assert.Null(vm.SelectedRepo);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ConfirmationsStateWhatWillHappen()
    {
        var (vm, _) = Make();
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");

        var clean = vm.DescribeClean(zeta, push: false);
        var push = vm.DescribeClean(zeta, push: true);

        Assert.Contains("Nothing is pushed", clean);
        Assert.Contains("undo point", clean);
        Assert.Contains("force-push every branch and tag to /work/remote.git", push);
        Assert.Equal("Each one gets a safety copy before it changes (a backup when backups are on, and a 7-day undo point). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends.", vm.DescribeRun());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task RunCleansEachRepositoryThatNeedsItAndReportsRefusals()
    {
        var (vm, fake) = Make(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning), ("C:/work/beta", Samples.NeedsCleaning), (Alpha, Samples.Clean))];
            h["clean"] = args => args.GetProperty("path").GetString() == Zeta
                ? new[] { Samples.Result(Zeta, Samples.Clean) }
                : new[] { Samples.Error("Files changed after RepoZest checked this repository, so history was not rewritten.") };
        });
        await vm.InitializeAsync();

        await vm.RunAsync();

        Assert.Equal(2, fake.Written.Count(l => l.Contains("\"method\":\"clean\"")));
        Assert.Equal(RepoStatus.Clean, vm.Repos.Single(r => r.Name == "zeta").Status);
        Assert.Equal(RepoStatus.NeedsCleaning, vm.Repos.Single(r => r.Name == "beta").Status);
        Assert.StartsWith("beta: Files changed", vm.ErrorMessage);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task NothingToRunHasNoConfirmation()
    {
        var (vm, _) = Make(h => h["list"] = _ => [Samples.List((Alpha, Samples.Clean))]);
        await vm.InitializeAsync();

        Assert.Null(vm.DescribeRun());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task PreviewFillsThePageAndBackClosesIt()
    {
        var (vm, _) = Make(h => h["preview"] = _ =>
        [
            """{"result":{"changes":[{"author":"Sam Owner <sam@example.com>","date":"2026-12-08T22:11:15Z","newAuthor":null,"newCommitter":false,"removedFooters":["x"],"removedTrailers":[],"sha":"69b16a36bb3275a9b9cf186f69ca895a5fe373d8","subject":"Ship it"}],"path":"C:/work/zeta"}}""",
        ]);
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        Assert.True(await vm.ShowPreviewAsync());
        Assert.True(vm.ShowPreviewPage);
        Assert.False(vm.ShowDetail);
        Assert.Equal("1 commit would change", vm.PreviewTitle);

        vm.ClosePreview();
        Assert.True(vm.ShowDetail);
        await vm.DisposeAsync();
    }
}
