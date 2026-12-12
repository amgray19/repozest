using Microsoft.UI.Xaml;

namespace RepoZest.App;

public partial class App : Application
{
    Window? _window;

    public App() => InitializeComponent();

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        // Folders from the command line: File Explorer's "Clean with RepoZest" passes one.
        var folders = Environment.GetCommandLineArgs().Skip(1).Where(Directory.Exists).Select(Path.GetFullPath).ToList();
        if (!SingleInstance.IsFirst())
        {
            SingleInstance.HandOver(folders);
            Exit();
            return;
        }
        var window = new MainWindow(folders);
        _window = window;
        window.Activate();
        SingleInstance.Listen(more => window.DispatcherQueue.TryEnqueue(() => window.Open(more)));
    }
}
