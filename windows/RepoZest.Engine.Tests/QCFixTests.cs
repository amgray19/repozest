using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using static RepoZest.Engine.Tests.MainViewModelTests;

namespace RepoZest.Engine.Tests;

public class QCFixTests
{
    const string Zeta = "C:/work/zeta";

    static string Inspected => $$$"""{"result":{"path":"{{{Zeta}}}","inspection":{{{Samples.NeedsCleaning}}},"undoPoint":null,"choices":{"profile":null,"scope":{"branches":["main"],"tags":false},"method":"mailmap"} }}""";
    const string Safety = """{"result":{"path":"C:/work/zeta","hook":"none","hookReason":null,"branches":["main"],"backups":[]}}""";

    [Fact]
    public async Task HowToCleanSavesNothingWhileTheSavedChoiceIsStillLoading()
    {
        var (vm, fake) = Make(h => h["inspect"] = _ => []);
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");
        var loading = vm.LoadDetailsAsync();
        Assert.False(vm.CanChooseMethod);

        await vm.SetMethodAsync("rewrite", false);
        await vm.SetBranchAsync("main");

        Assert.DoesNotContain(fake.Written, l => l.Contains("repo.set"));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task HowToCleanOpensOnceTheSavedChoiceIsShown()
    {
        var (vm, _) = Make(h =>
        {
            h["inspect"] = _ => [Inspected];
            h["safety.get"] = _ => [Safety];
            h["share"] = _ => ["""{"result":{"commits":0,"aiCommits":0,"percent":0,"byTool":{},"months":[]}}"""];
        });
        await vm.InitializeAsync();
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        await vm.LoadDetailsAsync();

        Assert.True(vm.CanChooseMethod, vm.ErrorMessage);
        Assert.Equal("mailmap", vm.CleanMethod);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARestoreThatLeavesTheReplacedFolderSaysWhereItIs()
    {
        var (vm, _) = Make(h => h["restore"] = _ => [$$$"""{"result":{"path":"{{{{Zeta}}}}","replaced":"C:/work/zeta (replaced 1)","inspection":{{{Samples.Clean}}}}}"""]);
        await vm.InitializeAsync();
        var zeta = vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        Assert.True(await vm.RestoreAsync(new BackupEntry("b.tar", "D:/b.tar", null), zeta));

        Assert.Contains(@"C:\work\zeta (replaced 1)", vm.ErrorMessage);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task FoldersHandedOverDuringATaskAreAddedWhenItEnds()
    {
        var (vm, fake) = Make(h => h["add"] = _ => ["""{"result":{"paths":[]}}"""]);
        await vm.InitializeAsync();
        vm.IsBusy = true;

        var adding = vm.AddWhenIdleAsync(["C:/work/new"], pollMilliseconds: 5);
        await Task.Delay(50);
        Assert.DoesNotContain(fake.Written, l => l.Contains("\"add\""));
        vm.IsBusy = false;
        await adding;

        Assert.Contains(fake.Written, l => l.Contains("\"add\""));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task APackagedAppRefusesABackupFolderThatGoesWithIt()
    {
        var (vm, fake) = Make();
        await vm.InitializeAsync();
        vm.RemovedOnUninstall = [@"C:\Users\sam\AppData\Roaming"];

        Assert.False(await vm.SetBackupFolderAsync("c:/users/sam/appdata/roaming/Backups"));
        Assert.False(await vm.SaveSettingsAsync(new BackupSettings(@"C:\Users\sam\AppData\Roaming", "archive", true, 0)));

        Assert.Contains("uninstalled", vm.ErrorMessage);
        Assert.DoesNotContain(fake.Written, l => l.Contains("settings.set"));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task ARefusedSettingsSaveReportsItAndStopsThere()
    {
        var (vm, fake) = Make(h =>
        {
            h["settings.set"] = request => [request.GetRawText().Contains("extraAI")
                ? Samples.Error("ab is too short: use at least three characters.")
                : """{"result":{"backupFolder":"D:/Backups","backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""];
            h["profiles.set"] = _ => [Samples.Error("Each profile needs a name and an email.")];
        });
        await vm.InitializeAsync();
        var backups = new BackupSettings("D:/Backups", "archive", true, 0);
        var profiles = (Profiles: (IReadOnlyList<Profile>)[], DefaultId: "x");

        Assert.False(await vm.SaveDialogAsync(backups, null, null, null, profiles));
        Assert.Contains("needs a name", vm.ErrorMessage);

        Assert.False(await vm.SaveDialogAsync(backups, (["ab"], false, false), null, null, profiles));
        Assert.Equal(1, fake.Written.Count(l => l.Contains("profiles.set")));
        await vm.DisposeAsync();
    }

    [Fact]
    public void AnExportNeverTakesAnExistingName()
    {
        var folder = Directory.CreateTempSubdirectory("repozest-").FullName;
        try
        {
            Assert.Equal(Path.Combine(folder, "app AI share.png"), PathText.Unused(folder, "app AI share.png"));
            File.WriteAllText(Path.Combine(folder, "app AI share.png"), "");
            File.WriteAllText(Path.Combine(folder, "app AI share (2).png"), "");
            Assert.Equal(Path.Combine(folder, "app AI share (3).png"), PathText.Unused(folder, "app AI share.png"));
        }
        finally { Directory.Delete(folder, recursive: true); }
    }
}
