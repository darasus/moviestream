using Microsoft.UI.Windowing;
using System.Diagnostics;
using Windows.Media.Core;
using Windows.Media.Playback;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private readonly DispatcherTimer timer = new() { Interval = TimeSpan.FromSeconds(5) };
    private MediaPlayer? player;
    private Movie? playing;
    private Task history = Task.CompletedTask;
    private bool compact;

    private void Tick(object? sender, object args) => SavePosition(false);

    private void ToggleMini()
    {
        AppWindow.SetPresenter(compact ? AppWindowPresenterKind.Default : AppWindowPresenterKind.CompactOverlay);
        compact = !compact;
        frame.Children[0].Visibility = compact ? Visibility.Collapsed : Visibility.Visible;
    }

    private void Play(Movie movie)
    {
        var source = MediaSource.CreateFromUri(library!.Link(movie.StreamURL));
        var media = new MediaPlayer { AutoPlay = false };
        player = media;
        playing = movie;
        var layout = new Grid();
        layout.RowDefinitions.Add(new RowDefinition { Height = GridLength.Auto });
        layout.RowDefinitions.Add(new RowDefinition());
        var mini = Tool("\uE8A7", "Toggle mini player", ToggleMini);
        var controls = Row(ActionButton("Library", () => Finish(media, false), "\uE72B"), mini);
        controls.Padding = new Thickness(18, 6, 18, 6);
        layout.Children.Add(controls);
        timer.Tick -= Tick;
        timer.Tick += Tick;
        var element = new MediaPlayerElement { AreTransportControlsEnabled = true };
        element.SetMediaPlayer(media);
        Grid.SetRow(element, 1);
        layout.Children.Add(element);
        Show(layout, () => { if (compact) ToggleMini(); else _ = Run(() => Finish(media, false)); });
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
            if (media == player) Warn("Playback failed. " + error.ErrorMessage);
        });
        media.Source = source;
    }

    private void SavePosition(bool watched)
    {
        if (player is null || playing is null || library is null) return;
        var seconds = player.PlaybackSession.Position.TotalSeconds;
        if (!watched && (!double.IsFinite(seconds) || seconds < 15)) return;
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
        if (compact) ToggleMini();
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
        await Run(async () =>
        {
            var list = await api.List();
            if (generation == token) { movies = list; Catalog(); }
        });
    }
}
