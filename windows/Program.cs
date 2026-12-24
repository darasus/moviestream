using Microsoft.UI;
using Microsoft.UI.Dispatching;
using Microsoft.UI.Xaml;
using Microsoft.UI.Xaml.Controls;
using Microsoft.UI.Xaml.Media;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.Media.Core;
using Windows.Media.Playback;
using Windows.Storage.Pickers;
using System.Diagnostics;

namespace MovieStream;

internal sealed class Program : Application
{
    private Window? window;

    [STAThread]
    static void Main()
    {
        Velopack.VelopackApp.Build().Run();
        WinRT.ComWrappersSupport.InitializeComWrappers();
        Application.Start(_ =>
        {
            SynchronizationContext.SetSynchronizationContext(
                new DispatcherQueueSynchronizationContext(DispatcherQueue.GetForCurrentThread()));
            new Program();
        });
    }

    private Program()
    {
        RequestedTheme = ApplicationTheme.Dark;
        Resources.MergedDictionaries.Add(new XamlControlsResources());
    }

    protected override void OnLaunched(LaunchActivatedEventArgs args)
    {
        window = new MovieWindow();
        window.Activate();
    }
}

internal sealed class MovieWindow : Window
{
    private readonly LibraryHost host = new();
    private readonly Grid frame = new() { Padding = new Thickness(28), RowSpacing = 16 };
    private readonly TextBlock notice = Text("", 14);
    private readonly Grid page = new();
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    private readonly string settings = Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.LocalApplicationData),
        "MovieStream", "server.txt");
    private Library? library;
    private Movie[] movies = [];
    private string search = "";
    private string filter = "All";
    private int generation;
    private MediaPlayer? player;
    private Movie? playing;
    private Task history = Task.CompletedTask;

    public MovieWindow()
    {
        Title = "MovieStream";
        frame.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        frame.RowDefinitions.Add(new RowDefinition());
        Grid.SetRow(page, 1);
        frame.Children.Add(notice);
        frame.Children.Add(page);
        Content = frame;
        timer.Tick += (_, _) => SavePosition(false);
        Closed += (_, _) => { generation++; StopPlayback(false); host.Dispose(); };
        Connect();
        frame.Loaded += CheckForUpdates;
    }

    private async void CheckForUpdates(object sender, RoutedEventArgs args)
    {
        frame.Loaded -= CheckForUpdates;
        try
        {
            var updater = new Velopack.UpdateManager("https://github.com/darasus/moviestream/releases/latest/download/");
            if (!updater.IsInstalled) return;
            var update = await updater.CheckForUpdatesAsync();
            if (update == null || playing != null) return;
            var prompt = new ContentDialog
            {
                XamlRoot = frame.XamlRoot,
                Title = $"MovieStream {update.TargetFullRelease.Version} is available",
                Content = "Updating restarts MovieStream and briefly stops any shared library.",
                PrimaryButtonText = "Update and restart",
                CloseButtonText = "Later"
            };
            if (await prompt.ShowAsync() != ContentDialogResult.Primary) return;
            notice.Text = "Downloading MovieStream…";
            await updater.DownloadUpdatesAsync(update);
            StopPlayback(false);
            host.Dispose();
            updater.ApplyUpdatesAndRestart(update);
        }
        catch (Exception ex) { Debug.WriteLine($"Update unavailable: {ex.Message}"); }
    }

    private static TextBlock Text(string text, double size = 16) => new()
    {
        Text = text, FontSize = size, TextWrapping = TextWrapping.Wrap, IsTextSelectionEnabled = false
    };

    private static StackPanel Stack(bool horizontal = false) => new()
    {
        Spacing = 12, Orientation = horizontal ? Orientation.Horizontal : Orientation.Vertical
    };

    private static Button ActionButton(string title, Func<Task> action)
    {
        var button = new Button { Content = title };
        button.Click += async (_, _) =>
        {
            button.IsEnabled = false;
            try { await action(); }
            finally { button.IsEnabled = true; }
        };
        return button;
    }

    private async Task Run(Func<Task> action)
    {
        try { await action(); }
        catch (Exception ex) { notice.Text = ex.Message; }
    }

    private void Show(UIElement view, bool scroll = true)
    {
        generation++;
        page.Children.Clear();
        page.Children.Add(scroll ? new ScrollViewer { Content = view } : view);
        notice.Text = host.Running ? $"Sharing {host.Folder}    {host.Addresses}" : "▶   MovieStream";
        notice.IsTextSelectionEnabled = true;
    }

    private void Connect()
    {
        library = null;
        host.Dispose();
        search = "";
        filter = "All";
        var form = Stack();
        form.MaxWidth = 540;
        form.HorizontalAlignment = HorizontalAlignment.Center;
        form.Children.Add(Text("Connect to your library", 36));
        form.Children.Add(Text("Enter the MovieStream address shown on your computer."));
        var address = new TextBox { PlaceholderText = "192.168.1.20:8765" };
        try { if (File.Exists(settings)) address.Text = File.ReadAllText(settings); }
        catch (IOException) { }
        form.Children.Add(address);
        var actions = Stack(true);
        var connect = ActionButton("Connect", () => Run(async () =>
        {
            actions.IsHitTestVisible = false;
            try
            {
                var api = new Library(address.Text);
                await Open(api);
                Directory.CreateDirectory(Path.GetDirectoryName(settings)!);
                File.WriteAllText(settings, api.Base.ToString());
            }
            finally { actions.IsHitTestVisible = true; }
        }));
        actions.Children.Add(connect);
        actions.Children.Add(ActionButton("Share a Movies Folder", () => Run(async () =>
        {
            var picker = new FolderPicker();
            WinRT.Interop.InitializeWithWindow.Initialize(picker, WinRT.Interop.WindowNative.GetWindowHandle(this));
            picker.FileTypeFilter.Add("*");
            var folder = await picker.PickSingleFolderAsync();
            if (folder == null) return;
            actions.IsHitTestVisible = false;
            notice.Text = "Scanning " + folder.Path;
            try { await Open(await host.Start(folder.Path)); }
            catch { host.Dispose(); throw; }
            finally { actions.IsHitTestVisible = true; }
        })));
        form.Children.Add(actions);
        form.Children.Add(Text("Sharing requires FFmpeg and ffprobe on PATH. Anyone on this network can watch. Only share on trusted networks.", 14));
        Show(form);
    }

    private async Task Open(Library api)
    {
        var token = generation;
        var list = await api.List();
        if (token != generation) return;
        library = api;
        movies = list;
        Catalog();
    }

    private void Catalog()
    {
        var api = library!;
        var panel = Stack();
        var actions = Stack(true);
        actions.Children.Add(ActionButton("Refresh", () => Run(() => Open(api))));
        actions.Children.Add(ActionButton(host.Running ? "Stop Sharing" : "Disconnect", () =>
        {
            Connect();
            return Task.CompletedTask;
        }));
        if (host.Folder is string folder)
            actions.Children.Add(ActionButton("Open Folder", () => Run(() =>
            {
                Process.Start(new ProcessStartInfo(folder) { UseShellExecute = true });
                return Task.CompletedTask;
            })));
        panel.Children.Add(actions);
        var query = new TextBox { PlaceholderText = "Search movies, shows or genres", Text = search };
        panel.Children.Add(query);
        var filters = new ComboBox { ItemsSource = new[] { "All", "Watched", "Unwatched" }, SelectedItem = filter };
        panel.Children.Add(filters);
        var sections = Stack();
        panel.Children.Add(sections);
        void Render()
        {
            sections.Children.Clear();
            if (search == "" && filter == "All")
                Shelf(sections, "Continue Watching", movies.Where(m => m.Position > 0).OrderByDescending(m => m.WatchedAt));
            var titles = movies.Where(m =>
                (filter == "All" || m.Watched == (filter == "Watched")) &&
                (m.Episode is not { First: false } || filter != "All" ||
                    !m.Name.Contains(search, StringComparison.OrdinalIgnoreCase)) &&
                $"{m.Name} {m.Title} {m.Details}".Contains(search, StringComparison.OrdinalIgnoreCase));
            Shelf(sections, "Movies & Shows", titles);
            if (sections.Children.Count == 0) sections.Children.Add(Text("No titles found."));
        }
        query.TextChanged += (_, _) => { search = query.Text.Trim(); Render(); };
        filters.SelectionChanged += (_, _) => { filter = (string)filters.SelectedItem; Render(); };
        Render();
        Show(panel);
    }

    private void Shelf(StackPanel parent, string title, IEnumerable<Movie> items)
    {
        var cards = new GridView { SelectionMode = ListViewSelectionMode.None, IsItemClickEnabled = true };
        foreach (var m in items)
        {
            var card = Stack();
            card.Tag = m;
            card.Width = 154;
            card.Margin = new Thickness(6);
            card.Children.Add(new Image
            {
                Source = new BitmapImage(library!.Link(m.PosterURL ?? m.ThumbURL)) { DecodePixelWidth = 300 },
                Width = 154, Height = 228, Stretch = Stretch.UniformToFill
            });
            var caption = Text(m.Name);
            caption.MaxLines = 1;
            caption.TextTrimming = TextTrimming.CharacterEllipsis;
            card.Children.Add(caption);
            card.Children.Add(Text(m.Position > 0 ? $"Resume · {TimeSpan.FromSeconds(m.Position):g}" :
                m.Episode?.Label ?? (m.Year > 0 ? m.Year.ToString() : ""), 13));
            cards.Items.Add(card);
        }
        if (cards.Items.Count == 0) return;
        cards.ItemClick += (_, e) => Details((Movie)((StackPanel)e.ClickedItem).Tag);
        parent.Children.Add(Text(title, 26));
        parent.Children.Add(cards);
    }

    private void Details(Movie movie)
    {
        var api = library!;
        var content = Stack();
        content.Children.Add(ActionButton("‹ Library", () => { Catalog(); return Task.CompletedTask; }));
        content.Children.Add(Text(movie.Name, 34));
        content.Children.Add(Text(movie.Details));
        var buttons = Stack(true);
        var status = Text(movie.Error ?? "");
        buttons.Children.Add(ActionButton(movie.Status != "ready" ? "Play When Ready" :
            movie.Position > 0 ? "Resume" : "Play", () => Run(async () =>
        {
            var token = generation;
            var current = movie;
            if (current.Status != "ready")
            {
                await api.Prepare(movie.Id);
                while (token == generation)
                {
                    current = await api.Get(movie.Id);
                    if (current.Status == "ready") break;
                    if (current.Status == "failed") throw new IOException(current.Error);
                    status.Text = $"{current.Status}  {current.Progress:P0} · Return to library to cancel autoplay";
                    await Task.Delay(2000);
                }
            }
            if (token == generation) Play(current);
        })));
        if (movie.Position > 0 && movie.Status == "ready")
            buttons.Children.Add(ActionButton("Start Over", () => Run(async () =>
            {
                var token = generation;
                await api.Clear(movie.Id);
                if (token == generation) Play(movie with { Position = 0 });
            })));
        buttons.Children.Add(ActionButton(movie.Watched ? "Mark Unwatched" : "Mark Watched", () => Run(async () =>
        {
            var token = generation;
            if (movie.Watched) await api.Clear(movie.Id);
            else await api.Save(movie, 0, true);
            if (token == generation) await Open(api);
        })));
        content.Children.Add(buttons);
        content.Children.Add(status);
        if (movie.Overview is string summary) content.Children.Add(Text(summary));
        if (movie.Episode is Episode series)
        {
            content.Children.Add(Text("Episodes", 24));
            foreach (var ep in movies.Where(m => m.Episode?.SeriesID == series.SeriesID)
                         .OrderBy(m => m.Episode!.Season).ThenBy(m => m.Episode!.Number))
                content.Children.Add(ActionButton(ep.Details, () => { Details(ep); return Task.CompletedTask; }));
        }
        content.Children.Add(new Image { Source = new BitmapImage(api.Link(movie.BackdropURL ?? movie.ThumbURL)),
            Height = 320, Stretch = Stretch.Uniform, HorizontalAlignment = HorizontalAlignment.Left });
        Show(content);
    }

    private void Play(Movie movie)
    {
        var media = new MediaPlayer { AutoPlay = false };
        player = media;
        playing = movie;
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        layout.Children.Add(ActionButton("‹ Library", () => Finish(media, false)));
        var element = new MediaPlayerElement { AreTransportControlsEnabled = true };
        element.SetMediaPlayer(media);
        Grid.SetRow(element, 1);
        layout.Children.Add(element);
        Show(layout, false);
        media.MediaOpened += (_, _) => DispatcherQueue.TryEnqueue(() =>
        {
            if (media != player) return;
            media.PlaybackSession.Position = TimeSpan.FromSeconds(movie.Position);
            media.Play();
            timer.Start();
        });
        media.MediaEnded += (_, _) => DispatcherQueue.TryEnqueue(async () => await Finish(media, true));
        media.MediaFailed += (_, error) => DispatcherQueue.TryEnqueue(() =>
        {
            if (media == player) notice.Text = "Playback failed. " + error.ErrorMessage;
        });
        media.Source = MediaSource.CreateFromUri(library!.Link(movie.StreamURL));
    }

    private void SavePosition(bool watched)
    {
        if (player is null || playing is null || library is null) return;
        var seconds = player.PlaybackSession.Position.TotalSeconds;
        if (!watched && seconds < 15) return;
        history = WriteAfter(history, library, playing, seconds, watched);
    }

    private static async Task WriteAfter(Task previous, Library api, Movie movie, double seconds, bool watched)
    {
        await previous;
        try { await api.Save(movie, seconds, watched); }
        catch (Exception ex) { Debug.WriteLine(ex); }
    }

    private void StopPlayback(bool watched)
    {
        timer.Stop();
        SavePosition(watched);
        player?.Dispose();
        player = null;
        playing = null;
    }

    private async Task Finish(MediaPlayer media, bool watched)
    {
        if (media != player) return;
        StopPlayback(watched);
        var api = library!;
        Catalog();
        var token = generation;
        await history;
        if (generation == token) await Run(() => Open(api));
    }
}
