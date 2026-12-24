using System.Windows;
using System.Windows.Media.Animation;

namespace KoK.Windows;

/// <summary>
/// Shared motion rhythm for the WPF shell. Read the system preference on every
/// call instead of caching it, so toggling "Show animations" applies immediately.
/// Only opacity is animated here; layout, selection dragging and streaming text
/// stay instantaneous and follow the user.
/// </summary>
internal static class UiMotion
{
    public static readonly TimeSpan Fast = TimeSpan.FromMilliseconds(100);
    public static readonly TimeSpan State = TimeSpan.FromMilliseconds(160);
    public static readonly TimeSpan Layout = TimeSpan.FromMilliseconds(220);

    private static bool AnimationsEnabled => SystemParameters.ClientAreaAnimation;

    public static void FadeIn(UIElement element)
    {
        if (!AnimationsEnabled)
        {
            Reset(element);
            return;
        }

        var animation = new DoubleAnimation(0, 1, State)
        {
            EasingFunction = new CubicEase { EasingMode = EasingMode.EaseOut },
            FillBehavior = FillBehavior.Stop,
        };
        element.BeginAnimation(UIElement.OpacityProperty, animation);
        element.Opacity = 1;
    }

    public static void Reset(UIElement element)
    {
        element.BeginAnimation(UIElement.OpacityProperty, null);
        element.Opacity = 1;
    }
}
