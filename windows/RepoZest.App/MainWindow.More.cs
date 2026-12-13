using RepoZest.Engine;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Media;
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

    async void OnRetryFailed(object sender, RoutedEventArgs e)
    {
        if (!Vm.HasFailedPushes) await ShowMessageAsync("Nothing to retry", "No push has failed since the list was last checked.");
        else await PrepareRunAsync(Vm.FailedRepos(), pushOnly: true);
    }

    async void OnHookAll(object sender, RoutedEventArgs e)
    {
        if (await ConfirmAsync("Keep every repository clean as you commit?", "A commit hook removes co-author lines and \"Generated with\" footers of the AI tools RepoZest recognizes from each new commit message. A hook RepoZest didn't write is never replaced.", "Install Hooks"))
            await Vm.ApplyHooksAsync(true);
    }

    async void OnExportDiagnostics(object sender, RoutedEventArgs e)
    {
        if (Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Save the Diagnostics In") is not { } folder) return;
        var version = typeof(MainWindow).Assembly.GetName().Version?.ToString(3) ?? "unknown";
        var text = $"RepoZest {version}\nEngine {Vm.EngineVersion}\n{Environment.OSVersion}\n\n{Vm.DiskLog?.Read() ?? Vm.LogText}";
        try { File.WriteAllText(RepoZest.Engine.ViewModels.PathText.Unused(folder, "RepoZest Diagnostics.txt"), text); }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { await ShowMessageAsync("Couldn't save the diagnostics", x.Message); }
    }

    // MARK: the AI in This History chart

    /// The design doc's series colors, light and dark where they differ.
    static readonly Dictionary<string, (uint Light, uint Dark)> ToolColors = new()
    {
        ["People"] = (0x8C8E8E93, 0x8C8E8E93), ["Claude Code"] = (0xFFFF9500, 0xFFFF9F0A), ["GitHub Copilot"] = (0xFF007AFF, 0xFF0A84FF),
        ["Cursor"] = (0xFFAF52DE, 0xFFBF5AF2), ["Aider"] = (0xFF34C759, 0xFF30D158), ["Google Jules"] = (0xFFFF2D55, 0xFFFF375F),
        ["Gemini Code Assist"] = (0xFF32ADE6, 0xFF64D2FF), ["Devin"] = (0xFF5856D6, 0xFF5E5CE6), ["OpenAI Codex"] = (0xFF00C7BE, 0xFF63E6E2),
        ["Windsurf"] = (0xFF30B0C7, 0xFF40C8E0), ["Other AI"] = (0xFFFFCC00, 0xFFFFD60A),
    };

    SolidColorBrush ToolBrush(string tool)
    {
        var pair = ToolColors.GetValueOrDefault(tool, ToolColors["Other AI"]);
        var c = Root.ActualTheme == ElementTheme.Dark ? pair.Dark : pair.Light;
        return new SolidColorBrush(Windows.UI.Color.FromArgb((byte)(c >> 24), (byte)(c >> 16), (byte)(c >> 8), (byte)c));
    }

    static string MonthName(int month) =>
        new DateTime(month / 12, month % 12 + 1, 1).ToString("MMM yyyy", System.Globalization.CultureInfo.GetCultureInfo("en-US"));

    void DrawShare()
    {
        ShareChart.Children.Clear();
        if (Vm.Share is { } share) FillShare(ShareChart, share);
    }

    /// Stacked monthly bars, 180 tall, with the counts at the right and the months below, as on the Mac.
    void FillShare(Panel into, ShareResult share)
    {
        into.Children.Add(new TextBlock { Text = $"{share.Percent}% of {(share.Commits == 1 ? "1 commit" : $"{share.Commits} commits")} had an AI tool as author, co-author, or footer", FontSize = 13, TextWrapping = TextWrapping.Wrap });
        var tools = share.ByTool.OrderByDescending(t => t.Value).Select(t => t.Key).Prepend("People").ToList();
        var months = (share.Months ?? []).GroupBy(m => m.Month.ToLocalTime().Year * 12 + m.Month.ToLocalTime().Month - 1).ToDictionary(g => g.Key, g => g.ToList());
        if (months.Count > 0) into.Children.Add(Bars(months, tools));
        foreach (var tool in tools)
        {
            var count = tool == "People" ? share.Commits - share.AiCommits : share.ByTool[tool];
            into.Children.Add(new StackPanel
            {
                Orientation = Orientation.Horizontal, Spacing = 8,
                Children = { new Border { Width = 10, Height = 10, CornerRadius = new CornerRadius(5), Background = ToolBrush(tool), VerticalAlignment = VerticalAlignment.Center }, new TextBlock { Text = $"{tool}  {count}", FontSize = 12 } },
            });
        }
    }

    Grid Bars(Dictionary<int, List<ShareMonth>> months, List<string> tools)
    {
        const double height = 180;
        var (first, last) = (months.Keys.Min(), months.Keys.Max());
        var most = Math.Max(1, months.Values.Max(m => m.Sum(x => x.Commits)));
        // A round step (1, 2, or 5 times a power of ten) that gives about four lines.
        var rough = most / 4.0;
        var power = Math.Pow(10, Math.Floor(Math.Log10(Math.Max(rough, 1))));
        var step = (int)Math.Max(1, power * (rough / power <= 1 ? 1 : rough / power <= 2 ? 2 : rough / power <= 5 ? 5 : 10));
        var top = (most + step - 1) / step * step;

        var chart = new Grid { ColumnSpacing = 6, RowSpacing = 4, Margin = new Thickness(0, 8, 0, 0) };
        chart.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
        chart.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        chart.RowDefinitions.Add(new RowDefinition { Height = new GridLength(height) });
        chart.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        var lines = new Grid();
        var counts = new Grid { MinWidth = 24 };
        Grid.SetColumn(counts, 1);
        for (var value = 0; value <= top; value += step)
        {
            var y = height * (top - value) / top;
            lines.Children.Add(new Border { Height = 1, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, y, 0, -1), Background = ToolBrush("People"), Opacity = 0.3 });
            counts.Children.Add(new TextBlock { Text = value.ToString(), FontSize = 11, Opacity = 0.7, VerticalAlignment = VerticalAlignment.Top, Margin = new Thickness(0, y - 8, 0, -8) });
        }
        var bars = new Grid { ColumnSpacing = 2 };
        var names = new Grid { ColumnSpacing = 2 };
        Grid.SetRow(names, 1);
        var count = last - first + 1;
        var every = (int)Math.Ceiling(count / 6.0);
        // Every month from the first to the last, so a quiet stretch stays a gap.
        for (var i = 0; i < count; i++)
        {
            bars.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            names.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1, GridUnitType.Star) });
            var column = new StackPanel { VerticalAlignment = VerticalAlignment.Bottom };
            foreach (var part in months.GetValueOrDefault(first + i, []).OrderByDescending(x => tools.IndexOf(x.Tool)))
            {
                var bar = new Border { Height = height * part.Commits / top, Background = ToolBrush(part.Tool) };
                ToolTipService.SetToolTip(bar, $"{MonthName(first + i)}: {part.Tool}, {part.Commits}");
                column.Children.Add(bar);
            }
            Grid.SetColumn(column, i);
            bars.Children.Add(column);
            if (i % every != 0 || (i > 0 && count - i < every)) continue;
            var name = new TextBlock { Text = MonthName(first + i), FontSize = 11, Opacity = 0.7 };
            Grid.SetColumn(name, i);
            Grid.SetColumnSpan(name, Math.Min(every, count - i));
            names.Children.Add(name);
        }
        chart.Children.Add(lines);
        chart.Children.Add(bars);
        chart.Children.Add(counts);
        chart.Children.Add(names);
        return chart;
    }

    /// The chart as the Mac saves it: 760 wide at 2x, the repository's name above and the credit below. It is a copy of
    /// its own, off to the side, so the card's width doesn't clip or stretch it.
    async Task<byte[]> ShareImageAsync(ShareResult share, string name)
    {
        var picture = new StackPanel
        {
            Width = 760, Padding = new Thickness(28), Spacing = 10,
            Background = new SolidColorBrush(Root.ActualTheme == ElementTheme.Dark ? Windows.UI.Color.FromArgb(255, 30, 30, 30) : Microsoft.UI.Colors.White),
        };
        picture.Children.Add(new TextBlock { Text = name, FontSize = 18, FontWeight = Microsoft.UI.Text.FontWeights.Bold });
        FillShare(picture, share);
        picture.Children.Add(new TextBlock { Text = "Made with RepoZest by Leftward Labs", FontSize = 11, Opacity = 0.7 });
        var aside = new Canvas { IsHitTestVisible = false, Children = { picture } };
        Canvas.SetLeft(picture, -10000);
        Root.Children.Add(aside);
        try
        {
            picture.UpdateLayout();
            var bitmap = new RenderTargetBitmap();
            await bitmap.RenderAsync(picture, 1520, (int)(picture.ActualHeight * 2));
            var pixels = (await bitmap.GetPixelsAsync()).ToArray();
            using var memory = new Windows.Storage.Streams.InMemoryRandomAccessStream();
            var encoder = await BitmapEncoder.CreateAsync(BitmapEncoder.PngEncoderId, memory);
            encoder.SetPixelData(BitmapPixelFormat.Bgra8, BitmapAlphaMode.Premultiplied, (uint)bitmap.PixelWidth, (uint)bitmap.PixelHeight, 96, 96, pixels);
            await encoder.FlushAsync();
            var bytes = new byte[memory.Size];
            memory.Seek(0);
            await memory.AsStreamForRead().ReadExactlyAsync(bytes);
            return bytes;
        }
        finally
        {
            Root.Children.Remove(aside);
        }
    }

    async void OnSaveShare(object sender, RoutedEventArgs e)
    {
        if (Vm.Share is not { } share || Vm.SelectedRepo is not { } repo) return;
        if (Win32FolderPicker.Pick(WindowNative.GetWindowHandle(this), "Save the Image In") is not { } folder) return;
        try { File.WriteAllBytes(RepoZest.Engine.ViewModels.PathText.Unused(folder, $"{repo.Name} AI share.png"), await ShareImageAsync(share, repo.Name)); }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException) { await ShowMessageAsync("Couldn't save the image", x.Message); }
    }

    /// The Windows share sheet, with the same picture and words as the Mac's.
    async void OnShare(object sender, RoutedEventArgs e)
    {
        if (Vm.Share is not { } share || Vm.SelectedRepo is not { } repo) return;
        try
        {
            var file = Path.Combine(Path.GetTempPath(), $"{repo.Name} AI share.png");
            File.WriteAllBytes(file, await ShareImageAsync(share, repo.Name));
            var image = await Windows.Storage.StorageFile.GetFileFromPathAsync(file);
            var window = WindowNative.GetWindowHandle(this);
            var manager = Windows.ApplicationModel.DataTransfer.DataTransferManagerInterop.GetForWindow(window);
            Windows.Foundation.TypedEventHandler<Windows.ApplicationModel.DataTransfer.DataTransferManager, Windows.ApplicationModel.DataTransfer.DataRequestedEventArgs>? fill = null;
            fill = (_, args) =>
            {
                manager.DataRequested -= fill;
                args.Request.Data.Properties.Title = $"AI in {repo.Name}";
                args.Request.Data.SetText($"{share.Percent}% of commits in {repo.Name} had an AI tool as author, co-author, or footer. Made with RepoZest by Leftward Labs.");
                args.Request.Data.SetStorageItems([image]);
            };
            manager.DataRequested += fill;
            Windows.ApplicationModel.DataTransfer.DataTransferManagerInterop.ShowShareUIForWindow(window);
        }
        catch (Exception x) when (x is IOException or UnauthorizedAccessException or System.Runtime.InteropServices.COMException)
        {
            await ShowMessageAsync("Couldn't share the image", x.Message);
        }
    }
}
