using Microsoft.VisualBasic.FileIO;
using System.Diagnostics;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private bool autoplay;
    private void CancelAutoplay() => autoplay = false;

    private void Details(Movie movie, Episode? series = null)
    {
        if (library is not { } api) return;
        void Previous() { if (series != null) Episodes(series); else Catalog(); }
        var panel = Panel(1180);
        panel.Children.Add(Button(series == null ? "Library" : series.Series, Previous, "\uE72B"));
        var hero = Artwork(api.Link(movie.BackdropURL ?? movie.ThumbURL), 304, true);
        var title = Stack(false, 10);
        title.VerticalAlignment = VerticalAlignment.Bottom;
        title.Margin = new Thickness(32);
        title.Children.Add(Eyebrow(movie.Episode?.Label ?? "MOVIE"));
        var heading = Text(movie.Name, 40, bold: true);
        heading.MaxLines = 2;
        heading.TextTrimming = TextTrimming.CharacterEllipsis;
        title.Children.Add(heading);
        title.Children.Add(Text(movie.Details, 16, 0xDDE6FA));
        hero.Children.Add(title);
        panel.Children.Add(hero);
        if (movie.Position > 0 && movie.Duration > 0)
        {
            var progress = Row(Meter(movie.Position / movie.Duration), Text(movie.Remaining, 14, Muted));
            progress.MaxWidth = 480;
            progress.HorizontalAlignment = HorizontalAlignment.Left;
            panel.Children.Add(progress);
        }
        var controls = Stack();
        panel.Children.Add(controls);
        if (!string.IsNullOrEmpty(movie.Tagline)) panel.Children.Add(Text(movie.Tagline, 18, Accent));
        if (!string.IsNullOrEmpty(movie.Overview))
        {
            var overview = Text(movie.Overview, 16);
            overview.LineHeight = 25;
            overview.MaxWidth = 770;
            overview.HorizontalAlignment = HorizontalAlignment.Left;
            panel.Children.Add(overview);
        }
        if (movie.Episode is { Count: > 1 } show && series == null)
            panel.Children.Add(Button("All episodes", () => Episodes(show), "\uE8FD"));
        if (!string.IsNullOrEmpty(movie.File))
        {
            var file = Stack(false, 8);
            file.Children.Add(Line(movie.File, 15, bold: true));
            file.Children.Add(Text(Movie.Join(movie.Format, Bytes(movie.Size), movie.Plan), 14, Muted));
            if (host.Folder is string folder && host.Running) FileActions(file, movie, new LibraryFiles(folder));
            panel.Children.Add(Section(file));
        }
        Show(Scroll(panel), Previous);
        var token = generation;
        bool preparing = false;
        int revision = 0;
        async Task Prepare(bool play)
        {
            preparing = true;
            revision++;
            try
            {
                var result = await api.Prepare(movie.Id);
                if (token != generation) return;
                autoplay = play && !hidden;
                Update(result);
            }
            finally { preparing = false; }
        }
        void Update(Movie current)
        {
            movie = current;
            int index = Array.FindIndex(movies, m => m.Id == current.Id);
            if (index >= 0) movies[index] = current;
            if (current.Status == "failed") CancelAutoplay();
            if (current.Status == "ready" && autoplay && !hidden && !ContentDialogOpen)
            {
                Play(current);
                return;
            }
            controls.Children.Clear();
            if (current.Status == "preparing") controls.Children.Add(Meter(current.Progress));
            if (current.Status != "ready") controls.Children.Add(Text(current.Preparation, 14,
                current.Status == "failed" ? 0xFFB88C : Muted));
            var buttons = Stack(true, 10);
            if (current.Status == "ready")
            {
                var time = TimeSpan.FromSeconds(current.Position);
                string resume = $"Resume at {(int)time.TotalHours:D2}:{time.Minutes:D2}:{time.Seconds:D2}";
                buttons.Children.Add(Button(current.Position > 0 ? resume : "Play", () => Play(current), "\uE768", true));
                if (current.Position > 0)
                    buttons.Children.Add(ActionButton("Start over", async () =>
                    {
                        await history;
                        await api.Clear(current.Id);
                        if (generation == token) Play(current with { Position = 0, Watched = false });
                    }, "\uE72C"));
            }
            else if (autoplay)
                buttons.Children.Add(Button("Cancel autoplay", () => { CancelAutoplay(); Update(current); }, "\uE711"));
            else
            {
                buttons.Children.Add(ActionButton(current.Status == "failed" ? "Try again" : "Play when ready",
                    () => Prepare(true), "\uE768", true));
                if (current.Status == "needs_prep" || current.QueuePosition > 1)
                    buttons.Children.Add(ActionButton(current.QueuePosition > 1 ? "Prepare next" : "Prepare movie", () => Prepare(false)));
            }
            if (!string.IsNullOrEmpty(current.TrailerURL))
                buttons.Children.Add(Button("Trailer", () => Shell(api.Link(current.TrailerURL).AbsoluteUri), "\uE714"));
            buttons.Children.Add(ActionButton(current.Watched ? "Mark unwatched" : "Mark watched", async () =>
            {
                CancelAutoplay();
                await history;
                if (current.Watched) await api.Clear(current.Id);
                else await api.Save(current, 0, true);
                var list = await api.List();
                if (token == generation) { movies = list; Previous(); }
            }, "\uE73E"));
            controls.Children.Add(buttons);
        }
        Update(movie);
        async Task PollDetails()
        {
            if (preparing || fetching || ContentDialogOpen) return;
            var request = revision;
            fetching = true;
            try
            {
                var latest = await api.Get(movie.Id);
                if (generation != token || revision != request) return;
                if (movie.Position != latest.Position || movie.Watched != latest.Watched ||
                    movie.BackdropURL != latest.BackdropURL || movie.Title != latest.Title)
                {
                    bool resume = autoplay;
                    Details(latest, series);
                    autoplay = resume;
                }
                else if (autoplay || movie.Status != latest.Status || movie.Preparation != latest.Preparation) Update(latest);
            }
            finally { fetching = false; }
        }
        refresh = () => _ = Run(PollDetails);
    }

    private void FileActions(StackPanel panel, Movie movie, LibraryFiles files)
    {
        var buttons = Stack(true, 8);
        var api = library!;
        bool Current() => api == library && host.Running;
        async Task ChangeFiles(bool rename)
        {
            CancelAutoplay();
            var group = files.Group(movie.File);
            var contents = Stack();
            var name = new TextBox { Header = "New name without extension", Text = Path.GetFileNameWithoutExtension(movie.File) };
            if (rename) contents.Children.Add(name);
            contents.Children.Add(Text(rename ? "The movie and these companion files will be renamed together." :
                "These files will be moved to the Recycle Bin. Review any additional prompts from Windows."));
            contents.Children.Add(Scroll(Text(string.Join("\n", group.Select(f => Path.GetFileName(f.Path))), 14, Muted)));
            contents.MaxHeight = 370;
            var dialog = Dialog(rename ? "Rename movie" : "Move files to Recycle Bin?", contents, rename ? "Rename" : "Move files");
            if (await dialog.ShowAsync() != ContentDialogResult.Primary || !Current()) return;
            if (rename) files.Rename(movie.File, group, name.Text);
            else
            {
                files.Verify(movie.File, group);
                if (new DriveInfo(Path.GetPathRoot(group[0].Path)!).DriveType != DriveType.Fixed)
                    throw new IOException("Use File Explorer to manage files on network or removable drives.");
                foreach (var item in group)
                    FileSystem.DeleteFile(item.Path, UIOption.AllDialogs, RecycleOption.SendToRecycleBin, UICancelOption.ThrowException);
            }
            await Reload();
        }
        buttons.Children.Add(ActionButton("Fix match", () => FixMatch(movie), "\uE721"));
        buttons.Children.Add(ActionButton("Rename", () => ChangeFiles(true), "\uE8AC"));
        buttons.Children.Add(Button("Show in Explorer", () =>
        {
            var info = new ProcessStartInfo(Path.Combine(Environment.GetFolderPath(Environment.SpecialFolder.Windows), "explorer.exe"));
            info.ArgumentList.Add("/select,");
            info.ArgumentList.Add(files.Resolve(movie.File));
            Process.Start(info);
        }, "\uE8B7"));
        buttons.Children.Add(ActionButton("Recycle", () => ChangeFiles(false), "\uE74D"));
        panel.Children.Add(buttons);
    }

    private async Task FixMatch(Movie movie)
    {
        if (library is not { } api || !host.Running) return;
        CancelAutoplay();
        var body = Stack();
        var query = new TextBox { Text = movie.Title, Header = "Search TMDB" };
        var results = new ListView { Height = 220, SelectionMode = ListViewSelectionMode.Single };
        var hint = Text("Choose the correct release for this file.", 13, Muted);
        var dialog = Dialog("Fix match", body, "Use selection");
        dialog.IsPrimaryButtonEnabled = false;
        if (movie.ManualMatch) dialog.SecondaryButtonText = "Restore automatic match";
        Match[] matches = [];
        results.SelectionChanged += (_, _) => dialog.IsPrimaryButtonEnabled = results.SelectedIndex >= 0;
        async Task Search()
        {
            results.Items.Clear();
            hint.Text = "Searching…";
            try
            {
                matches = await api.Search(query.Text.Trim());
                foreach (var item in matches) results.Items.Add(Movie.Join(item.Title, item.Date));
                hint.Text = matches.Length == 0 ? "No results. Try a different title." : "Choose the correct release.";
            }
            catch (Exception e) { hint.Text = e.Message; }
        }
        body.Children.Add(Row(query, ActionButton("Search", Search)));
        body.Children.Add(hint);
        body.Children.Add(results);
        var choice = await dialog.ShowAsync();
        if (choice == ContentDialogResult.None || api != library || !host.Running) return;
        var updated = await api.SetMatch(movie.Id, choice == ContentDialogResult.Secondary ? 0 : matches[results.SelectedIndex].Id);
        if (api == library) Details(updated);
    }
}
