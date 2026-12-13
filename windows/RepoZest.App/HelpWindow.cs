using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Windowing;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Documents;
using Microsoft.UI.Xaml.Markup;
using Microsoft.UI.Xaml.Media;
using Windows.System;

namespace RepoZest.App;

/// "RepoZest Help", its own window: topics with search on the left, the topic on the right.
/// The words are Assets/help.md, taken from docs/design/windows-help.md.
public sealed class HelpWindow : Window
{
    sealed record Topic(string Title, string Icon, string[] Blocks);

    readonly List<Topic> _topics = Load();
    readonly ListView _list = new() { SelectionMode = ListViewSelectionMode.Single };
    readonly TextBox _search = new() { PlaceholderText = "Search Help" };
    readonly TextBlock _none = new() { Text = "No results", Opacity = 0.7, Margin = new Thickness(12), Visibility = Visibility.Collapsed };
    readonly StackPanel _page = new() { Spacing = 12, MaxWidth = 640, Padding = new Thickness(32), HorizontalAlignment = HorizontalAlignment.Left };
    readonly ScrollViewer _scroll;
    List<Topic> _shown = [];

    public HelpWindow(ElementTheme theme)
    {
        Title = "RepoZest Help";
        _scroll = new ScrollViewer { Content = _page };
        _search.TextChanged += (_, _) => Filter();
        _list.SelectionChanged += (_, _) => { if (_list.SelectedIndex >= 0) Show(_shown[_list.SelectedIndex]); };
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(_search, "Search Help");
        Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(_list, "Help topics");

        var side = new Grid { RowSpacing = 8, Padding = new Thickness(12) };
        side.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        side.RowDefinitions.Add(new RowDefinition());
        side.Children.Add(_search);
        Grid.SetRow(_list, 1);
        Grid.SetRow(_none, 1);
        side.Children.Add(_list);
        side.Children.Add(_none);

        var root = new Grid { RequestedTheme = theme };
        root.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(280) });
        root.ColumnDefinitions.Add(new ColumnDefinition());
        root.Children.Add(side);
        Grid.SetColumn(_scroll, 1);
        root.Children.Add(_scroll);
        Content = root;

        root.Loaded += (_, _) =>
        {
            // The same backdrop as every other window.
            var dark = root.ActualTheme == ElementTheme.Dark ? 1 : 0;
            var image = new Microsoft.UI.Xaml.Media.Imaging.BitmapImage(new Uri($"ms-appx:///Assets/backdrop-{(dark == 1 ? "dark" : "light")}.png"));
            root.Background = new ImageBrush { ImageSource = image, Stretch = Stretch.UniformToFill };
            // The system title bar follows the window's theme.
            _ = DwmSetWindowAttribute(WinRT.Interop.WindowNative.GetWindowHandle(this), 20, ref dark, sizeof(int));
            var scale = root.XamlRoot.RasterizationScale;
            KeepAtLeast(AppWindow, (int)(760 * scale), (int)(480 * scale));
            AppWindow.Resize(new Windows.Graphics.SizeInt32((int)(960 * scale), (int)(680 * scale)));
        };
        Filter();
    }

    [System.Runtime.InteropServices.DllImport("dwmapi.dll")]
    static extern int DwmSetWindowAttribute(IntPtr window, int attribute, ref int value, int size);

    /// Windows App SDK 1.6 has no minimum size setting, so a window shrunk past it is put back.
    internal static void KeepAtLeast(AppWindow window, int width, int height) => KeepAtLeast(window, () => new(width, height));

    internal static void KeepAtLeast(AppWindow window, Func<Windows.Graphics.SizeInt32> least) => window.Changed += (w, args) =>
    {
        if (!args.DidSizeChange || w.Presenter is not OverlappedPresenter { State: OverlappedPresenterState.Restored }) return;
        var min = least();
        if (w.Size.Width < min.Width || w.Size.Height < min.Height)
            w.Resize(new Windows.Graphics.SizeInt32(Math.Max(w.Size.Width, min.Width), Math.Max(w.Size.Height, min.Height)));
    };

    static List<Topic> Load()
    {
        var text = File.ReadAllText(Path.Combine(AppContext.BaseDirectory, "Assets", "help.md")).Replace("\r\n", "\n");
        var topics = new List<Topic>();
        foreach (var chunk in ("\n" + text).Split("\n# ", StringSplitOptions.RemoveEmptyEntries))
        {
            var blocks = chunk.Split("\n\n", StringSplitOptions.RemoveEmptyEntries | StringSplitOptions.TrimEntries);
            var icon = blocks.Length > 1 ? blocks[1].Split("icon: ").Last().TrimEnd('`') : "";
            if (blocks.Length > 2) topics.Add(new Topic(blocks[0], icon, blocks[2..]));
        }
        return topics;
    }

    void Filter()
    {
        var q = _search.Text.Trim();
        var keep = _list.SelectedIndex >= 0 && _list.SelectedIndex < _shown.Count ? _shown[_list.SelectedIndex] : null;
        _shown = _topics.Where(t => q.Length == 0 || t.Title.Contains(q, StringComparison.CurrentCultureIgnoreCase)
            || t.Blocks.Any(b => b.Replace("**", "").Contains(q, StringComparison.CurrentCultureIgnoreCase))).ToList();
        _list.Items.Clear();
        foreach (var t in _shown)
        {
            // A Grid, not a horizontal StackPanel: the title gets the width left over, so a long one wraps.
            var row = new Grid { ColumnSpacing = 10, Padding = new Thickness(0, 6, 0, 6), ColumnDefinitions = { new() { Width = GridLength.Auto }, new() } };
            var title = new TextBlock { Text = t.Title, TextWrapping = TextWrapping.WrapWholeWords, VerticalAlignment = VerticalAlignment.Center };
            Grid.SetColumn(title, 1);
            row.Children.Add(Icon(t.Icon, 16));
            row.Children.Add(title);
            Microsoft.UI.Xaml.Automation.AutomationProperties.SetName(row, t.Title);
            _list.Items.Add(row);
        }
        _none.Visibility = _shown.Count == 0 ? Visibility.Visible : Visibility.Collapsed;
        if (_shown.Count == 0) _page.Children.Clear();
        else _list.SelectedIndex = keep is not null && _shown.Contains(keep) ? _shown.IndexOf(keep) : 0;
    }

    void Show(Topic topic)
    {
        _page.Children.Clear();
        _page.Children.Add(new StackPanel
        {
            Orientation = Orientation.Horizontal, Spacing = 12,
            Children = { Icon(topic.Icon, 26), new TextBlock { Text = topic.Title, FontSize = 26, FontWeight = FontWeights.SemiBold } },
        });
        foreach (var block in topic.Blocks)
        {
            if (block.StartsWith("## "))
                _page.Children.Add(new TextBlock { Text = block[3..], FontSize = 16, FontWeight = FontWeights.SemiBold, Margin = new Thickness(0, 8, 0, 0), TextWrapping = TextWrapping.WrapWholeWords });
            else if (block.StartsWith("| "))
                _page.Children.Add(Keys(block));
            else if (block.StartsWith("- "))
                foreach (var line in block.Split('\n'))
                    {
                    var item = Paragraph("\u2022  " + line[2..]);
                    item.Margin = new Thickness(24, -6, 0, 0); // indented, and closer together than paragraphs
                    _page.Children.Add(item);
                }
            else
                _page.Children.Add(Paragraph(block));
        }
        _scroll.ChangeView(null, 0, null, true);
    }

    static RichTextBlock Paragraph(string text)
    {
        var p = new Paragraph();
        var parts = text.Split("**");
        for (var i = 0; i < parts.Length; i++)
            p.Inlines.Add(new Run { Text = parts[i], FontWeight = i % 2 == 1 ? FontWeights.Bold : FontWeights.Normal });
        return new RichTextBlock { Blocks = { p }, TextWrapping = TextWrapping.WrapWholeWords };
    }

    static Grid Keys(string block)
    {
        var grid = new Grid { ColumnSpacing = 24, RowSpacing = 6 };
        grid.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        grid.ColumnDefinitions.Add(new ColumnDefinition());
        foreach (var (line, row) in block.Split('\n').Select((l, i) => (l, i)))
        {
            var cells = line.Trim('|', ' ').Split(" | ", 2);
            if (cells.Length < 2) continue;
            grid.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
            var key = new TextBlock { Text = cells[0], FontFamily = new FontFamily("Cascadia Mono, Consolas"), Opacity = 0.7, IsTextSelectionEnabled = true };
            var action = new TextBlock { Text = cells[1], IsTextSelectionEnabled = true, TextWrapping = TextWrapping.WrapWholeWords };
            Grid.SetRow(key, row);
            Grid.SetRow(action, row);
            Grid.SetColumn(action, 1);
            grid.Children.Add(key);
            grid.Children.Add(action);
        }
        return grid;
    }

    /// Fluent UI System Icons (MIT), each element with its own geometry.
    static Viewbox Icon(string name, double size)
    {
        if (!Icons.TryGetValue(name, out var icon)) return new Viewbox { Width = size, Height = size };
        var path = (PathIcon)XamlReader.Load($"<PathIcon xmlns='http://schemas.microsoft.com/winfx/2006/xaml/presentation' Width='{icon.Size}' Height='{icon.Size}' Data='{icon.Data}'/>");
        return new Viewbox { Width = size, Height = size, Child = path };
    }

    static readonly Dictionary<string, (string Data, int Size)> Icons = new()
    {
        ["CheckmarkStarburst"] = ("F1 M6.34664 3.75199C6.83576 2.31412 8.39803 1.54509 9.8359 2.03422C9.94836 2.07247 10.0584 2.11749 10.165 2.16996L11.4482 2.80179C11.7962 2.97298 12.2038 2.97304 12.5517 2.80179L13.8349 2.16996C15.1975 1.49933 16.8458 2.0604 17.5166 3.42288L17.5898 3.58499L17.6533 3.75199L18.1133 5.1055C18.2382 5.47286 18.5271 5.76178 18.8945 5.88674L20.248 6.3467C21.6858 6.83589 22.4549 8.39814 21.9658 9.83595C21.9275 9.94845 21.8816 10.0584 21.8291 10.1651L21.1982 11.4473C21.0268 11.7954 21.0268 12.2036 21.1982 12.5518L21.8291 13.835C22.4998 15.1975 21.9396 16.8457 20.5771 17.5166C20.4705 17.5691 20.3605 17.615 20.248 17.6533L18.8945 18.1133C18.5271 18.2382 18.2382 18.5271 18.1133 18.8945L17.6533 20.248C17.1641 21.6857 15.6018 22.4547 14.164 21.9658C14.0515 21.9275 13.9415 21.8816 13.8349 21.8291L12.5517 21.1972C12.2039 21.0261 11.7961 21.0262 11.4482 21.1972L10.165 21.8291C8.80254 22.4999 7.15434 21.9394 6.48336 20.5771C6.4309 20.4706 6.3849 20.3605 6.34664 20.248L5.88668 18.8945C5.76171 18.5271 5.4728 18.2382 5.10543 18.1133L3.75191 17.6533C2.31414 17.1642 1.54521 15.6018 2.03413 14.1641C2.07236 14.0517 2.11747 13.9415 2.16988 13.835L2.80171 12.5518C2.97309 12.2036 2.97311 11.7954 2.80171 11.4473L2.16988 10.1651C1.4991 8.80254 2.06036 7.15432 3.42281 6.48342C3.52943 6.43093 3.63939 6.38498 3.75191 6.3467L5.10543 5.88674C5.4728 5.76177 5.76171 5.47287 5.88668 5.1055L6.34664 3.75199ZM16.1084 3.97366C15.7725 3.43647 15.0777 3.22979 14.497 3.51566L13.2148 4.14749C12.4489 4.52458 11.551 4.52458 10.7851 4.14749L9.50289 3.51566C9.45442 3.4918 9.40365 3.47153 9.3525 3.45413C8.69901 3.23201 7.98886 3.58191 7.76656 4.23538L7.3066 5.58889C7.03163 6.39693 6.39688 7.03174 5.58882 7.30666L4.23531 7.76662C4.18416 7.78402 4.13338 7.80526 4.08492 7.82912C3.46598 8.1342 3.2118 8.88281 3.51656 9.50197L4.14742 10.7852C4.5245 11.5511 4.5245 12.4489 4.14742 13.2148L3.51656 14.4971C3.49273 14.5455 3.47144 14.5954 3.45406 14.6465C3.23173 15.3001 3.58173 16.0101 4.23531 16.2324L5.58882 16.6934C6.39691 16.9683 7.0317 17.603 7.3066 18.4111L7.76656 19.7646C7.78395 19.8158 7.80521 19.8656 7.82906 19.914C8.134 20.5334 8.88353 20.7883 9.50289 20.4834L10.7851 19.8515C11.551 19.4745 12.449 19.4745 13.2148 19.8515L14.497 20.4834C14.5454 20.5072 14.5954 20.5285 14.6465 20.5459C15.3 20.7682 16.01 20.4181 16.2324 19.7646L16.6933 18.4111C16.9683 17.6029 17.6029 16.9683 18.4111 16.6934L19.7646 16.2324C19.8157 16.2151 19.8657 16.1947 19.914 16.1709C20.5334 15.866 20.7883 15.1164 20.4834 14.4971L19.8525 13.2148C19.4754 12.4489 19.4754 11.5511 19.8525 10.7852L20.4834 9.50197C20.5072 9.45357 20.5285 9.40363 20.5459 9.35255C20.768 8.69906 20.4181 7.98892 19.7646 7.76662L18.4111 7.30666C17.603 7.03177 16.9683 6.39694 16.6933 5.58889L16.2324 4.23538L16.2041 4.15921L16.1709 4.08499L16.1084 3.97366ZM15.2197 8.96974C15.5126 8.67687 15.9873 8.6769 16.2802 8.96974C16.5731 9.26264 16.5731 9.7374 16.2802 10.0303L11.2802 15.0303C10.9873 15.3231 10.5126 15.3231 10.2197 15.0303L7.71969 12.5303C7.42686 12.2374 7.42687 11.7626 7.71969 11.4697C8.01256 11.1769 8.48734 11.1769 8.78023 11.4697L10.75 13.4395L15.2197 8.96974Z", 24),
        ["Key"] = ("F1 M18.25 7a1.25 1.25 0 1 1-2.5 0 1.25 1.25 0 0 1 2.5 0M15.5 2.05A6.55 6.55 0 0 0 9.06 9.7q.02.16-.07.25l-6.24 6.23c-.51.52-.8 1.22-.8 1.95v2.17c0 .97.78 1.75 1.75 1.75h2.5c.97 0 1.75-.78 1.75-1.75v-1.25H9.7c.69 0 1.25-.56 1.25-1.25v-1.75h1.75c.67 0 1.22-.54 1.25-1.2q.75.19 1.55.2a6.55 6.55 0 0 0 6.55-6.55 6.47 6.47 0 0 0-6.55-6.45M10.45 8.6a5.05 5.05 0 0 1 5.05-5.05c2.8 0 5.05 2.18 5.05 4.95a5.05 5.05 0 0 1-7.06 4.61.75.75 0 0 0-1.04.69v.75H10.7c-.7 0-1.25.56-1.25 1.25v1.75H7.7c-.7 0-1.25.56-1.25 1.25v1.5c0 .14-.11.25-.25.25H3.7a.25.25 0 0 1-.25-.25v-2.17q0-.51.37-.89l6.23-6.23c.42-.42.58-1 .49-1.57q-.1-.45-.1-.84", 24),
        ["WindowApps"] = ("F1 M6.25 3A3.25 3.25 0 0 0 3 6.25v11.5C3 19.55 4.46 21 6.25 21h2.76L9 20.75V19.5H6.25c-.97 0-1.75-.78-1.75-1.75V8.5h15V9H21V6.26C21 4.45 19.54 3 17.75 3zM19.5 7h-15v-.75c0-.97.78-1.75 1.75-1.75h11.5c.97 0 1.75.78 1.75 1.75zm-7.25 8.5h3.25v-3.25c0-1.24 1-2.25 2.25-2.25h3c1.24 0 2.25 1 2.25 2.25v7.5c0 1.8-1.46 3.25-3.25 3.25h-7.5C11.01 23 10 22 10 20.75v-3c0-1.24 1-2.25 2.25-2.25M17 12.25v3.25h4.5v-3.25a.75.75 0 0 0-.75-.75h-3a.75.75 0 0 0-.75.75m-1.5 9.25V17h-3.25a.75.75 0 0 0-.75.75v3c0 .41.34.75.75.75zM17 17v4.5h2.75c.97 0 1.75-.78 1.75-1.75V17z", 24),
        ["Link"] = ("F1 M9.25 7a.75.75 0 0 1 .11 1.5H7a3.5 3.5 0 0 0-.2 7h2.45a.75.75 0 0 1 .11 1.5H7a5 5 0 0 1-.25-10h2.5M17 7a5 5 0 0 1 .25 10h-2.5a.75.75 0 0 1-.11-1.5H17a3.5 3.5 0 0 0 .2-7h-2.45a.75.75 0 0 1-.11-1.5H17M7 11.25h10a.75.75 0 0 1 .1 1.5H7a.75.75 0 0 1-.1-1.5zh10z", 24),
        ["Sparkle"] = ("F1 M8.66535 15.7345C8.90969 15.9075 9.20192 15.9999 9.50129 15.9989V15.9949C9.78358 15.9955 10.0598 15.9132 10.2957 15.7582C10.5316 15.6031 10.7168 15.3822 10.8283 15.1229L11.4413 13.2589C11.5829 12.8366 11.8207 12.4531 12.1361 12.1386C12.4514 11.8241 12.8356 11.5873 13.2583 11.4469L15.0363 10.8689C15.3227 10.7683 15.5701 10.5799 15.7432 10.3305C15.9164 10.0812 16.0065 9.7836 16.0007 9.48009C15.9949 9.17659 15.8936 8.88262 15.7111 8.64003C15.5286 8.39744 15.2743 8.21858 14.9843 8.12889L13.2293 7.55889C12.8048 7.41763 12.419 7.1793 12.1027 6.86283C11.7864 6.54637 11.5483 6.1605 11.4073 5.73589L10.8293 3.95889C10.7285 3.67586 10.542 3.43127 10.2958 3.25908C10.0496 3.0869 9.7559 2.99567 9.45547 2.99809C9.15504 3.00051 8.86282 3.09645 8.61942 3.27258C8.37602 3.44871 8.19353 3.69628 8.09729 3.98089L7.51429 5.77289C7.37371 6.18515 7.14135 6.56012 6.83474 6.8695C6.52813 7.17888 6.15528 7.4146 5.74429 7.55889L3.96729 8.12989C3.75592 8.20382 3.56463 8.32589 3.40855 8.48647C3.25247 8.64704 3.13587 8.84172 3.06798 9.05511C3.00008 9.2685 2.98274 9.49475 3.01733 9.716C3.05193 9.93724 3.1375 10.1474 3.26729 10.3299C3.44418 10.5789 3.69508 10.7657 3.98429 10.8639L5.73829 11.4329C6.16392 11.5753 6.55049 11.815 6.86729 12.1329C6.95236 12.2173 7.03186 12.3072 7.10529 12.4019C7.30447 12.6597 7.45833 12.9495 7.56029 13.2589L8.13829 15.0339C8.23676 15.3166 8.42102 15.5615 8.66535 15.7345ZM8.29129 11.4849C8.17979 11.3392 8.05851 11.2012 7.92829 11.0719H7.93129C7.44841 10.5886 6.85948 10.2247 6.21129 10.0089L4.61129 9.50089L6.22229 8.97689C6.85983 8.75615 7.43806 8.39176 7.91229 7.91189C8.38447 7.42897 8.74047 6.84487 8.95329 6.20389L9.46829 4.62189L9.98429 6.20889C10.1997 6.85585 10.5633 7.44351 11.0462 7.92497C11.529 8.40643 12.1177 8.76837 12.7653 8.98189L14.3843 9.50389L12.7953 10.0189C12.1489 10.2338 11.5616 10.5965 11.08 11.0782C10.5984 11.56 10.2359 12.1474 10.0213 12.7939L9.50629 14.3759L8.99129 12.7909C8.83406 12.3189 8.59732 11.8772 8.29129 11.4849ZM16.332 20.7819C16.1415 20.6461 15.9981 20.4541 15.922 20.2329L15.594 19.2259C15.5302 19.0344 15.4231 18.8602 15.281 18.7169C15.1385 18.574 14.9645 18.4664 14.773 18.4029L13.782 18.0799C13.5516 18.0026 13.3516 17.8541 13.211 17.6559C13.0737 17.4636 13.0002 17.2331 13.001 16.9969C13.0013 16.7591 13.0757 16.5274 13.214 16.3339C13.3512 16.1394 13.5466 15.9934 13.772 15.9169L14.778 15.5909C14.965 15.5245 15.1343 15.4162 15.273 15.2742C15.4117 15.1322 15.516 14.9604 15.578 14.7719L15.902 13.7799C15.9782 13.5557 16.1222 13.3606 16.3141 13.2218C16.5059 13.0829 16.7362 13.0071 16.973 13.0048C17.2099 13.0025 17.4416 13.0738 17.6361 13.2089C17.8306 13.344 17.9784 13.5362 18.059 13.7589L18.388 14.7729C18.4524 14.963 18.5599 15.1356 18.7022 15.2771C18.8445 15.4187 19.0176 15.5254 19.208 15.5889L20.2 15.9119C20.4287 15.9834 20.629 16.1251 20.7727 16.3169C20.9163 16.5086 20.9959 16.7408 21.0002 16.9803C21.0045 17.2199 20.9333 17.4547 20.7967 17.6516C20.6601 17.8484 20.4649 17.9972 20.239 18.0769L19.225 18.4059C19.0349 18.4707 18.8622 18.5781 18.72 18.7199C18.5777 18.8627 18.4705 19.0366 18.407 19.2279L18.085 20.2169C18.0075 20.4472 17.8586 20.6469 17.66 20.7869C17.468 20.9249 17.2375 20.9991 17.001 20.9989C16.7607 20.9989 16.5265 20.9229 16.332 20.7819ZM15.3014 16.999C15.6943 17.1386 16.051 17.3646 16.3452 17.6602C16.6394 17.956 16.8635 18.314 17.001 18.7079C17.1399 18.3158 17.3646 17.9597 17.6587 17.6656C17.9528 17.3715 18.3089 17.1468 18.701 17.0079C18.3026 16.8685 17.9406 16.6412 17.642 16.3429C17.3469 16.049 17.1217 15.6926 16.983 15.2999C16.8449 15.6898 16.6223 16.0444 16.3312 16.3383C16.0407 16.6316 15.689 16.8572 15.3014 16.999Z", 24),
        ["BranchFork"] = ("F1 M11 5.5a3.5 3.5 0 0 1-3 3.46v2.54h6.25c1.24 0 2.25-1 2.25-2.25v-.4a3.5 3.5 0 1 1 1.5.11v.29A3.75 3.75 0 0 1 14.25 13H8v2.04a3.5 3.5 0 1 1-1.5.1V8.86A3.5 3.5 0 1 1 11 5.5m-3.5 2a2 2 0 1 0 0-4 2 2 0 0 0 0 4m10 0a2 2 0 1 0 0-4 2 2 0 0 0 0 4m-8 11a2 2 0 1 0-4 0 2 2 0 0 0 4 0", 24),
        ["FolderAdd"] = ("F1 M3.5 6.25V8h4.63q.31 0 .53-.22l1.53-1.53-1.53-1.53a.8.8 0 0 0-.53-.22H5.25c-.97 0-1.75.78-1.75 1.75m-1.5 0C2 4.45 3.46 3 5.25 3h2.88c.6 0 1.17.24 1.59.66l1.84 1.84h7.19c1.8 0 3.25 1.46 3.25 3.25v4.06a7 7 0 0 0-1.5-1.08V8.75c0-.97-.78-1.75-1.75-1.75h-7.19L9.72 8.84c-.42.42-1 .66-1.6.66H3.5v8.25c0 .97.78 1.75 1.75 1.75h6.06q.27.8.71 1.5H5.25A3.25 3.25 0 0 1 2 17.75zM23 17.5a5.5 5.5 0 1 0-11 0 5.5 5.5 0 0 0 11 0m-5 .5v2.5a.5.5 0 1 1-1 0V18h-2.5a.5.5 0 0 1 0-1H17v-2.5a.5.5 0 1 1 1 0V17h2.5a.5.5 0 0 1 0 1z", 24),
        ["PersonCircle"] = ("F1 M17 13.5c0-.83-.67-1.5-1.5-1.5h-7c-.83 0-1.5.67-1.5 1.5v.5c0 1.97 1.86 4 5 4s5-2.03 5-4zm-2.25-5.25a2.75 2.75 0 1 0-5.5 0 2.75 2.75 0 0 0 5.5 0M22 12a10 10 0 1 1-20 0 10 10 0 0 1 20 0m-1.5 0a8.5 8.5 0 1 0-17 0 8.5 8.5 0 0 0 17 0", 24),
        ["PlayCircle"] = ("F1 M10.86 8.15A1.25 1.25 0 0 0 9 9.25v5.5c0 .95 1.02 1.56 1.86 1.1l5.75-3.2a.75.75 0 0 0 0-1.3zM12 2a10 10 0 1 0 0 20 10 10 0 0 0 0-20M3.5 12a8.5 8.5 0 1 1 17 0 8.5 8.5 0 0 1-17 0", 24),
        ["Eye"] = ("F1 M12 9a4 4 0 1 1 0 8 4 4 0 0 1 0-8m0 1.5a2.5 2.5 0 1 0 0 5 2.5 2.5 0 0 0 0-5m0-5a10 10 0 0 1 9.7 7.56.75.75 0 1 1-1.45.37 8.5 8.5 0 0 0-16.5 0 .75.75 0 0 1-1.45-.36A10 10 0 0 1 12 5.5", 24),
        ["History"] = ("F1 M12 4.5a7.5 7.5 0 1 1-7.42 6.4c.07-.46-.26-.9-.72-.9-.37 0-.7.26-.76.62Q3 11.3 3 12a9 9 0 1 0 3-6.7V4.24a.75.75 0 0 0-1.5 0v3c0 .41.34.75.75.75h3a.75.75 0 0 0 0-1.5H6.9a7.5 7.5 0 0 1 5.1-2m.5 3.25a.75.75 0 0 0-1.5 0v4.5c0 .41.34.75.75.75h3a.75.75 0 0 0 0-1.5H12.5z", 24),
        ["People"] = ("F1 M5.5 8a2.5 2.5 0 1 1 5 0 2.5 2.5 0 0 1-5 0M8 4a4 4 0 1 0 0 8 4 4 0 0 0 0-8m7.5 5a1.5 1.5 0 1 1 3 0 1.5 1.5 0 0 1-3 0M17 6a3 3 0 1 0 0 6 3 3 0 0 0 0-6m-2.75 13.04q1.04.44 2.75.46c2.28 0 3.59-.7 4.3-1.56a3 3 0 0 0 .7-1.73v-.03c0-1.2-.97-2.18-2.18-2.18H14.1q.6.63.81 1.5h4.91a.7.7 0 0 1 .68.7l-.04.18q-.05.25-.32.6C19.8 17.42 18.97 18 17 18c-.98 0-1.67-.15-2.17-.34q-.14.62-.58 1.38M4.25 14C3.01 14 2 15 2 16.25v.28l.01.2q.02.21.1.53c.09.42.29.98.68 1.55C3.61 19.97 5.17 21 8 21s4.39-1.03 5.2-2.2a4.5 4.5 0 0 0 .8-2.27v-.28c0-1.24-1-2.25-2.25-2.25zm-.75 2.5v-.25c0-.41.34-.75.75-.75h7.5c.41 0 .75.34.75.75v.34l-.06.33c-.07.28-.2.65-.46 1.02-.5.71-1.56 1.56-3.98 1.56s-3.49-.85-3.98-1.56a3 3 0 0 1-.52-1.43", 24),
        ["DeveloperBoard"] = ("F1 M15.25 2c.38 0 .7.28.74.65l.01.1v2.33A3.8 3.8 0 0 1 18.93 8h2.32a.75.75 0 0 1 .1 1.5H19v1.75h2.25c.38 0 .7.28.74.65l.01.1c0 .38-.28.7-.65.74l-.1.01H19v1.75h2.25c.38 0 .7.28.74.65l.01.1c0 .38-.28.7-.65.74l-.1.01h-2.33A3.8 3.8 0 0 1 16 18.92v2.33a.75.75 0 0 1-1.5.1V19h-1.75v2.25c0 .38-.28.7-.65.74L12 22a.75.75 0 0 1-.74-.65l-.01-.1V19H9.5v2.25c0 .38-.28.7-.65.74l-.1.01a.75.75 0 0 1-.74-.65l-.01-.1v-2.32A3.8 3.8 0 0 1 5.08 16H2.75a.75.75 0 0 1-.1-1.5H5v-1.75H2.75a.75.75 0 0 1-.74-.65L2 12c0-.38.28-.7.65-.74l.1-.01H5V9.5H2.75a.75.75 0 0 1-.74-.65L2 8.75c0-.38.28-.7.65-.74l.1-.01h2.33A3.8 3.8 0 0 1 8 5.07V2.75a.75.75 0 0 1 1.5-.1V5h1.75V2.75c0-.38.28-.7.65-.74L12 2c.38 0 .7.28.74.65l.01.1V5h1.75V2.75c0-.35.23-.64.55-.72l.1-.02zm0 4.5h-6.5c-1.24 0-2.25 1-2.25 2.25v6.5c0 1.24 1 2.25 2.25 2.25h6.5c1.24 0 2.25-1 2.25-2.25v-6.5c0-1.24-1-2.25-2.25-2.25M12 9a3 3 0 1 1 0 6 3 3 0 0 1 0-6m0 1.5a1.5 1.5 0 1 0 0 3 1.5 1.5 0 0 0 0-3", 24),
        ["Keyboard"] = ("F1 M19.75 5C20.99 5 22 6 22 7.25v9.5C22 18 20.99 19 19.75 19H4.25C3.01 19 2 18 2 16.75v-9.5C2 6.01 3 5 4.25 5zm0 1.5H4.25a.75.75 0 0 0-.75.75v9.5c0 .42.34.75.75.75h15.5c.41 0 .75-.33.75-.75v-9.5a.75.75 0 0 0-.75-.75m-13 8h10.5a.75.75 0 0 1 .1 1.5H6.75a.75.75 0 0 1-.1-1.5zh10.5zM16.5 11a1 1 0 1 1 0 2 1 1 0 0 1 0-2m-6 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2m-3 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2m6 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2M6 8a1 1 0 1 1 0 2 1 1 0 0 1 0-2m3 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2m3 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2m3 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2m3 0a1 1 0 1 1 0 2 1 1 0 0 1 0-2", 24),
        ["Wrench"] = ("F1 M11 7.5a5.5 5.5 0 0 1 7.66-5.06.75.75 0 0 1 .24 1.22L16.3 6.25l1.44 1.44 2.59-2.59a.75.75 0 0 1 1.22.24 5.49 5.49 0 0 1-6.35 7.5l-8.3 8.32a2.87 2.87 0 1 1-4.07-4.06l8.31-8.31Q11 8.16 11 7.5m5.5-4a4 4 0 0 0-3.8 5.27c.1.27.03.57-.18.77L3.9 18.16a1.37 1.37 0 0 0 1.94 1.94l8.63-8.62c.2-.2.5-.27.76-.18a4 4 0 0 0 5.25-4.22l-1.85 1.85c-.48.48-1.28.48-1.76 0l-1.8-1.8a1.25 1.25 0 0 1 0-1.76l1.85-1.85z", 24),
    };
}
