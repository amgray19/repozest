using System.Text.Json;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;

namespace RepoZest.Engine.Tests;

public class MainViewModelTests
{
    const string Alpha = "C:/work/alpha";
    const string Zeta = "C:/work/zeta";

    /// Alpha is clean, zeta needs cleaning; every method the window uses has an answer.
    internal static (MainViewModel Vm, FakeTransport Fake) Make(Action<Dictionary<string, Func<JsonElement, string[]>>>? change = null)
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

    /// What the engine says once a folder that works is saved.
    static readonly string HelloWithFolder = Samples.Hello.Replace("\"kind\":\"backups\",\"ok\":false", "\"kind\":\"backups\",\"ok\":true");

    [Fact]
    public async Task ChoosingABackupFolderSavesItAndClearsTheSetupBar()
    {
        Dictionary<string, Func<JsonElement, string[]>> engine = [];
        var (vm, fake) = Make(h => (engine = h)["settings.set"] = _ => ["""{"result":{"backupFolder":"D:/Backups","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""]);
        await vm.InitializeAsync();
        Assert.True(vm.NeedsBackupFolder);
        engine["hello"] = _ => [HelloWithFolder];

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
        Dictionary<string, Func<JsonElement, string[]>> engine = [];
        var (vm, fake) = Make(h =>
        {
            engine = h;
            h["settings.get"] = _ => ["""{"result":{"backupFolder":null,"backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""];
            h["settings.set"] = _ => ["""{"result":{"backupFolder":"D:/B","backupMode":"files","backupsEnabled":true,"keepBackups":3}}"""];
        });
        await vm.InitializeAsync();

        engine["hello"] = _ => [HelloWithFolder];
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
            h["preview"] = _ => []; // never answers on its own
            h["cancel"] = args =>
            {
                fake!.Send("{\"id\":" + args.GetProperty("target").GetInt32() + ",\"error\":{\"message\":\"Stopped.\"}}");
                return ["""{"result":{"canceled":true}}"""];
            };
        });
        fake = f;
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        var reading = vm.ShowPreviewAsync();
        await fake.WaitForWrites(4); // hello, profiles.get, list, preview
        vm.Stop();

        Assert.False(await reading);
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
        var (vm, _) = Make(h => h["run.plan"] = _ => [Plan("rewrite", forcePushes: 1, safetyCopies: 1)]);
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");

        var clean = vm.DescribeClean(zeta, push: false);
        var push = vm.DescribeClean(zeta, push: true);

        Assert.Contains("Nothing is pushed", clean);
        Assert.Contains("undo point", clean);
        Assert.Contains("force-push every branch and tag to /work/remote.git", push);
        var plan = await vm.PlanRunAsync(vm.RunTargets(), false);
        Assert.Equal("Each one gets a safety copy before it changes (a backup and a 7-day undo point). Force-pushing replaces its branches and tags on the remote, and nothing asks again until the run ends.", MainViewModel.PlanIntro(plan!));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ConfirmationsPromiseNoBackupWhenBackupsAreOff()
    {
        var (vm, _) = Make();
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");
        string[] Texts() => [vm.DescribeStripLarge(), vm.DescribeTakeRemote(), vm.DescribeCombine(zeta)];

        vm.BackupsEnabled = true;
        Assert.All(Texts(), t => Assert.DoesNotContain("Backups are off", t));
        vm.BackupsEnabled = false;
        Assert.All(Texts(), t => Assert.StartsWith("Backups are off, so only an undo point is saved first", t));
        Assert.Contains("for 7 days", vm.DescribeStripLarge());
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

        Assert.Empty(vm.RunTargets()); // the window asks for no plan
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
        Assert.StartsWith("1 commit changes.", vm.PreviewSubtitle);

        vm.ClosePreview();
        Assert.True(vm.ShowDetail);
        await vm.DisposeAsync();
    }

    static string Fail(string code) => "{\"error\":{\"message\":\"Refused.\",\"code\":\"" + code + "\"}}";

    /// Zeta with nobody else's commits, on GitHub.
    static readonly string OnGitHub = Samples.NeedsCleaning.Replace("\"kept\"", "\"you\"").Replace("/work/remote.git", "https://github.com/sam/zeta.git");

    static RepoItemViewModel Named(MainViewModel vm, string name) => vm.Repos.Single(r => r.Name == name);

    [Fact]
    public async Task RunSendsTheSecretsTickedForEachRepository()
    {
        var (vm, fake) = Make(h =>
        {
            h["secrets.scan"] = _ => ["""{"result":{"path":"C:/work/zeta","findings":[{"id":"k1","kind":"token","label":"Key","path":"a.txt","preview":"sk-..."},{"id":"k2","kind":"file","label":"Env file","path":".env","preview":""}]}}"""];
            h["clean"] = _ => [Samples.Result(Zeta, Samples.Clean)];
        });
        await vm.InitializeAsync();
        vm.SelectedRepo = Named(vm, "zeta");
        await vm.ScanSecretsAsync();
        vm.Secrets![1].Remove = false;
        vm.SelectedRepo = Named(vm, "alpha");
        Assert.Null(vm.Secrets);
        vm.SelectedRepo = Named(vm, "zeta");
        Assert.False(vm.Secrets![1].Remove);
        vm.SelectedRepo = Named(vm, "alpha");

        await vm.RunAsync();

        Assert.Contains("\"removeSecrets\":[\"k1\"]", fake.Written.Single(l => l.Contains("\"method\":\"clean\"")));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task StopDuringARunFinishesTheCurrentRepositoryFirst()
    {
        MainViewModel? running = null;
        var stopping = "";
        var (vm, fake) = Make(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, Samples.NeedsCleaning), ("C:/work/beta", Samples.NeedsCleaning))];
            h["clean"] = args =>
            {
                running!.Stop();
                stopping = $"{running.StopText} {running.CanStop}";
                return [Samples.Result(args.GetProperty("path").GetString()!, Samples.Clean)];
            };
        });
        running = vm;
        await vm.InitializeAsync();

        Assert.True(await vm.RunAsync(), vm.ErrorMessage);

        Assert.Equal("Stopping False", stopping);
        Assert.Single(fake.Written, l => l.Contains("\"method\":\"clean\""));
        Assert.DoesNotContain(fake.Written, l => l.Contains("\"cancel\""));
        Assert.Equal("Stop", vm.StopText);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AnApprovedActionStaysWithItsRepositoryWhenTheSelectionMoves()
    {
        MainViewModel? moving = null;
        var (vm, fake) = Make(h => h["clean"] = _ =>
        {
            moving!.SelectedRepo = Named(moving, "alpha");
            return [Fail("behind")];
        });
        moving = vm;
        await vm.InitializeAsync();
        var zeta = Named(vm, "zeta");
        vm.SelectedRepo = Named(vm, "alpha");

        await vm.CleanSelectedAsync(push: true, zeta);

        Assert.Contains("\"path\":\"C:/work/zeta\"", fake.Written.Last());
        Assert.Equal("behind", zeta.RemoteGap);
        Assert.Null(Named(vm, "alpha").RemoteGap);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ExtraWorktreesStayWithTheRepositoryThatRefused()
    {
        var (vm, _) = Make(h => h["clean"] = _ => [Fail("worktrees")]);
        await vm.InitializeAsync();

        await vm.CleanSelectedAsync(push: false, Named(vm, "zeta"));

        Assert.False(vm.ShowWorktrees);
        vm.SelectedRepo = Named(vm, "zeta");
        Assert.True(vm.ShowWorktrees);
        await vm.DisposeAsync();
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public async Task AutoPushAsksWhenAGitHubRepositorysForksAreUnknown(bool known)
    {
        var (vm, fake) = Make(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, OnGitHub))];
            h["add"] = _ => ["""{"result":{"paths":["C:/work/zeta"]}}"""];
            h["access.check"] = _ => ["""{"result":{"path":"C:/work/zeta","notYours":false,"known":true}}"""];
            if (!known) return;
            h["github.status"] = _ => ["""{"result":{"signedIn":true,"login":"sam","source":"token","rejected":false}}"""];
            h["github.info"] = _ => ["""{"result":{"repos":[{"path":"C:/work/zeta","fullName":"sam/zeta","private":true,"forks":0,"parent":null,"canPush":true}]}}"""];
        });
        await vm.InitializeAsync();
        Assert.False(vm.NeedsNoQuestion(vm.RunTargets()));

        await vm.AddAsync([Zeta]);

        Assert.Contains(fake.Written, l => l.Contains("access.check"));
        Assert.Equal(known, vm.NeedsNoQuestion(vm.RunTargets()));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task UndoForgetsTheLastCleansCheck()
    {
        var (vm, _) = Make(h =>
        {
            h["clean"] = _ => [Samples.Result(Zeta, Samples.Clean)];
            h["undo"] = _ => [Samples.Result(Zeta, Samples.NeedsCleaning)];
        });
        await vm.InitializeAsync();
        var zeta = vm.SelectedRepo = Named(vm, "zeta");
        await vm.CleanSelectedAsync(push: false);
        Assert.True(vm.ShowVerification);
        zeta.RemoteGap = "rewritten";

        await vm.UndoSelectedAsync();

        Assert.False(vm.ShowVerification);
        Assert.False(vm.ShowUseRemote);
        await vm.DisposeAsync();
    }

    [Theory]
    [InlineData(false, false)]
    [InlineData(true, true)]
    public async Task TheCollaboratorNoteNeedsAPush(bool push, bool offered)
    {
        var (vm, _) = Make(h => h["clean"] = _ => [Samples.Result(Zeta, Samples.Clean, pushed: push)]);
        await vm.InitializeAsync();

        await vm.RunAsync(push);

        Assert.Equal(offered, vm.RunPushedRewrite);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task MailmapConfirmationsPromiseNoRewriteBackupOrForcePush()
    {
        var (vm, _) = Make(h => h["run.plan"] = _ => [Plan("mailmapOnly", plainPushes: 1)]);
        await vm.InitializeAsync();
        var zeta = Named(vm, "zeta");
        zeta.Method = "mailmap";

        Assert.Contains(".mailmap", vm.DescribeClean(zeta, push: true));
        Assert.Contains("nothing is force-pushed", vm.DescribeClean(zeta, push: true));
        var plan = await vm.PlanRunAsync([zeta], false);
        Assert.Contains(".mailmap", MainViewModel.PlanIntro(plan!));
        Assert.DoesNotContain("Force-pushing", MainViewModel.PlanIntro(plan!));
        Assert.Equal("Push", MainViewModel.PlanPushLabel(plan! with { ForcePushes = 0 }));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARunTakesAsIsRepositoriesAndLeavesOutBackedUpOnes()
    {
        var backedUp = Samples.NeedsCleaning.Replace("\"latestBackup\":null", "\"latestBackup\":\"backup-20261208221117Z.tar\"");
        var dirty = Samples.NeedsCleaning.Replace("\"dirty\":false", "\"dirty\":true");
        var (vm, _) = Make(h => h["list"] = _ => [Samples.List((Zeta, backedUp), (Alpha, dirty))]);
        await vm.InitializeAsync();
        Assert.Equal(0, vm.Runnable);

        Named(vm, "alpha").DirtyAction = "asIs";
        vm.SelectedRepo = Named(vm, "zeta");
        vm.SetIncluded(true);

        Assert.Equal(new[] { "zeta", "alpha" }, vm.RunTargets().Select(r => r.Name).ToArray());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task RemovingARepositoryDropsItsRecycleMarkAndTheSwitchCanToo()
    {
        var (vm, _) = Make(h => h["remove"] = _ => ["""{"result":{"paths":[]}}"""]);
        await vm.InitializeAsync();
        vm.MarkRecycle([Zeta, Alpha]);
        vm.SelectedRepo = Named(vm, "alpha");
        Assert.True(vm.ShowRecycle);
        vm.SetRecycleSelected(false);
        Assert.False(vm.ShowRecycle);
        vm.SelectedRepo = Named(vm, "zeta");

        await vm.RemoveSelectedAsync();

        Assert.Empty(vm.RecycleAfterPush);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARunShowsWhyAnAsIsPushWithTickedSecretsWasRefused()
    {
        const string why = "Ticked secrets aren't removed by a push as is. Untick them or choose another option for uncommitted changes.";
        var dirty = Samples.NeedsCleaning.Replace("\"dirty\":false", "\"dirty\":true");
        var (vm, _) = Make(h =>
        {
            h["list"] = _ => [Samples.List((Zeta, dirty))];
            h["clean"] = _ => [Samples.Error(why)];
        });
        await vm.InitializeAsync();
        Named(vm, "zeta").DirtyAction = "asIs";

        await vm.RunAsync(push: true);

        Assert.Equal("zeta: " + why, vm.ErrorMessage);
        Assert.Equal("zeta: " + why, Assert.Single(vm.RunResults).Line);
        await vm.DisposeAsync();
    }

    [Fact]
    public void WindowsTerminalGetsSemicolonsEscaped() => Assert.Equal(@"C:\work\a\;b", PathText.ForTerminal(@"C:\work\a;b"));

    static string Plan(string summary, int forcePushes = 0, int plainPushes = 0, int safetyCopies = 0) =>
        $$$"""{"result":{"jobs":[],"summary":"{{{summary}}}","safetyCopies":{{{safetyCopies}}},"rewrites":{{{safetyCopies}}},"forcePushes":{{{forcePushes}}},"plainPushes":{{{plainPushes}}},"mailmapCleans":0,"cleans":false,"backupsEnabled":true}}""";

    [Fact]
    public async Task TickingARowIsSavedAndPushOnlyIncludesACleanRepository()
    {
        var (vm, fake) = Make(h => h["repo.set"] = _ => ["""{"result":{}}"""]);
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");

        await vm.SetIncludedAsync(zeta, false);

        Assert.False(zeta.IsTicked);
        Assert.Equal("Not in the next run", zeta.StatusText);
        Assert.Contains("\"include\":false", fake.Written.Last(l => l.Contains("repo.set")));
        Assert.Equal(0, vm.Runnable);
        await vm.DisposeAsync();
    }

    [Fact]
    public void TheRunSheetWordsFollowTheEnginesPlan()
    {
        var rewrite = new RunPlan([], "rewrite", 1, 1, 1, 0, 0, true, true);
        var push = new RunPlan([new("repo", "push", "", false)], "mixed", 0, 0, 1, 0, 0, false, true);

        Assert.Equal("Clean and Force-Push", MainViewModel.PlanPushLabel(rewrite));
        Assert.Contains("a backup and a 7-day undo point", MainViewModel.PlanIntro(rewrite));
        Assert.Equal("Force-Push", MainViewModel.PlanPushLabel(push));
        Assert.Contains("A push on its own takes no safety copy.", MainViewModel.PlanIntro(push));
    }

}
