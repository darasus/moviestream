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
    private const uint Surface = 0x10151E, Card = 0x1B2230, Accent = 0x70D9FF, Muted = 0xB0BACA;

    private static TextBlock Text(string text, double size = 14, uint color = 0xF5F8FE, bool bold = false) => new()
    {
        Text = text, FontSize = size, Foreground = Ink(color),
        FontWeight = bold ? FontWeights.SemiBold : FontWeights.Normal,
        TextWrapping = TextWrapping.Wrap, VerticalAlignment = VerticalAlignment.Center
    };

    private static TextBlock Line(string value, double size = 14, uint color = 0xF5F8FE, bool bold = false)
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
        var button = new Button { Content = title, CornerRadius = new CornerRadius(7), Padding = new Thickness(14, 8, 14, 8) };
        if (glyph != null)
        {
            var label = Stack(true, 8);
            label.Children.Add(Icon(glyph, 14));
            label.Children.Add(new TextBlock { Text = title, VerticalAlignment = VerticalAlignment.Center });
            button.Content = label;
        }
        if (primary)
        {
            button.Background = Ink(Accent);
            button.Foreground = Ink(0x072331);
            button.Resources["ButtonBackgroundPointerOver"] = Ink(0xA1E7FF);
            button.Resources["ButtonBackgroundPressed"] = Ink(0x53BFEA);
            button.Resources["ButtonForegroundPointerOver"] = Ink(0x072331);
            button.Resources["ButtonForegroundPressed"] = Ink(0x072331);
            button.FontWeight = FontWeights.SemiBold;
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
        button.Padding = new Thickness(10);
        ToolTipService.SetToolTip(button, title);
        return button;
    }

    private static Grid Artwork(Uri uri, double height, bool shade = false, int radius = 12)
    {
        var grid = new Grid { Height = height, CornerRadius = new CornerRadius(radius), Background = Ink(Card) };
        var source = new BitmapImage { DecodePixelWidth = shade ? 1800 : 550, UriSource = uri };
        grid.Background = new ImageBrush
        {
            ImageSource = source, Stretch = Stretch.UniformToFill,
            AlignmentX = double.IsNaN(height) ? AlignmentX.Right : AlignmentX.Center
        };
        if (shade)
        {
            var gradient = new LinearGradientBrush { StartPoint = new(0, .6), EndPoint = new(1, .32) };
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(247, 6, 12, 22) });
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(188, 6, 12, 22), Offset = .39 });
            gradient.GradientStops.Add(new GradientStop { Color = Color.FromArgb(10, 6, 12, 22), Offset = 1 });
            grid.Children.Add(new Border { Background = gradient });
        }
        return grid;
    }

    private static Grid Meter(double fraction)
    {
        fraction = Math.Clamp(fraction, 0, 1);
        var track = new Grid { Height = 5, CornerRadius = new CornerRadius(3),
            Background = new SolidColorBrush(Color.FromArgb(120, 166, 183, 197)) };
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(fraction, GridUnitType.Star) });
        track.ColumnDefinitions.Add(new ColumnDefinition { Width = new GridLength(1 - fraction, GridUnitType.Star) });
        track.Children.Add(new Border { Background = Ink(Accent), CornerRadius = new CornerRadius(3) });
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
        MaxWidth = width, Padding = new Thickness(32, 18, 32, 38), Spacing = 20,
        HorizontalAlignment = HorizontalAlignment.Stretch
    };

    private ContentDialog Dialog(string title, object content, string accept, string cancel = "Cancel") => new()
    {
        Title = title, Content = content, PrimaryButtonText = accept, CloseButtonText = cancel,
        XamlRoot = frame.XamlRoot, RequestedTheme = ElementTheme.Dark
    };
}
