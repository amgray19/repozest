using System.Diagnostics;
using System.Net;
using System.Net.Sockets;
using System.Text;
using RepoZest.Engine;

namespace RepoZest.Engine.Tests;

/// A stand-in GitHub on this machine. Debug engine builds talk to it when REPOZEST_GITHUB_API names it, and keep its
/// token in a separate Windows credential, so no test ever touches the real account.
sealed class FakeGitHub : IDisposable
{
    readonly HttpListener _listener = new();
    public string Url { get; }
    public string CloneUrl { get; set; } = "";
    public List<string> Writes { get; } = [];
    /// Pull request 3 as GitHub has it when asked for alone.
    public string PullBody { get; set; } = "Notes.\n\nCo-Authored-By: Claude <noreply@anthropic.com>";

    public FakeGitHub()
    {
        var probe = new TcpListener(IPAddress.Loopback, 0);
        probe.Start();
        Url = $"http://127.0.0.1:{((IPEndPoint)probe.LocalEndpoint).Port}";
        probe.Stop();
        _listener.Prefixes.Add(Url + "/");
        _listener.Start();
        _ = Serve();
    }

    async Task Serve()
    {
        while (_listener.IsListening)
        {
            HttpListenerContext context;
            try { context = await _listener.GetContextAsync(); }
            catch (Exception e) when (e is HttpListenerException or ObjectDisposedException) { return; }
            var path = context.Request.Url!.AbsolutePath;
            var body = await new StreamReader(context.Request.InputStream).ReadToEndAsync();
            var method = context.Request.HttpMethod;
            if (method != "GET") lock (Writes) Writes.Add($"{method} {path} {body}");
            var (code, reply) = Answer(method, path);
            var bytes = Encoding.UTF8.GetBytes(reply);
            context.Response.StatusCode = code;
            context.Response.ContentType = "application/json";
            await context.Response.OutputStream.WriteAsync(bytes);
            context.Response.Close();
        }
    }

    (int, string) Answer(string method, string path)
    {
        var repo = $$"""{"full_name":"sam/project","owner":{"login":"sam"},"name":"project","private":false,"fork":false,"forks_count":2,"parent":null,"permissions":{"push":true,"admin":true},"default_branch":"main","html_url":"https://github.com/sam/project","clone_url":{{System.Text.Json.JsonSerializer.Serialize(CloneUrl)}},"pushed_at":"2026-01-01T00:00:00Z"}""";
        return (method, path) switch
        {
            ("GET", "/user") => (200, """{"login":"sam","id":1}"""),
            ("GET", "/repos/sam/project") => (200, repo),
            ("GET", "/user/repos") => (200, $"[{repo}]"),
            ("GET", "/repos/sam/project/pulls") => (200, """[{"number":3,"title":"Add notes","body":"Notes.\n\nCo-Authored-By: Claude <noreply@anthropic.com>","user":{"login":"sam"},"html_url":"https://github.com/sam/project/pull/3"}]"""),
            ("GET", "/repos/sam/project/issues") => (200, """[{"number":4,"title":"A bug","body":"Nothing to change.","user":{"login":"sam"},"pull_request":null}]"""),
            ("GET", "/repos/sam/project/issues/comments" or "/repos/sam/project/pulls/comments") => (200, "[]"),
            ("GET", "/repos/sam/project/pulls/3") => (200, System.Text.Json.JsonSerializer.Serialize(new { body = PullBody })),
            ("PATCH", "/repos/sam/project/pulls/3") => (200, "{}"),
            ("GET", "/repos/sam/project/branches/main/protection") => (200, """{"allow_force_pushes":{"enabled":false},"enforce_admins":{"enabled":true}}"""),
            ("PUT", "/repos/sam/project/branches/main/protection") => (200, "{}"),
            ("GET", "/repos/sam/project/rulesets") => (200, "[]"),
            _ => (404, """{"message":"Not Found"}"""),
        };
    }

    public void Dispose() => _listener.Close();
}

// The engine settings are shared, so the classes that run a real engine take turns.
[Collection("real engine")]
public class GitHubTests
{
    static void Git(string dir, params string[] args)
    {
        var info = new ProcessStartInfo("git") { WorkingDirectory = dir, UseShellExecute = false, CreateNoWindow = true };
        foreach (var a in args) info.ArgumentList.Add(a);
        using var p = Process.Start(info)!;
        p.WaitForExit();
        Assert.True(p.ExitCode == 0, $"git {string.Join(' ', args)} failed");
    }

    [RealEngineFact]
    public async Task SignInListCloneCleanTextAndPushThroughProtection()
    {
        using var box = new Sandbox();
        box.MakeRepository();
        using var github = new FakeGitHub { CloneUrl = box.Remote.Replace('\\', '/') };
        Environment.SetEnvironmentVariable("REPOZEST_GITHUB_API", github.Url);
        ServeClient client;
        try { client = box.Start(); await client.HelloAsync(); }
        finally { Environment.SetEnvironmentVariable("REPOZEST_GITHUB_API", null); }
        await using var _ = client;
        try
        {
            await client.SettingsSetAsync(backupsEnabled: false);
            var account = await client.GitHubSignInAsync("not-a-real-token");
            Assert.Equal("sam", account.Login);
            Assert.True((await client.GitHubStatusAsync()).SignedIn);

            var listed = await client.GitHubReposAsync();
            Assert.Equal("sam/project", Assert.Single(listed.Repos).FullName);

            // Nothing under an empty folder, so everything would be cloned.
            var empty = Path.Combine(box.Root, "empty");
            Directory.CreateDirectory(empty);
            Assert.Empty((await client.GitHubLocalAsync(empty)).Repos);

            var into = Path.Combine(box.Root, "clones");
            Directory.CreateDirectory(into);
            var cloned = await client.GitHubCloneAsync(["sam/project"], into);
            Assert.Empty(cloned.Failed);
            Assert.True(Directory.Exists(Path.Combine(Assert.Single(cloned.Paths), ".git")));
            await Assert.ThrowsAsync<EngineException>(() => client.GitHubCloneAsync(["someone/else"], into));

            // The repository says it lives on GitHub; git itself is sent to the local bare repository instead.
            await client.AddAsync([box.Repo]);
            Git(box.Repo, "config", "remote.origin.url", "https://github.com/sam/project.git");
            Git(box.Repo, "config", $"url.{box.Remote.Replace('\\', '/')}.insteadOf", "https://github.com/sam/project.git");

            var info = Assert.Single((await client.GitHubInfoAsync([(await client.ListAsync()).Repos.Single(r => r.Path.EndsWith("project") && !r.Path.Contains("clones")).Path])).Repos);
            Assert.Equal(2, info.Forks);

            var path = info.Path;
            var texts = await client.GitHubTextsAsync(path);
            Assert.Equal(2, texts.Total);
            Assert.Equal(3, Assert.Single(texts.Changes).Number);
            // Edited on GitHub after it was shown: left alone.
            var shown = github.PullBody;
            github.PullBody = "Rewritten in the browser.";
            var refused = await Assert.ThrowsAsync<EngineException>(() => client.GitHubCleanTextsAsync(path));
            Assert.Contains("Edited on GitHub", refused.Message);
            Assert.DoesNotContain(github.Writes, w => w.StartsWith("PATCH "));
            github.PullBody = shown;
            await client.GitHubTextsAsync(path);
            Assert.Equal(1, (await client.GitHubCleanTextsAsync(path)).Cleaned);
            Assert.Contains(github.Writes, w => w.StartsWith("PATCH /repos/sam/project/pulls/3") && !w.Contains("Claude"));

            await client.CleanAsync(path);
            github.Writes.Clear();
            var pushed = await client.GitHubPushProtectedAsync(path);
            Assert.True(pushed.Pushed);
            var puts = github.Writes.Where(w => w.StartsWith("PUT ")).ToList();
            Assert.Equal(2, puts.Count);
            Assert.Contains("\"allow_force_pushes\":true", puts[0]);
            Assert.Contains("\"allow_force_pushes\":false", puts[1]);
            Assert.Empty((await client.GitHubRestoreProtectionAsync()).Warnings);
        }
        finally
        {
            await client.SettingsSetAsync(backupsEnabled: true);
            await client.GitHubSignOutAsync();   // removes the test credential
        }
    }
}
