using Microsoft.UI;
using Microsoft.UI.Xaml.Automation;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private string search = "", filter = "All";
    private int feature;
    private bool fetching;
    private TextBox? searchBox;
    private ScrollViewer? catalogScroll;
    private double scrollOffset;
    private const int PageSize = 60;
    private int limit = PageSize;

    private static TextBlock Eyebrow(string text)
    {
        var label = Text(text, 12, Accent, true);
        label.CharacterSpacing = 105;
        return label;
    }

    private void Find()
    {
        if (library == null || playing != null) return;
        if (searchBox?.IsLoaded != true) Catalog();
        searchBox?.Focus(FocusState.Programmatic);
        searchBox?.SelectAll();
    }

    private async Task Reload()
    {
        if (library is not { } api || playing != null || busy) return;
        var token = generation;
        var list = host.Running ? await api.Rescan() : await api.List();
        if (token != generation) return;
        movies = list;
        Catalog();
    }

    private void Catalog()
    {
        if (library == null) return;
        var body = new Grid { Padding = new Thickness(24, 0, 24, 0), MaxWidth = 1650 };
        body.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        body.RowDefinitions.Add(new RowDefinition());
        var filters = Stack(true, 5);
        filters.VerticalAlignment = VerticalAlignment.Center;
        AutomationProperties.SetName(filters, "Watch status");
        var right = Stack(true, 10);
        var query = searchBox = new TextBox { Width = 238, PlaceholderText = "Search title, file or genre", Text = search,
            VerticalAlignment = VerticalAlignment.Center, CornerRadius = new CornerRadius(4) };
        AutomationProperties.SetName(query, "Search library");
        var searchField = new Grid();
        query.Padding = new Thickness(34, 5, 6, 5);
        var searchIcon = Icon("\uE721", 14);
        searchIcon.HorizontalAlignment = HorizontalAlignment.Left;
        searchIcon.Margin = new Thickness(12, 0, 0, 0);
        searchIcon.IsHitTestVisible = false;
        searchField.Children.Add(query);
        searchField.Children.Add(searchIcon);
        right.Children.Add(searchField);
        right.Children.Add(Tool("\uE72C", "Refresh library", () => _ = Run(Reload)));
        var toolbar = Row(filters, right);
        toolbar.Padding = new Thickness(0, 14, 0, 16);
        body.Children.Add(toolbar);
        var content = Stack(false, 28);
        content.Padding = new Thickness(0, 0, 0, 28);
        var scroll = catalogScroll = Scroll(content);
        Grid.SetRow(scroll, 1);
        body.Children.Add(scroll);
        Show(body);

        void Render(bool reset)
        {
            if (reset) { limit = PageSize; scroll.ChangeView(null, 0, null, true); }
            content.Children.Clear();
            if (movies.Length == 0)
            {
                content.Children.Add(Text("Your library is empty", 30, bold: true));
                content.Children.Add(Text("Add movies to the shared folder and they’ll appear here automatically.", 16, Muted));
                if (host.Folder is string folder) content.Children.Add(Button("Open folder", () => Shell(folder), "\uE8B7"));
                return;
            }
            var titles = movies.Where(m => m.Matches(search, filter)).ToArray();
            if (search == "" && filter == "All" && titles.Length > 0)
            {
                var picks = titles.OrderByDescending(m => m.Status == "ready")
                    .ThenByDescending(m => m.BackdropURL != null).ThenByDescending(m => m.Recent).Take(5).ToArray();
                var hero = new Grid();
                void Spotlight(int index)
                {
                    feature = (index + picks.Length) % picks.Length;
                    hero.Children.Clear();
                    hero.Children.Add(Featured(picks[feature], picks.Length, Spotlight));
                }
                Spotlight(feature);
                content.Children.Add(hero);
                var continuing = movies.Where(m => m.Position > 0).OrderByDescending(m => m.WatchedAt).ToArray();
                if (continuing.Length != 0) content.Children.Add(Rail("Continue Watching", continuing, true));
                if (titles.Length > 8) content.Children.Add(Rail("Recently Added",
                    titles.OrderByDescending(m => m.Recent).Take(12), false));
            }
            var grid = Stack(false, 14);
            var heading = Stack(true, 10);
            heading.Children.Add(Text(search != "" ? "Search results" :
                titles.Any(m => m.Episode != null) ? "Movies & Shows" : "All Movies", 22, bold: true));
            heading.Children.Add(Text(titles.Length.ToString(), 14, Muted));
            grid.Children.Add(heading);
            if (titles.Length == 0) grid.Children.Add(Text("No titles match your search and watch status.", 15, Muted));
            var posters = new Grid { ColumnSpacing = 16, RowSpacing = 18 };
            int columns = 0;
            void Layout(double width)
            {
                int next = Math.Max(1, (int)((width + 16) / 176));
                if (width <= 0 || next == columns) return;
                columns = next;
                posters.ColumnDefinitions.Clear();
                posters.RowDefinitions.Clear();
                for (int c = 0; c < columns; c++) posters.ColumnDefinitions.Add(new ColumnDefinition());
                int i = 0;
                foreach (var item in posters.Children.Cast<FrameworkElement>())
                {
                    if (i % columns == 0) posters.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
                    Grid.SetColumn(item, i % columns);
                    Grid.SetRow(item, i++ / columns);
                }
            }
            foreach (var movie in titles.Take(limit)) posters.Children.Add(Tile(movie, false));
            posters.SizeChanged += (_, e) => Layout(e.NewSize.Width);
            Layout(scroll.ActualWidth > 0 ? scroll.ActualWidth : frame.ActualWidth - 60);
            grid.Children.Add(posters);
            if (titles.Length > limit) grid.Children.Add(Button("Show more", () => { limit += PageSize; Render(false); }));
            content.Children.Add(grid);
            content.Children.Add(Text("Movie details and artwork from TMDB. This product is not endorsed or certified by TMDB.", 12, Muted));
        }

        foreach (var name in new[] { "All", "Unwatched", "In Progress", "Watched" })
        {
            var tab = new Microsoft.UI.Xaml.Controls.Primitives.ToggleButton
            {
                Content = name, IsChecked = filter == name, Padding = new Thickness(12, 6, 12, 6),
                CornerRadius = new CornerRadius(5)
            };
            tab.Click += (_, _) =>
            {
                tab.IsChecked = true;
                if (filter == name) return;
                filter = name;
                foreach (var other in filters.Children.OfType<Microsoft.UI.Xaml.Controls.Primitives.ToggleButton>())
                    if (other != tab) other.IsChecked = false;
                Render(true);
            };
            filters.Children.Add(tab);
        }
        query.TextChanged += (_, _) => { search = query.Text.Trim(); Render(true); };
        Render(false);
        var offset = scrollOffset;
        if (offset > 0) scroll.Loaded += (_, _) => scroll.ChangeView(null, offset, null, true);
        scroll.ViewChanged += (_, _) => { if (scroll.IsLoaded) scrollOffset = scroll.VerticalOffset; };
        refresh = () => _ = Run(() => Poll(() => Render(false)));
    }

    private async Task Poll(Action changed)
    {
        if (fetching || library == null) return;
        fetching = true;
        var token = generation;
        try
        {
            var list = await library.List();
            if (generation != token) return;
            if (list.Length == movies.Length && list.Zip(movies).All(pair =>
                pair.First with { Genres = null } == pair.Second with { Genres = null } &&
                (pair.First.Genres ?? []).SequenceEqual(pair.Second.Genres ?? []))) return;
            movies = list;
            changed();
        }
        finally { fetching = false; }
    }

    private Grid Featured(Movie movie, int count, Action<int> select)
    {
        var hero = Artwork(library!.Link(movie.BackdropURL ?? movie.ThumbURL), 344, true);
        bool show = movie.GroupSeries(search, filter);
        var info = Stack(false, 8);
        info.Margin = new Thickness(36, 24, 36, 32);
        info.HorizontalAlignment = HorizontalAlignment.Left;
        info.VerticalAlignment = VerticalAlignment.Bottom;
        info.MaxWidth = 500;
        info.Children.Add(Eyebrow(show ? "SERIES" : movie.Position > 0 ? "CONTINUE WATCHING" : "FEATURED"));
        info.Children.Add(Line(movie.Name, 38, bold: true));
        info.Children.Add(Line(show ? $"{movie.Episode!.Count} episodes" : movie.Details, 15, 0xD5DFEF));
        if (!show && movie.Remaining != "")
        {
            var progress = Meter(movie.Position / movie.Duration);
            progress.Width = 166;
            progress.VerticalAlignment = VerticalAlignment.Center;
            var resume = Stack(true, 12);
            resume.Children.Add(progress);
            resume.Children.Add(Text(movie.Remaining, 13, 0xE2EAF5, true));
            info.Children.Add(resume);
        }
        if (!show && !string.IsNullOrEmpty(movie.Overview))
        {
            var overview = Text(movie.Overview, 15, 0xE2E6EC);
            overview.MaxLines = 2;
            overview.LineHeight = 22;
            overview.TextTrimming = TextTrimming.CharacterEllipsis;
            info.Children.Add(overview);
        }
        var actions = Stack(true);
        actions.Margin = new Thickness(0, 12, 0, 0);
        if (!show && movie.Status == "ready")
            actions.Children.Add(Button(movie.Position > 0 ? "Resume" : "Play", () => Play(movie), "\uE768", true));
        actions.Children.Add(Button(show ? "View episodes" : "More info", () => Browse(movie), "\uE946", show));
        info.Children.Add(actions);
        hero.Children.Add(info);
        if (count > 1)
        {
            var arrows = Arrows(direction => select(feature + direction));
            arrows.Children.Insert(0, Text($"{feature + 1}  /  {count}", 13, 0xDDE6F2));
            hero.Children.Add(new Border
            {
                Child = arrows, Margin = new Thickness(28), Padding = new Thickness(12, 4, 4, 4),
                CornerRadius = new CornerRadius(8), Background = new SolidColorBrush(Windows.UI.Color.FromArgb(144, 0, 0, 0)),
                HorizontalAlignment = HorizontalAlignment.Right, VerticalAlignment = VerticalAlignment.Bottom
            });
        }
        return hero;
    }

    private StackPanel Arrows(Action<int> move)
    {
        var buttons = Stack(true, 8);
        buttons.Children.Add(Tool("\uE76B", "Previous", () => move(-1)));
        buttons.Children.Add(Tool("\uE76C", "Next", () => move(1)));
        return buttons;
    }

    private StackPanel Rail(string title, IEnumerable<Movie> titles, bool wide)
    {
        var row = Stack(true, 16);
        foreach (var movie in titles)
        {
            var tile = Tile(movie, wide);
            tile.Width = wide ? 294 : 172;
            row.Children.Add(tile);
        }
        var scroll = new ScrollViewer { Content = row, VerticalScrollMode = ScrollMode.Disabled,
            HorizontalScrollMode = ScrollMode.Enabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Hidden,
            VerticalScrollBarVisibility = ScrollBarVisibility.Disabled };
        var section = Stack();
        section.Children.Add(Row(Text(title, 22, bold: true), Arrows(direction =>
            scroll.ChangeView(Math.Clamp(scroll.HorizontalOffset + direction * (wide ? 310 : 188) *
                Math.Max(1, Math.Floor(scroll.ViewportWidth / (wide ? 310 : 188))), 0, scroll.ScrollableWidth), null, null))));
        section.Children.Add(scroll);
        return section;
    }

    private void Browse(Movie movie)
    {
        if (movie.GroupSeries(search, filter)) Episodes(movie.Episode!);
        else Details(movie);
    }

    private Button Tile(Movie movie, bool wide)
    {
        var card = Stack(false, 3);
        bool series = !wide && movie.GroupSeries(search, filter);
        var image = Artwork(library!.Link((wide ? movie.BackdropURL : movie.PosterURL) ?? movie.ThumbURL),
            wide ? 165 : 255, radius: 0);
        // Keep a 2:3 poster as the flexible columns resize between breakpoints.
        if (!wide) image.SizeChanged += (_, e) =>
        {
            if (e.NewSize.Width > 0 && e.NewSize.Width != e.PreviousSize.Width) image.Height = Math.Round(e.NewSize.Width * 1.5);
        };
        image.Margin = new Thickness(0, 0, 0, 7);
        if (!series && movie.Position > 0 && movie.Duration > 0)
        {
            image.Children.Add(ArtworkFade());

            if (wide && movie.Remaining != "")
                image.Children.Add(ArtworkLabel(movie.Remaining, "\uE768", VerticalAlignment.Bottom));
            var meter = Meter(movie.Position / movie.Duration);
            meter.Margin = new Thickness(12, 0, 12, 12);
            meter.VerticalAlignment = VerticalAlignment.Bottom;
            image.Children.Add(meter);
        }
        else if (!series && movie.Watched)
        {
            image.Children.Add(ArtworkLabel("Watched", "\uE73E", VerticalAlignment.Top));
        }
        card.Children.Add(image);
        var name = Line(movie.Name, wide ? 16 : 14, bold: true);
        name.Margin = new Thickness(12, 0, 12, 0);
        card.Children.Add(name);
        string caption = series ? $"{movie.Episode!.Count} episodes" :
            Movie.Join(movie.Episode?.Label, movie.Status != "ready" ? movie.Preparation :
                movie.Position > 0 && !wide ? movie.Remaining : movie.Runtime);
        var metadata = Line(caption, 12, Muted);
        metadata.Margin = new Thickness(12, 0, 12, 12);
        card.Children.Add(metadata);
        var button = Button(movie.Name, () => { if (wide) Details(movie); else Browse(movie); });
        button.Padding = new Thickness(0);
        button.CornerRadius = new CornerRadius(8);
        button.BorderThickness = new Thickness(1);
        button.Background = ThemeBrush("CardBackgroundFillColorDefaultBrush", Card);
        button.BorderBrush = ThemeBrush("CardStrokeColorDefaultBrush", 0x424242);
        button.HorizontalAlignment = HorizontalAlignment.Stretch;
        button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
        button.Content = card;
        var description = Movie.Join(movie.Name, caption, wide ? movie.Remaining : null,
            !series && movie.Watched && movie.Position <= 0 ? "Watched" : null);
        AutomationProperties.SetName(button, description);
        ToolTipService.SetToolTip(button, description);
        return button;
    }

    private void Episodes(Episode series)
    {
        var panel = Panel(1080);
        panel.Children.Add(Button("Library", Catalog, "\uE72B"));
        panel.Children.Add(Text(series.Series, 34, bold: true));
        var groups = movies.Where(m => m.Episode?.SeriesID == series.SeriesID)
            .OrderBy(m => m.Episode!.Season).ThenBy(m => m.Episode!.Number).GroupBy(m => m.Episode!.Season);
        foreach (var group in groups)
        {
            panel.Children.Add(Text(group.Key == 0 ? "Specials" : $"Season {group.Key}", 22, bold: true));
            foreach (var movie in group)
            {
                var image = Artwork(library!.Link(movie.BackdropURL ?? movie.ThumbURL), 82);
                image.Width = 146;
                var copy = Stack(false, 6);
                copy.VerticalAlignment = VerticalAlignment.Center;
                copy.Children.Add(Line(movie.Episode!.Label, 17, bold: true));
                copy.Children.Add(Line(movie.Status != "ready" ? movie.Preparation :
                    movie.Position > 0 ? movie.Remaining : movie.Watched ? "Watched" : movie.Details, 14, Muted));
                var button = Button(movie.Episode.Label, () => Details(movie, series));
                button.HorizontalAlignment = HorizontalAlignment.Stretch;
                button.HorizontalContentAlignment = HorizontalAlignment.Stretch;
                button.Content = Row(copy, image);
                panel.Children.Add(button);
            }
        }
        Show(Scroll(panel), Catalog);
    }
}
