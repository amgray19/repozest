using System.Text.RegularExpressions;
using Xunit;

namespace RepoZest.Engine.Tests;

/// The shipped Help is the design doc's copy: it may leave sentences out, never change them.
public class HelpTextTests
{
    static string Root()
    {
        var dir = new DirectoryInfo(AppContext.BaseDirectory);
        while (dir is not null && !File.Exists(Path.Combine(dir.FullName, "Package.swift"))) dir = dir.Parent;
        return dir?.FullName ?? throw new InvalidOperationException("The repository root was not found.");
    }

    [Fact]
    public void EveryShippedSentenceIsInTheDesignDoc()
    {
        var doc = File.ReadAllText(Path.Combine(Root(), "docs", "design", "windows-help.md")).Replace("\r\n", "\n");
        var shipped = File.ReadAllText(Path.Combine(Root(), "windows", "RepoZest.App", "Assets", "help.md")).Replace("\r\n", "\n");
        var sentences = shipped.Split('\n', StringSplitOptions.RemoveEmptyEntries)
            .Where(l => !l.StartsWith('`') && !l.StartsWith("# "))
            .SelectMany(l => Regex.Split(l, @"(?<=[.:])\s+(?=[A-Z*])"))
            .ToList();
        Assert.NotEmpty(sentences);
        Assert.All(sentences, s => Assert.Contains(s, doc));
    }
}
