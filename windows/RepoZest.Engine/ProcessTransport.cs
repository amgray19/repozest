using System.ComponentModel;
using System.Diagnostics;
using System.Text;

namespace RepoZest.Engine;

/// Where the engine executable is: REPOZEST_ENGINE, else repozest.exe or RepoZestCLI.exe beside the app.
public static class EngineLocator
{
    public const string EnvironmentVariable = "REPOZEST_ENGINE";

    public static string Find()
    {
        var fromEnvironment = Environment.GetEnvironmentVariable(EnvironmentVariable);
        if (!string.IsNullOrWhiteSpace(fromEnvironment))
        {
            if (File.Exists(fromEnvironment)) return fromEnvironment;
            throw new EngineException($"{EnvironmentVariable} points to {fromEnvironment}, but no file is there.");
        }
        foreach (var name in new[] { "repozest.exe", "RepoZestCLI.exe" })
        {
            var beside = Path.Combine(AppContext.BaseDirectory, name);
            if (File.Exists(beside)) return beside;
        }
        throw new EngineException(
            $"RepoZest could not find its engine. Put repozest.exe or RepoZestCLI.exe next to the app, or set {EnvironmentVariable} to its path.");
    }
}

/// Runs `<engine> serve [--data-folder dir]` with redirected, BOM-free UTF-8 pipes and no console window.
public sealed class ProcessTransport : IServeTransport
{
    const int ErrorLimit = 4000;

    readonly Process _process;
    readonly StringBuilder _stderr = new();

    public ProcessTransport(string enginePath, string? dataFolder = null)
    {
        var utf8 = new UTF8Encoding(false);
        var info = new ProcessStartInfo(enginePath)
        {
            UseShellExecute = false,
            CreateNoWindow = true,
            RedirectStandardInput = true,
            RedirectStandardOutput = true,
            RedirectStandardError = true,
            StandardInputEncoding = utf8,
            StandardOutputEncoding = utf8,
            StandardErrorEncoding = utf8,
        };
        info.ArgumentList.Add("serve");
        if (dataFolder is not null)
        {
            info.ArgumentList.Add("--data-folder");
            info.ArgumentList.Add(dataFolder);
        }
        try
        {
            _process = Process.Start(info) ?? throw new EngineException($"RepoZest could not start its engine at {enginePath}.");
        }
        catch (Win32Exception e)
        {
            throw new EngineException($"RepoZest could not start its engine at {enginePath}: {e.Message}");
        }
        _process.ErrorDataReceived += (_, e) =>
        {
            if (e.Data is null) return;
            lock (_stderr)
                if (_stderr.Length < ErrorLimit) _stderr.AppendLine(e.Data);
        };
        _process.BeginErrorReadLine(); // read so the pipe never fills
    }

    public string ErrorOutput
    {
        get { lock (_stderr) return _stderr.ToString(); }
    }

    public Task WriteLineAsync(string line) => _process.StandardInput.WriteAsync(line + "\n"); // AutoFlush is on

    public Task<string?> ReadLineAsync() => _process.StandardOutput.ReadLineAsync();

    public void CloseInput()
    {
        try { _process.StandardInput.Close(); }
        catch (IOException) { }
        catch (InvalidOperationException) { }
    }

    public ValueTask DisposeAsync()
    {
        _process.Dispose(); // releases handles; never kills, so a running clean finishes
        return ValueTask.CompletedTask;
    }
}
