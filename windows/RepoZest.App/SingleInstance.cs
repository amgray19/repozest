using System.IO.Pipes;
using System.Security.Cryptography;
using System.Text;

namespace RepoZest.App;

/// One RepoZest per data folder: the saved list must never have two writers. A second launch hands its folders to the first.
static class SingleInstance
{
    static readonly string Name = "RepoZest-" + Convert.ToHexString(SHA256.HashData(Encoding.UTF8.GetBytes(
        (Environment.GetEnvironmentVariable("APPDATA") ?? "").ToUpperInvariant() + "|" + Environment.UserName)))[..16];
    static Mutex? _held;

    public static bool IsFirst()
    {
        _held = new Mutex(true, Name, out var first);
        return first;
    }

    public static void HandOver(IReadOnlyList<string> folders)
    {
        try
        {
            using var pipe = new NamedPipeClientStream(".", Name, PipeDirection.Out, PipeOptions.CurrentUserOnly);
            pipe.Connect(5000);
            using var writer = new StreamWriter(pipe);
            foreach (var folder in folders) writer.WriteLine(folder);
        }
        catch (Exception e) when (e is IOException or TimeoutException or UnauthorizedAccessException) { }
    }

    /// Calls `received` with each later launch's folders (none means "just show the window").
    public static async void Listen(Action<IReadOnlyList<string>> received)
    {
        while (true)
        {
            try
            {
                using var pipe = new NamedPipeServerStream(Name, PipeDirection.In, 1, PipeTransmissionMode.Byte,
                    PipeOptions.Asynchronous | PipeOptions.CurrentUserOnly);
                await pipe.WaitForConnectionAsync();
                using var reader = new StreamReader(pipe);
                var folders = new List<string>();
                while (await reader.ReadLineAsync() is { } line) folders.Add(line);
                received(folders);
            }
            catch (IOException) { await Task.Delay(500); }
        }
    }
}
