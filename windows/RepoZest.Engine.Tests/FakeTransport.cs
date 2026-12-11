using System.Text.Json;
using System.Threading.Channels;
using RepoZest.Engine;

namespace RepoZest.Engine.Tests;

/// An in-memory engine: records what the client writes and lets a test (or a responder) answer.
sealed class FakeTransport : IServeTransport
{
    readonly Channel<string> _fromEngine = Channel.CreateUnbounded<string>();
    readonly List<string> _written = [];

    /// Called synchronously for every request line the client writes.
    public Action<JsonElement>? OnRequest { get; set; }

    public string ErrorOutput { get; set; } = "";

    public IReadOnlyList<string> Written
    {
        get { lock (_written) return _written.ToList(); }
    }

    public Task WriteLineAsync(string line)
    {
        lock (_written) _written.Add(line);
        if (OnRequest is not null)
        {
            using var doc = JsonDocument.Parse(line);
            OnRequest(doc.RootElement);
        }
        return Task.CompletedTask;
    }

    public async Task<string?> ReadLineAsync()
    {
        try { return await _fromEngine.Reader.ReadAsync(); }
        catch (ChannelClosedException) { return null; }
    }

    public void CloseInput() => Exit();

    public ValueTask DisposeAsync() => ValueTask.CompletedTask;

    /// A raw stdout line.
    public void Send(string line) => _fromEngine.Writer.TryWrite(line);

    /// The engine's stdout ends, as when the process exits.
    public void Exit() => _fromEngine.Writer.TryComplete();

    /// Waits until the client has written `count` lines.
    public async Task WaitForWrites(int count)
    {
        for (var i = 0; i < 500 && Written.Count < count; i++) await Task.Delay(10);
        Assert.True(Written.Count >= count, $"expected {count} written lines, saw {Written.Count}");
    }

    /// Answers every request by method name. A handler returns JSON objects without an id (`{"result":...}`,
    /// `{"event":"log","text":"..."}`); the responder adds the request's id to each and sends them in order.
    public void Respond(Dictionary<string, Func<JsonElement, string[]>> handlers) => OnRequest = request =>
    {
        var id = request.GetProperty("id").GetInt32();
        var method = request.GetProperty("method").GetString()!;
        var args = request.TryGetProperty("params", out var p) ? p.Clone() : default;
        var lines = handlers.TryGetValue(method, out var handler)
            ? handler(args)
            : new[] { "{\"error\":{\"message\":\"No handler for " + method + ".\"}}" };
        foreach (var fragment in lines) Send("{\"id\":" + id + "," + fragment[1..]);
    };
}
