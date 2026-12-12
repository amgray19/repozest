namespace RepoZest.Engine;

/// The console log on disk, for Export Diagnostics. Two files at most: the current one and the one before it.
public sealed class RotatingLog(string path, long limit = 1_000_000)
{
    readonly object _lock = new();
    string Older => path + ".1";

    public void Append(string text)
    {
        lock (_lock)
        {
            try
            {
                Directory.CreateDirectory(Path.GetDirectoryName(path)!);
                if (File.Exists(path) && new FileInfo(path).Length >= limit) File.Move(path, Older, overwrite: true);
                File.AppendAllText(path, text);
            }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { } // a log must never stop a clean
        }
    }

    public string Read()
    {
        lock (_lock)
        {
            try { return string.Concat(new[] { Older, path }.Where(File.Exists).Select(File.ReadAllText)); }
            catch (Exception e) when (e is IOException or UnauthorizedAccessException) { return ""; }
        }
    }
}
