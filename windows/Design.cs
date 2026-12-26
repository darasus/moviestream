using Microsoft.UI;
using Microsoft.UI.Text;
using Microsoft.UI.Xaml.Automation;
using Microsoft.UI.Xaml.Media.Imaging;
using Windows.UI;

namespace MovieStream;

internal sealed partial class MovieWindow
{
    private static Color Rgb(uint hex) => Color.FromArgb(255, (byte)(hex >> 16), (byte)(hex >> 8), (byte)hex);
    private static SolidColorBrush Ink(uint hex) => new(Rgb(hex));
    private const uint Surface = 0x202020, Card = 0x323232, Accent = 0x9CCBFF, Muted = 0xC5C5C5;

    // Theme dictionaries can be unavailable before the first window attaches to the XAML tree.
    private static Brush ThemeBrush(string key, uint fallback) =>
        Application.Current.Resources.TryGetValue(key, out var value) && value is Brush brush ? brush : Ink(fallback);

    private static TextBlock Text(string text, double size = 14, uint color = 0xFFFFFF, bool bold = false)
    {
        var label = new TextBlock
        {
            Text = text, FontSize = size, Foreground = color == Muted
                ? ThemeBrush("TextFillColorSecondaryBrush", Muted) : Ink(color),
            FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
            TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center
        };
        if (bold && size >= 20)
        {
            var key = size >= 40 ? "TitleLargeTextBlockStyle" : size >= 28 ? "TitleTextBlockStyle" : "SubtitleTextBlockStyle";
            if (Application.Current.Resources.TryGetValue(key, out var resource) && resource is Style style)
                label.Style = style;
        }
        return label;
    }

    private static TextBlock Line(string value, double size = 14, uint color = 0xFFFFFF, bool bold = false)
    {
        var line = Text(value, size, color, bold);
        line.TextWrapping = TextWrapping.NoWrap;
        line.TextTrimming = TextTrimming.CharacterEllipsis;
        return line;
    }

    private static StackPanel Stack(bool horizontal = false, double spacing = 12) => new()
    {
        Spacing = spacing, Orientation = horizontal ? Orientation.Horizontal : Orientation.Vertical
    };

    private static Grid Row(UIElement leading, FrameworkElement trailing)
    {
        var row = new Grid { ColumnSpacing = 16 };
        row.ColumnDefinitions.Add(new ColumnDefinition());
        row.ColumnDefinitions.Add(new ColumnDefinition { Width = GridLength.Auto });
        Grid.SetColumn(trailing, 1);
        row.Children.Add(leading);
        row.Children.Add(trailing);
        return row;
    }

    private static FontIcon Icon(string glyph, double size = 16) => new()
    {
        Glyph = glyph, FontSize = size
    };

    private Button ActionButton(string title, Func<Task> action, string? glyph = null, bool primary = false)
    {
        var button = new Button { Content = title, CornerRadius = new CornerRadius(4), Padding = new Thickness(14, 6, 14, 6) };
        if (glyph != null)
        {
            var label = Stack(true, 8);
            label.Children.Add(Icon(glyph, 14));
            label.Children.Add(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
            button.Content = label;
        }
        if (primary)
        {
            if (Application.Current.Resources.TryGetValue("AccentButtonStyle", out var accent) && accent is Style style)
                button.Style = style;
            else
            {
                button.Background = Ink(Accent);
                button.Foreground = Ink(Surface);
            }
        }
        AutomationProperties.SetName(button, title);
        button.Click += async (_, _) =>
        {
            button.IsEnabled = false;
            try { await Run(action); }
            finally { button.IsEnabled = true; }
        };
        return button;
    }

    private Button Button(string title, Action action, string? glyph = null, bool primary = false) =>
        ActionButton(title, () => { action(); return Task.CompletedTask; }, glyph, primary);

    private Button Tool(string glyph, string title, Action action)
    {
        var button = Button(title, action);
        button.Content = Icon(glyph);
        if (Application.Current.Resources.TryGetValue("SubtleButtonStyle", out var subtle) && subtle is Style style)
            button.Style = style;
        button.Padding = new Thickness(8);
        button.MinWidth = button.MinHeight = 32;
        ToolTipService.SetToolTip(button, title);
        return button;
    }

    private static Grid Artwork(Uri uri, double height, bool shade = false, int radius = 8)
    {
        var grid = new Grid { Height = height, CornerRadius = new CornerRadius(radius), Background = Ink(Card) };
        var source = new BitmapImage { DecodePixelWidth = shade ? 1800 : 550, UriSource = uri };
        grid.Children.Add(new Border { Background = new ImageBrush
        {
            ImageSource = source, Stretch = Stretch.UniformToFill,
            AlignmentX = double.IsNaN(height) ? AlignmentX.Right : AlignmentX.Center
        } });
        if (shade)
        {
            var gradient = new LinearGradientBrush { StartPoint = new(0, .5), EndPoint = new(1, .5) };
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(240, 10, 14, 22) });
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(174, 10, 14, 22), Offset = .38 });
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(0, 10, 14, 22), Offset = .86 });
            grid.Children.Add(new Border { Background = gradient });
            grid.Children.Add(ArtworkFade());
        }
        return grid;
    }

    private static Border ArtworkFade() => new()
    {
        IsHitTestVisible = false,
        Background = new LinearGradientBrush
        {
            StartPoint = new(.5, 0), EndPoint = new(.5, 1),
            GradientStops =
            {
                new GradientStop { Color = Color.FromArgb(0, 0, 0, 0), Offset = .36 },
                new GradientStop { Color = Color.FromArgb(166, 0, 0, 0), Offset = 1 }
            }
        }
    };

    private static Border ArtworkLabel(string text, string glyph, VerticalAlignment edge)
    {
        var row = Stack(true, 6);
        var icon = Icon(glyph, 11);
        icon.Foreground = Ink(0xFFFFFF);
        icon.VerticalAlignment = VerticalAlignment.Center;
        row.Children.Add(icon);
        row.Children.Add(Text(text, 12, bold: true));
        return new Border
        {
            Background = new SolidColorBrush(Color.FromArgb(196, 9, 15, 24)),
            HorizontalAlignment = HorizontalAlignment.Left, VerticalAlignment = edge,
            Padding = new Thickness(9, 4, 9, 4), Margin = new Thickness(10, 10, 10, 20),
            CornerRadius = new CornerRadius(5), Child = row, IsHitTestVisible = false
        };
    }

    private static Grid Meter(double fraction)
    {
        fraction = Math.Clamp(fraction, 0, 1);
        var track = new Grid { Height = 4, CornerRadius = new CornerRadius(2),
            Background = new SolidColorBrush(Color.FromArgb(120, 166, 183, 197)) };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(fraction, GridUnitType.Star) });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - fraction, GridUnitType.Star) });
        track.Children.Add(new Border { Background = ThemeBrush("AccentFillColorDefaultBrush", Accent), CornerRadius = new CornerRadius(2) });
        return track;
    }

    private static ScrollViewer Scroll(UIElement view)
    {
        var scroll = new ScrollViewer
        {
            Content = view, HorizontalContentAlignment = HorizontalAlignment.Stretch,
            HorizontalScrollMode = ScrollMode.Disabled, HorizontalScrollBarVisibility = ScrollBarVisibility.Disabled,
            VerticalScrollBarVisibility = ScrollBarVisibility.Auto
        };
        // Constrain the viewport. A MaxWidth on the scrolled stack can offset the
        // content by its desired (instead of arranged) width on large displays.
        if (view is StackPanel panel && double.IsFinite(panel.MaxWidth))
        {
            scroll.MaxWidth = panel.MaxWidth;
            panel.MaxWidth = double.PositiveInfinity;
        }
        return scroll;
    }

    private static StackPanel Panel(double width = 1500) => new()
    {
        MaxWidth = width, Padding = new Thickness(32, 24, 32, 40), Spacing = 20,
        HorizontalAlignment = HorizontalAlignment.Stretch
    };

    private ContentDialog Dialog(string title, object content, string accept, string cancel = "Cancel") => new()
    {
        Title = title, Content = content, PrimaryButtonText = accept, CloseButtonText = cancel,
        XamlRoot = frame.XamlRoot, RequestedTheme = ElementTheme.Dark
    };
}
