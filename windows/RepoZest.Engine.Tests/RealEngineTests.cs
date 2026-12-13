using RepoZest.Engine.ViewModels;
using System.Diagnostics;
using RepoZest.Engine;

namespace RepoZest.Engine.Tests;

/// Runs only when REPOZEST_ENGINE names a built engine; otherwise it is skipped with this reason.
public sealed class RealEngineFactAttribute : FactAttribute
{
    public RealEngineFactAttribute([System.Runtime.CompilerServices.CallerFilePath] string? sourceFilePath = null,
        [System.Runtime.CompilerServices.CallerLineNumber] int sourceLineNumber = -1) : base(sourceFilePath, sourceLineNumber)
    {
        if (string.IsNullOrWhiteSpace(Environment.GetEnvironmentVariable(EngineLocator.EnvironmentVariable)))
            Skip = $"Set {EngineLocator.EnvironmentVariable} to a built repozest engine (repozest.exe or RepoZestCLI.exe) to run the integration tests.";
    }
}

/// A temp folder holding Sam Owner's profile in a data folder, and a git repository to work on.
sealed class Sandbox : IDisposable
{
    const string ProfileId = "3F2A9C54-6B1D-4E8A-9C3B-5D7E1A2B4C60";

    public string Root { get; } = Path.Combine(Path.GetTempPath(), "repozest-" + Guid.NewGuid().ToString("N")[..12]);
    public string Data => Path.Combine(Root, "data");
    public string Repo => Path.Combine(Root, "project");
    public string Remote => Path.Combine(Root, "remote.git");

    public Sandbox()
    {
        Directory.CreateDirectory(Data);
        File.WriteAllText(Path.Combine(Data, "profiles.json"),
            $$"""{"defaultID":"{{ProfileId}}","profiles":[{"aliases":[],"folders":[],"id":"{{ProfileId}}","identity":{"email":"sam@example.com","name":"Sam Owner"},"label":"Personal","setRepoEmail":false}]}""");
    }

    public ServeClient Start() => ServeClient.Start(Data);

    /// Three commits (Sam, Claude with a co-author trailer, Pat) pushed to a local bare remote.
    public void MakeRepository()
    {
        Git(Root, "Sam Owner", "sam@example.com", "init", "-b", "main", "project");
        Commit("a.txt", "Start the project", "Sam Owner", "sam@example.com");
        Commit("b.txt", "Fix tests", "Claude", "noreply@anthropic.com", "Co-Authored-By: Claude <noreply@anthropic.com>");
        Commit("c.txt", "Review notes", "Pat Human", "pat@example.com");
        Git(Root, "Sam Owner", "sam@example.com", "init", "--bare", "-b", "main", "remote.git");
        Git(Repo, "Sam Owner", "sam@example.com", "remote", "add", "origin", Remote);
        Git(Repo, "Sam Owner", "sam@example.com", "push", "origin", "main");
    }

    void Commit(string file, string subject, string author, string email, string? trailer = null)
    {
        File.WriteAllText(Path.Combine(Repo, file), subject);
        Git(Repo, "Sam Owner", "sam@example.com", "add", file);
        var args = new List<string> { "commit", "-m", subject };
        if (trailer is not null) { args.Add("-m"); args.Add(trailer); }
        Git(Repo, "Sam Owner", "sam@example.com", args.ToArray(), author, email);
    }

    static void Git(string dir, string committer, string committerEmail, params string[] args) =>
        Git(dir, committer, committerEmail, args, committer, committerEmail);

    static void Git(string dir, string committer, string committerEmail, string[] args, string author, string authorEmail)
    {
        var info = new ProcessStartInfo("git")
        {
            WorkingDirectory = dir,
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
        };
        foreach (var a in new[] { "-c", "commit.gpgsign=false", "-c", "core.autocrlf=false" }.Concat(args)) info.ArgumentList.Add(a);
        info.Environment["GIT_AUTHOR_NAME"] = author;
        info.Environment["GIT_AUTHOR_EMAIL"] = authorEmail;
        info.Environment["GIT_COMMITTER_NAME"] = committer;
        info.Environment["GIT_COMMITTER_EMAIL"] = committerEmail;
        using var process = Process.Start(info)!;
        var output = process.StandardOutput.ReadToEndAsync();
        var error = process.StandardError.ReadToEndAsync();
        process.WaitForExit();
        Assert.True(process.ExitCode == 0, $"git {string.Join(' ', args)} failed: {error.Result} {output.Result}");
    }

    public void Dispose()
    {
        try
        {
            foreach (var file in Directory.EnumerateFiles(Root, "*", SearchOption.AllDirectories))
                File.SetAttributes(file, FileAttributes.Normal); // git objects are read-only
            Directory.Delete(Root, recursive: true);
        }
        catch (Exception e) when (e is IOException or UnauthorizedAccessException)
        {
            // A leftover temp folder is not a test failure.
        }
    }
}

[Collection("real engine")]
public class RealEngineTests
{
    [RealEngineFact]
    public async Task HelloReportsTheWindowsEngineAndItsSetup()
    {
        using var sandbox = new Sandbox();
        await using var client = sandbox.Start();

        var hello = await client.HelloAsync();

        Assert.Equal("windows", hello.Platform);
        Assert.Equal(1, hello.Protocol);
        Assert.Equal(new[] { "git", "python", "filter", "identity", "backups" }, hello.Setup.Select(s => s.Id).ToArray());
        Assert.NotNull(await client.SettingsGetAsync());
    }

    [RealEngineFact]
    public async Task AddListAndRemoveWorkOnATempDataFolder()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var client = sandbox.Start();

        var added = await client.AddAsync([sandbox.Repo]);
        var saved = Assert.Single(added.Paths);
        var listed = Assert.Single((await client.ListAsync()).Repos);
        Assert.Equal("project", Path.GetFileName(saved.TrimEnd('/', '\\')));
        Assert.Null(listed.Error);
        Assert.NotNull(listed.Inspection);

        Assert.Empty((await client.RemoveAsync([saved])).Paths);
        Assert.Empty((await client.ListAsync()).Repos);

        var notARepo = await Assert.ThrowsAsync<EngineException>(() => client.AddAsync([sandbox.Root]));
        Assert.Contains("is not a Git repository", notARepo.Message);
    }

    [RealEngineFact]
    public async Task ScanFindsTheRepositoryUnderAFolder()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var client = sandbox.Start();

        var found = await client.ScanAsync(sandbox.Root);

        Assert.Contains(found.Paths, p => p.TrimEnd('/', '\\').EndsWith("project", StringComparison.Ordinal));
    }

    [RealEngineFact]
    public async Task InspectCountsTheAiCommitAndKeepsThePersonsCredit()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var client = sandbox.Start();

        var inspection = (await client.InspectAsync(sandbox.Repo)).Inspection;

        Assert.False(inspection.IsClean);
        Assert.Equal(3, inspection.Analysis.Commits);
        Assert.True(inspection.Analysis.Trailers >= 1, "the Co-Authored-By line is counted");
        Assert.True(inspection.Analysis.ToClaim >= 1, "Claude's commit would become Sam's");
        Assert.Equal(1, inspection.KeptContributors);
        Assert.False(string.IsNullOrEmpty(inspection.Origin));
    }

    [RealEngineFact]
    public async Task CleanWithBackupStreamsEventsAndLeavesTheRepositoryClean()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var client = sandbox.Start();
        var events = new List<EngineEvent>();
        client.EventReceived += e => { lock (events) events.Add(e); };
        await client.AddAsync([sandbox.Repo]);
        // The engine refuses to clean with backups on and no folder chosen.
        await client.SettingsSetAsync(backupFolder: Path.Combine(sandbox.Root, "backups"));

        var result = await client.CleanAsync(sandbox.Repo, push: false, backup: true);

        Assert.True(result.Inspection.IsClean);
        Assert.False(result.Pushed);
        Assert.Equal(0, result.Inspection.Analysis.Trailers);
        Assert.True((await client.InspectAsync(sandbox.Repo)).Inspection.IsClean);
        lock (events)
        {
            Assert.Contains(events, e => e is LogEvent { Text.Length: > 0 });
            Assert.Contains(events, e => e is StatusEvent);
            Assert.All(events, e => Assert.Equal(events[0].Id, e.Id));
        }
    }

    [RealEngineFact]
    public async Task DetailsSaveHowToCleanAndOfferUndoOnlyAfterAClean()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);
        await vm.LoadDetailsAsync();
        Assert.False(vm.CanUndo);
        Assert.Equal(3, vm.Authors.Count);
        Assert.Contains(vm.Authors, a => a.IsKept);

        await vm.SetMethodAsync("mailmap", tags: false);
        Assert.Null(vm.ErrorMessage);
        Assert.True(vm.IsMailmap);
        Assert.False(vm.IncludeTags);
        await vm.SetMethodAsync("rewrite", tags: true);

        await vm.SetBackupFolderAsync(Path.Combine(sandbox.Root, "backups"));
        await vm.CleanSelectedAsync(push: false);
        Assert.Null(vm.ErrorMessage);
        await vm.LoadDetailsAsync();
        Assert.True(vm.CanUndo);

        var worktrees = await vm.ListWorktreesAsync();
        Assert.Empty(worktrees!.Worktrees);
    }

    [RealEngineFact]
    public async Task ARepositoryWithChangesCanBeCleanedOnceAChoiceIsSaved()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        File.WriteAllText(Path.Combine(sandbox.Repo, "a.txt"), "edited");
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);
        Assert.True(vm.IsDirtySelected);
        Assert.False(vm.CanCleanSelected);

        await vm.SetDirtyActionAsync("stash");
        Assert.True(vm.CanCleanSelected);
        await vm.SetBackupFolderAsync(Path.Combine(sandbox.Root, "backups"));
        await vm.CleanSelectedAsync(push: false);

        Assert.Null(vm.ErrorMessage);
        Assert.Equal("edited", File.ReadAllText(Path.Combine(sandbox.Repo, "a.txt")));
        Assert.Equal(0, vm.SelectedRepo!.Inspection!.AiLines);
    }

    [RealEngineFact]
    public async Task ProfilesSaveFromTheAppAndThisIsMeClaimsAnAddress()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);

        var id = Guid.NewGuid().ToString().ToUpperInvariant();
        Assert.True(await vm.SaveProfilesAsync([new Profile([], [], id, new ProfileIdentity("Sam Owner", "sam@example.com"), "Work", false, true)], id));
        Assert.Equal("Sam Owner", vm.IdentityName);
        Assert.True(await vm.ClaimAsync("other@example.com"));

        var saved = Assert.Single((await vm.GetProfilesAsync())!.Profiles);
        Assert.Equal("other@example.com", Assert.Single(saved.Aliases));
        Assert.True(saved.Sign);
    }

    [RealEngineFact]
    public async Task PushOnlySendsToTheRemoteAndLeavesNoFailureBehind()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);

        Assert.True(await vm.PushSelectedAsync());
        Assert.Null(vm.ErrorMessage);
        Assert.False(vm.SelectedRepo!.PushFailed);
    }

    [Fact]
    public void AFailedPushShowsTheMacsWordsUntilTheRepositoryIsReadAgain()
    {
        var repo = new ViewModels.RepoItemViewModel("C:/x/field-notes");
        repo.SetPushProblem("auth", "Git couldn't sign in to GitHub.");
        Assert.Equal("Git couldn't sign in to GitHub", repo.StatusText);
        Assert.True(repo.PushSignIn && repo.CanPushAgain);
        repo.Update(null, "gone");
        Assert.False(repo.PushFailed);
    }

    [RealEngineFact]
    public async Task TheSafetyCardInstallsTheHookScansTestsAndRestores()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.SetBackupFolderAsync(Path.Combine(sandbox.Root, "backups"));
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);
        await vm.LoadDetailsAsync();

        await vm.SetHookAsync(true);
        Assert.True(vm.HookInstalled);
        Assert.True(await vm.ScanSecretsAsync());
        Assert.Empty(vm.Secrets!);
        Assert.True(await vm.TryInACopyAsync());
        Assert.StartsWith("The test copy came out exactly as listed", vm.TrialResult);

        await vm.CleanSelectedAsync(push: false);
        await vm.LoadDetailsAsync();
        Assert.True(await vm.RestoreAsync(Assert.Single(vm.Backups)), vm.ErrorMessage);
        Assert.Equal(1, vm.SelectedRepo!.Inspection!.AiLines);
    }

    [RealEngineFact]
    public async Task TheDetailPageShowsSetupBranchesAndTheShareOfAiWork()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);
        await vm.LoadDetailsAsync();

        Assert.Null(vm.ErrorMessage);
        Assert.Equal("main", Assert.Single(vm.LocalBranches));
        Assert.StartsWith("33% of 3 commits", vm.ShareSummary);
        Assert.NotEmpty(vm.ShareRows);
        await vm.SetBranchAsync("main");
        Assert.Equal("main", vm.BranchesLabel);
        Assert.True(await vm.CheckSetupAsync());
        Assert.NotEmpty(vm.SetupItems);
    }

    [RealEngineFact]
    public async Task RunsAreRecordedAndCleaningSettingsSave()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.SetBackupFolderAsync(Path.Combine(sandbox.Root, "backups"));
        await vm.AddAsync([sandbox.Repo]);
        Assert.False(vm.HasRunResults);

        Assert.True(await vm.RunAsync(), vm.ErrorMessage);
        Assert.Contains("| project | Cleaned, not pushed |", vm.RunReport());
        Assert.True(await vm.SaveCleaningAsync(["robot-helper"], true), vm.ErrorMessage);
        var settings = (await vm.LoadSettingsAsync())!;
        Assert.Equal(["robot-helper"], settings.ExtraAI!);
        Assert.True(settings.ScanHidden);
        Assert.NotNull(await vm.FindAddressesAsync());
        Assert.True(await vm.SaveCleaningAsync([], false), vm.ErrorMessage);
    }

    [RealEngineFact]
    public async Task ARepositoryLeftOutOfTheRunIsNotCleaned()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.AddAsync([sandbox.Repo]);
        vm.SelectedRepo = Assert.Single(vm.Repos);
        Assert.Equal(1, vm.Runnable);

        vm.SetIncluded(false);
        Assert.Equal(0, vm.Runnable);
        Assert.False(vm.CanRun);
    }

    [RealEngineFact]
    public async Task ARunThatPushesLeavesTheRemoteCleaned()
    {
        using var sandbox = new Sandbox();
        sandbox.MakeRepository();
        await using var vm = new ViewModels.MainViewModel(sandbox.Start, a => a());
        await vm.InitializeAsync();
        await vm.SetBackupFolderAsync(Path.Combine(sandbox.Root, "backups"));
        await vm.AddAsync([sandbox.Repo]);
        var plan = await vm.PlanRunAsync(vm.RunTargets(), false);
        Assert.Equal("Clean and Force-Push", ViewModels.MainViewModel.PlanPushLabel(plan!));
        Assert.Contains("Force-pushing replaces", ViewModels.MainViewModel.PlanIntro(plan!));

        Assert.True(await vm.RunAsync(push: true), vm.ErrorMessage);
        Assert.Null(vm.ErrorMessage);
        Assert.Contains("| project | Pushed |", vm.RunReport());
        Assert.Contains("I rewrote the history of project to fix commit authors.", vm.CollaboratorNote);
    }

    [Fact]
    public void TheBackupEstimateReadsAsOnTheMac()
    {
        var first = ViewModels.MainViewModel.EstimateText(new BackupEstimate(3_000_000_000, null, true), "backups", "Wi-Fi");
        Assert.StartsWith("Backups copy 3 GB to backups over Wi-Fi. The first backup measures the speed", first);
        Assert.EndsWith("That much over Wi-Fi can take a long time.", first);
        var later = ViewModels.MainViewModel.EstimateText(new BackupEstimate(600_000_000, 1_000_000, false), "backups", null);
        Assert.Contains("Estimated time at the last measured 1 MB per second: about 10 min", later);
        Assert.EndsWith("Choose a faster backup folder in Settings > Backups to shorten it.", later);
        Assert.Equal("", ViewModels.MainViewModel.EstimateText(new BackupEstimate(0, null, false), "backups", null));
    }

    [Fact]
    public void TheExplorerMenuEntryIsAddedAndRemoved()
    {
        if (!OperatingSystem.IsWindows()) return;
        // A throwaway key: the real File Explorer menu is never touched by a test.
        var key = $@"Software\RepoZestTests\{Guid.NewGuid():N}";
        try
        {
            ExplorerMenu.Set(true, @"C:\Program Files\RepoZest\RepoZest.App.exe", key);
            Assert.True(ExplorerMenu.IsOn(key));
            ExplorerMenu.Set(false, "", key);
            Assert.False(ExplorerMenu.IsOn(key));
        }
        finally { Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(@"Software\RepoZestTests", throwOnMissingSubKey: false); }
    }

    [Fact]
    public void TheLogRotatesAndKeepsOneOlderFile()
    {
        var folder = Path.Combine(Path.GetTempPath(), "repozest-log-" + Guid.NewGuid().ToString("N")[..8]);
        try
        {
            var path = Path.Combine(folder, "repozest.log");
            var log = new RotatingLog(path, limit: 10);
            log.Append("first line\n");
            log.Append("second line\n");
            Assert.True(File.Exists(path + ".1"));
            Assert.Equal("first line\nsecond line\n", log.Read());
            log.Append("third line\n");
            Assert.Equal("second line\nthird line\n", log.Read());
        }
        finally { if (Directory.Exists(folder)) Directory.Delete(folder, recursive: true); }
    }

    [Fact]
    public void AScanCandidateReadsAsOnTheMac()
    {
        var c = new ScanCandidate("x", 2, 1, 3, true, "y");
        Assert.Equal("2 other contributors  ·  Backed up before  ·  Older copy", c.Pills);
        Assert.Equal("1 AI trailer, 3 commits to claim", c.Counts);
    }

    [Fact]
    public void ABackupNameIsReadAsItsUtcTime()
    {
        var time = RepoItemViewModel.BackupTime("backup-20261212084733Z.tar");
        Assert.Equal(new DateTime(2026, 12, 12, 8, 47, 33, DateTimeKind.Utc), time!.Value.ToUniversalTime());
        Assert.Null(RepoItemViewModel.BackupTime("something else"));
    }

    [RealEngineFact]
    public async Task TheIncludeChoiceSurvivesRestartAndUndoAnywayIsOffered()
    {
        using var box = new Sandbox();
        box.MakeRepository();
        await using var client = box.Start();
        await client.AddAsync([box.Repo]);
        await client.SetIncludeAsync(box.Repo, false);

        var entry = (await client.ListAsync()).Repos.Single();
        var plan = await client.RunPlanAsync([entry.Path], false);
        var losses = await client.UndoLossesAsync(entry.Path);
        var share = await client.ShareAsync(entry.Path);

        Assert.False(entry.Choices!.Include);
        Assert.NotNull(entry.ProfileID);
        Assert.Equal("rewrite", plan.Summary);
        Assert.Equal("clean", plan.Jobs.Single().Job);
        Assert.Empty(losses.Losses);
        Assert.NotEmpty(share.Months!);
    }

}
