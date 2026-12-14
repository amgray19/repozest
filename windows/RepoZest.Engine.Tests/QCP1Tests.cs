using System.Text.Json;
using RepoZest.Engine;
using RepoZest.Engine.ViewModels;
using static RepoZest.Engine.Tests.MainViewModelTests;

namespace RepoZest.Engine.Tests;

public class QCP1Tests
{
    const string Alpha = "C:/work/alpha";
    const string Zeta = "C:/work/zeta";
    const string Safety = """{"result":{"path":"C:/work/zeta","hook":"none","hookReason":null,"branches":["main"],"backups":[]}}""";

    static readonly string Dirty = Samples.NeedsCleaning.Replace("\"dirty\":false", "\"dirty\":true");

    static RepoItemViewModel Item(string inspection, string? error = null)
    {
        var item = new RepoItemViewModel(Zeta);
        item.Update(JsonSerializer.Deserialize<Inspection>(inspection, new JsonSerializerOptions(JsonSerializerDefaults.Web)), error);
        return item;
    }

    [Theory]
    [InlineData(false)]
    [InlineData(true)]
    public void NotYoursAndOlderCopyComeBeforeCleanAndUncommittedChanges(bool dirty)
    {
        var inspection = dirty ? Dirty : Samples.Clean;
        var theirs = Item(inspection);
        theirs.NotYours = true;
        var older = Item(inspection);
        older.OlderThan = Alpha;

        Assert.Equal("Not yours", theirs.StatusText);
        Assert.Equal("Older copy", older.StatusText);
        Assert.False(theirs.IsDirty || theirs.IsClean || older.IsDirty || older.IsClean);
    }

    [Fact]
    public void ARepositoryWithAnErrorBesideItsInspectionShowsIt()
    {
        var item = Item(Samples.Clean, "Uncommitted changes are saved under refs/x.");

        Assert.Equal("Stopped", item.StatusText);
        Assert.Equal("Uncommitted changes are saved under refs/x.", item.StatusDetail);
        Assert.True(item.IsStopped && item.NeedsYou);
    }

    [Fact]
    public async Task TheTrayCountsARepositoryWithUncommittedChanges()
    {
        var (vm, _) = Make(h => h["list"] = _ => [Samples.List((Zeta, Dirty))]);
        await vm.InitializeAsync();

        Assert.Equal(1, vm.NeedingCleaning);
        Assert.Equal(["zeta"], vm.NeedingNames());
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task RemovingARepositoryReadsNoOtherAgain()
    {
        var (vm, fake) = Make(h => h["remove"] = _ => [$$$"""{"result":{"paths":["{{{Alpha}}}"]}}"""]);
        await vm.InitializeAsync();
        var lists = fake.Written.Count(l => l.Contains("\"list\""));
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");

        Assert.True(await vm.RemoveSelectedAsync());

        Assert.Equal(["alpha"], vm.VisibleRepos.Select(r => r.Name));
        Assert.Equal(lists, fake.Written.Count(l => l.Contains("\"list\"")));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task PickingAProfileReadsOnlyThatRepository()
    {
        var (vm, fake) = Make(h =>
        {
            h["repo.set"] = _ => ["""{"result":{}}"""];
            h["inspect"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","inspection":{{{Samples.Clean}}},"profileID":"P2"}}"""];
            h["safety.get"] = _ => [Safety];
        });
        await vm.InitializeAsync();
        var zeta = vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");
        var lists = fake.Written.Count(l => l.Contains("\"list\""));

        await vm.SetProfileAsync("P2");

        Assert.Equal("P2", zeta.ProfileID);
        Assert.Equal(RepoStatus.Clean, zeta.Status);
        Assert.Equal(lists, fake.Written.Count(l => l.Contains("\"list\"")));
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AWorktreeThatStaysIsNamedWithWhy()
    {
        var (vm, _) = Make(h => h["worktrees.remove"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","removed":[],"worktrees":[{"path":"C:/work/side","keep":"couldn't go to the Recycle Bin (error 32)"}]}}"""]);
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");

        await vm.RemoveWorktreesAsync(zeta);

        Assert.True(zeta.HasExtraWorktrees);
        Assert.Contains(@"C:\work\side: couldn't go to the Recycle Bin", vm.ErrorMessage);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AShownErrorReachesTheConsoleWithSecretsMasked()
    {
        var (vm, _) = Make(h => h["settings.set"] = _ => ["""{"error":{"message":"Refused for https://sam:ghp_abc123@example.com/x.git"}}"""]);
        await vm.InitializeAsync();

        await vm.SetBackupFolderAsync("D:/Backups");

        Assert.Contains("ERROR: Refused for https://example.com/x.git", vm.LogText);
        Assert.DoesNotContain("ghp_abc123", vm.LogText);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AScanSaysWhichRepositoriesItCouldNotRead()
    {
        var (vm, _) = Make(h => h["scan"] = _ => ["""{"result":{"paths":["C:/work/broken"],"needing":[],"candidates":[],"failed":["C:/work/broken"]}}"""]);
        await vm.InitializeAsync();

        Assert.Empty((await vm.ScanAsync("C:/work"))!);

        Assert.Contains("broken", vm.ScanFailureNote);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AHeldChangesErrorLeavesThePushProblemAndTheWorktreeMark()
    {
        var (vm, _) = Make(h =>
        {
            h["inspect"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","inspection":{{{Samples.Clean}}},"error":"Changes are saved under refs/x."}}"""];
            h["safety.get"] = _ => [Safety];
        });
        await vm.InitializeAsync();
        var zeta = vm.SelectedRepo = vm.Repos.Single(r => r.Name == "zeta");
        zeta.SetPushProblem("auth", "Refused.");
        zeta.HasExtraWorktrees = true;

        await vm.LoadDetailsAsync();

        Assert.Equal("Changes are saved under refs/x.", zeta.Error);
        Assert.True(zeta.PushSignIn && zeta.HasExtraWorktrees);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task RemovingTheLiveCopyClearsTheOlderCopyMark()
    {
        var (vm, _) = Make(h => h["remove"] = _ => [$$$"""{"result":{"paths":["{{{Zeta}}}"]}}"""]);
        await vm.InitializeAsync();
        var zeta = vm.Repos.Single(r => r.Name == "zeta");
        zeta.OlderThan = Alpha;
        vm.SelectedRepo = vm.Repos.Single(r => r.Name == "alpha");

        Assert.True(await vm.RemoveSelectedAsync());

        Assert.Null(zeta.OlderThan);
        await vm.DisposeAsync();
    }

    [Fact]
    public async Task AnErrorPutBackAfterARecycleCheckIsLoggedOnce()
    {
        var (vm, _) = Make(h =>
        {
            h["clean"] = _ => [Samples.Result(Zeta, Samples.Clean, pushed: true)];
            h["recycle.check"] = _ => [$$$"""{"result":{"path":"{{{Zeta}}}","reason":"it holds other work"}}"""];
        });
        await vm.InitializeAsync();
        vm.MarkRecycle([Zeta]);
        await vm.CleanSelectedAsync(push: true, vm.Repos.Single(r => r.Name == "zeta"));
        vm.ErrorMessage = "The run's message.";

        await vm.RecycleReadyAsync(_ => true);

        Assert.Equal("The run's message.", vm.ErrorMessage);
        Assert.Equal(2, vm.LogText.Split("ERROR: The run's message.").Length);
        await vm.DisposeAsync();
    }

    [Fact]
    public void TheSecretsPathWrapsUnderItsLabel()
    {
        var folder = new DirectoryInfo(AppContext.BaseDirectory);
        while (folder is not null && !File.Exists(Path.Combine(folder.FullName, "RepoZest.App", "MainWindow.xaml"))) folder = folder.Parent;
        var xaml = File.ReadAllText(Path.Combine(folder!.FullName, "RepoZest.App", "MainWindow.xaml"));
        var row = xaml[xaml.IndexOf("x:DataType=\"vm:SecretRow\"", StringComparison.Ordinal)..];
        row = row[..row.IndexOf("</DataTemplate>", StringComparison.Ordinal)];

        Assert.DoesNotContain("Horizontal", row);
        Assert.Contains("TextWrapping=\"Wrap\"", row);
    }
}
