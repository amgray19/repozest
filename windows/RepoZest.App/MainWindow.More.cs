using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media.Imaging;
using System.Runtime.InteropServices.WindowsRuntime;
using Windows.Graphics.Imaging;
using WinRT.Interop;

namespace RepoZest.App;

/// The smaller actions: the remote ahead, the browser, Auto-Push, retries, diagnostics, and the share image.
public sealed partial class MainWindow
{
    static void CopyText(string text)
    {
        var data = new Windows.ApplicationModel.DataTransfer.DataPackage();
        data.SetText(text);
        Windows.ApplicationModel.DataTransfer.Clipboard.SetContent(data);
    }

    void OnCopyStatus(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is { } r) CopyText($"{r.Name}: {r.StatusText}\n{r.StatusDetail}");
    }

    async void OnAutoClean(object sender, RoutedEventArgs e) => await Vm.SetAutoCleanAsync(((ToggleSwitch)sender).IsOn);

    async void OnUpdateFromRemote(object sender, RoutedEventArgs e) => await Vm.TakeRemoteAsync();

    async void OnUseRemote(object sender, RoutedEventArgs e)
    {
        if (Vm.SelectedRepo is not { } repo) return;
        if (await ConfirmAsync($"Use the remote's version of {repo.Name}?", "This copy is backed up first, then its branches are moved to the remote's cleaned history. The files stay the same.", "Use Remote Version"))
            await Vm.TakeRemoteAsync(repo);
    }

    async void OnOpenRemote(object sender, RoutedEventArgs e)
    {
        if (Vm.RemoteUrl is { } url) await Windows.System.Launcher.LaunchUriAsync(url);
    }

    async void OnBranchSettings(object sender, RoutedEventArgs e)
    {
        if (Vm.RemoteUrl is { } url) await Windows.System.Launcher.LaunchUriAsync(new Uri(url + "/settings/branches"));
    }

    void OnAutoPush(object sender, RoutedEventArgs e) => WriteChoice("auto-push", AutoPushItem.IsChecked ? "1" : "0");

    async void OnRetryFailed(object sender, RoutedEventArgs e)
    {
        if (!Vm.HasFailedPushes) await ShowMessageAsync("Nothing to retry", "No push has failed since the list was last checked.");
        else await Vm.RetryFailedPushesAsync();
    }

    async void OnHookAll(object sender, RoutedEventArgs e)
    {
        if (await ConfirmAsync("Keep every repository clean as you commit?", "A commit hook removes co-author lines and \"Generated with\" footers of the AI tools RepoZest recognizes from each new commit message. A hook RepoZest didn't write is never replaced.", "Install Hooks"))
            await Vm.InstallAllHooksAsync();
    }

    async void OnExportDiagnostics(object sender, RoutedEventArgs e)
    {
        if (Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Save the Diagnostics In") is not { } folder) return;
        var version = typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "unknown";
        var text = $"RepoZest {version}\nEngine {Vm.EngineVersion}\n{Environment.OSVersion}\n\n{Vm.DiskLog?.Read() ?? Vm.LogText}";
        try { File.WriteAllText(Path.Combine(folder, "RepoZest Diagnostics.txt"), text); }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { await ShowMessageAsync("Couldn't save the diagnostics", x.Message); }
    }

    /// The "AI in This History" card as a picture.
    async void OnSaveShare(object sender, RoutedEventArgs e)
    {
        var card = (FrameworkElement)sender;
        while (card is not Border && card.Parent is FrameworkElement parent) card = parent;
        if (Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Save the Image In") is not { } folder) return;
        var button = (Button)sender;
        button.Visibility = Visibility.Collapsed;
        try
        {
            card.UpdateLayout();
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(card);
            var pixels = (await bitmap.GetPixelsAsync()).ToArray();
            using var memory = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, memory);
            encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, pixels);
            await encoder.FlushAsync();
            var bytes = new byte[memory.Size];
            await memory.AsStreamForRead().ReadExactlyAsync(bytes);
            File.WriteAllBytes(Path.Combine(folder, $"{Vm.SelectedRepo?.Name ?? "RepoZest"} AI.png"), bytes);
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { await ShowMessageAsync("Couldn't save the image", x.Message); }
        finally { button.Visibility = Visibility.Visible; }
    }
}
