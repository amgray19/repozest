using RepoZest.Engine;
using RepoZest.Engine.ViewModels;

namespace RepoZest.Engine.Tests;

public sealed class SecurityNetworkQCTests
{
    [Fact]
    public void WindowsProgramsAreStartedByFullPath()
    {
        Assert.All(new[] { SystemPrograms.PowerShell, SystemPrograms.Explorer, SystemPrograms.WindowsTerminal }, p => Assert.True(Path.IsPathFullyQualified(p), p));
        Assert.True(File.Exists(SystemPrograms.PowerShell));
        Assert.True(File.Exists(SystemPrograms.Explorer));
    }

    [Fact]
    public async Task TheAIListCanBeAskedForAgainAfterStartUp()
    {
        var fake = new FakeTransport();
        var vm = new MainViewModel(() => new ServeClient(fake));
        fake.Respond(new()
        {
            ["hello"] = _ => [Samples.Hello],
            ["profiles.get"] = _ => [Samples.Profiles],
            ["list"] = _ => [Samples.List()],
        });
        await vm.InitializeAsync();
        var before = fake.Written.Count(l => l.Contains("ai.refresh"));

        vm.RefreshAIList();

        for (var i = 0; i < 500 && fake.Written.Count(l => l.Contains("ai.refresh")) == before; i++) await Task.Delay(10);
        Assert.Equal(before + 1, fake.Written.Count(l => l.Contains("ai.refresh")));
        await vm.DisposeAsync();
    }
}
