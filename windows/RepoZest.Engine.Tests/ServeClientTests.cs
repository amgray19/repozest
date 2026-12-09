using System.Text.Json;
using RepoZest.Engine;

namespace RepoZest.Engine.Tests;

public class ServeClientTests
{
    [Fact]
    public async Task RequestsAreOneJsonLineWithAnIdAndParams()
    {
        var fake = new FakeTransport();
        fake.Respond(new() { ["add"] = _ => ["""{"result":{"paths":["C:/work/project"]}}"""] });
        await using var client = new ServeClient(fake);

        var result = await client.AddAsync(["C:/work/project"]);

        Assert.Equal(new[] { "C:/work/project" }, result.Paths.ToArray());
        Assert.Equal("""{"id":1,"method":"add","params":{"paths":["C:/work/project"]}}""", Assert.Single(fake.Written));
    }

    [Fact]
    public async Task RepliesAreMatchedToTheirRequestsById()
    {
        var fake = new FakeTransport();
        fake.Respond(new()
        {
            ["hello"] = _ => [Samples.Hello],
            ["settings.get"] = _ => ["""{"result":{"backupFolder":null,"backupMode":"archive","backupsEnabled":true,"keepBackups":0}}"""],
        });
        await using var client = new ServeClient(fake);

        var hello = await client.HelloAsync();
        var settings = await client.SettingsGetAsync();

        Assert.Equal("windows", hello.Platform);
        Assert.Equal(5, hello.Setup.Count);
        Assert.False(hello.Setup[4].Ok);
        Assert.Null(settings.BackupFolder);
        Assert.Equal("archive", settings.BackupMode);
        Assert.Equal(2, fake.Written.Count);
    }

    [Fact]
    public async Task ARequestWaitsForTheReplyToTheOneBeforeIt()
    {
        var fake = new FakeTransport();
        await using var client = new ServeClient(fake);

        var first = client.ListAsync();
        var second = client.ProfilesGetAsync();
        await fake.WaitForWrites(1);
        await Task.Delay(100);
        Assert.Single(fake.Written); // the second is queued behind the first

        fake.Send("""{"id":1,"result":{"repos":[]}}""");
        await first;
        await fake.WaitForWrites(2);
        fake.Send("""{"id":2,"result":{"defaultID":null,"profiles":[]}}""");

        Assert.Empty((await second).Profiles);
    }

    [Fact]
    public async Task EventsReachListenersTaggedWithTheirRequestAndOthersAreDropped()
    {
        var fake = new FakeTransport();
        var seen = new List<EngineEvent>();
        fake.Respond(new()
        {
            ["clean"] = _ =>
            [
                """{"event":"log","text":"$ git fetch\n"}""",
                """{"event":"status","text":"Backing up"}""",
                """{"event":"progress","done":0,"total":176128}""",
                """{"event":"progress","done":10,"total":null}""",
                Samples.Result("C:/work/project", Samples.Clean),
            ],
        });
        await using var client = new ServeClient(fake);
        client.EventReceived += e => { lock (seen) seen.Add(e); };

        fake.Send("""{"id":99,"event":"log","text":"someone else's"}""");
        var result = await client.CleanAsync("C:/work/project", push: false);

        Assert.True(result.Inspection.IsClean);
        Assert.False(result.Pushed);
        lock (seen)
        {
            Assert.Equal(
                new EngineEvent[]
                {
                    new LogEvent(1, "$ git fetch\n"),
                    new StatusEvent(1, "Backing up"),
                    new ProgressEvent(1, 0, 176128),
                    new ProgressEvent(1, 10, null),
                },
                seen.ToArray());
        }
    }

    [Fact]
    public async Task AnErrorReplyBecomesAnExceptionWithTheEnginesMessage()
    {
        var fake = new FakeTransport();
        fake.Respond(new() { ["clean"] = _ => [Samples.Error("The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone.")] });
        await using var client = new ServeClient(fake);

        var e = await Assert.ThrowsAsync<EngineException>(() => client.CleanAsync("C:/work/project", push: true));

        Assert.Equal("The remote doesn't accept pushes from you. RepoZest leaves someone else's project alone.", e.Message);
        Assert.IsNotType<EngineExitedException>(e);
        // The session continues after an error.
        fake.Respond(new() { ["list"] = _ => ["""{"result":{"repos":[]}}"""] });
        Assert.Empty((await client.ListAsync()).Repos);
    }

    [Fact]
    public async Task LinesThatAreNotRepliesAreIgnored()
    {
        var fake = new FakeTransport();
        await using var client = new ServeClient(fake);

        var call = client.ListAsync();
        await fake.WaitForWrites(1);
        fake.Send("not json");
        fake.Send("");
        fake.Send("[1,2]");
        fake.Send("""{"id":"x","result":{}}""");
        fake.Send("""{"error":{"message":"no id"},"id":null}""");
        fake.Send("""{"id":1,"event":"mystery"}""");
        fake.Send("""{"id":1,"result":{"repos":[{"error":"not available","inspection":null,"path":"C:/gone"}]}}""");

        var repo = Assert.Single((await call).Repos);
        Assert.Null(repo.Inspection);
        Assert.Equal("not available", repo.Error);
    }

    [Fact]
    public async Task CancellingTheTokenSendsCancelAndRaisesOperationCanceled()
    {
        var fake = new FakeTransport();
        fake.OnRequest = request =>
        {
            if (request.GetProperty("method").GetString() != "cancel") return; // the clean runs until stopped
            var target = request.GetProperty("params").GetProperty("target").GetInt32();
            var id = request.GetProperty("id").GetInt32();
            fake.Send("{\"id\":" + id + ",\"result\":{\"canceled\":true}}");
            fake.Send("{\"id\":" + target + ",\"error\":{\"message\":\"Stopped.\"}}");
        };
        await using var client = new ServeClient(fake);
        using var source = new CancellationTokenSource();

        var clean = client.CleanAsync("C:/work/project", push: false, ct: source.Token);
        await fake.WaitForWrites(1);
        source.Cancel();

        await Assert.ThrowsAnyAsync<OperationCanceledException>(() => clean);
        await fake.WaitForWrites(2);
        using var cancel = JsonDocument.Parse(fake.Written[1]);
        Assert.Equal("cancel", cancel.RootElement.GetProperty("method").GetString());
        Assert.Equal(1, cancel.RootElement.GetProperty("params").GetProperty("target").GetInt32());
    }

    [Fact]
    public async Task CancelAsyncReportsWhetherTheEngineStoppedAnything()
    {
        var fake = new FakeTransport();
        fake.Respond(new() { ["cancel"] = _ => ["""{"result":{"canceled":false}}"""] });
        await using var client = new ServeClient(fake);

        Assert.False(await client.CancelAsync(7));
    }

    [Fact]
    public async Task TheEngineExitingMidRequestFailsTheRequestAndEveryLaterOne()
    {
        var fake = new FakeTransport { ErrorOutput = "fatal: boom\n" };
        await using var client = new ServeClient(fake);

        var call = client.CleanAsync("C:/work/project");
        await fake.WaitForWrites(1);
        fake.Exit();

        var e = await Assert.ThrowsAsync<EngineExitedException>(() => call);
        Assert.Contains("fatal: boom", e.Message);
        await Assert.ThrowsAsync<EngineExitedException>(() => client.ListAsync());
    }

    [Fact]
    public async Task AReplyThatDoesNotMatchTheModelIsAnEngineException()
    {
        var fake = new FakeTransport();
        fake.Respond(new() { ["list"] = _ => ["""{"result":{"repos":"nope"}}"""] });
        await using var client = new ServeClient(fake);

        await Assert.ThrowsAsync<EngineException>(() => client.ListAsync());
    }

    [Fact]
    public async Task HelloRefusesAnotherProtocolVersion()
    {
        var fake = new FakeTransport();
        fake.Respond(new() { ["hello"] = _ => ["""{"result":{"platform":"windows","protocol":2,"setup":[],"version":"dev"}}"""] });
        await using var client = new ServeClient(fake);

        var e = await Assert.ThrowsAsync<EngineException>(() => client.HelloAsync());
        Assert.Contains("protocol 2", e.Message);
    }

    [Fact]
    public async Task ModelsReadTheDocumentedShapes()
    {
        var fake = new FakeTransport();
        fake.Respond(new()
        {
            ["inspect"] = _ => [Samples.Result("C:/work/project", Samples.NeedsCleaning).Replace(",\"pushed\":false", "")],
            ["profiles.get"] = _ => [Samples.Profiles],
            ["preview"] = _ =>
            [
                """{"result":{"changes":[{"author":"Claude <noreply@anthropic.com>","date":"2026-12-08T22:11:15Z","newAuthor":"Sam Owner <sam@example.com>","newCommitter":true,"removedFooters":[],"removedTrailers":["Co-Authored-By: Claude <noreply@anthropic.com>"],"sha":"73cb1abe15cb83d93cdd87011eff978c61919787","subject":"Fix tests"}],"path":"C:/work/project"}}""",
            ],
        });
        await using var client = new ServeClient(fake);

        var inspection = (await client.InspectAsync("C:/work/project")).Inspection;
        Assert.False(inspection.IsClean);
        Assert.Equal(2, inspection.AiLines);
        Assert.Equal(1, inspection.KeptContributors);
        Assert.Null(inspection.LatestBackup);
        Assert.Equal(new DateTimeOffset(2026, 12, 8, 22, 11, 15, TimeSpan.Zero), inspection.LastCommit);

        var profiles = await client.ProfilesGetAsync();
        Assert.Equal("Sam Owner", profiles.Profiles[0].Identity.Name);
        Assert.Null(profiles.Profiles[0].Sign);

        var change = Assert.Single((await client.PreviewAsync("C:/work/project")).Changes);
        Assert.Equal("73cb1abe", change.ShortSha);
        Assert.Equal("Author Claude <noreply@anthropic.com> becomes Sam Owner <sam@example.com>. 1 AI line removed", change.Detail);
    }
}
