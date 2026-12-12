using System.Runtime.CompilerServices;

namespace RepoZest.Engine.Tests;

static class TestSettings
{
    /// Engines these tests start keep their settings away from the real app's (debug engine builds read this).
    [ModuleInitializer]
    internal static void Isolate() =>
        Environment.SetEnvironmentVariable("REPOZEST_DEFAULTS_SUITE", "com.leftwardlabs.repozest.tests");
}
