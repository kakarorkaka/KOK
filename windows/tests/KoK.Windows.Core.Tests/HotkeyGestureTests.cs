using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class HotkeyGestureTests
{
    [Theory]
    [InlineData("Ctrl+2", "Ctrl+2")]
    [InlineData("control + shift + q", "Ctrl+Shift+Q")]
    [InlineData("Alt+F12", "Alt+F12")]
    [InlineData("Win+3", "Win+3")]
    public void TryParse_AcceptsSupportedGestures(string input, string canonical)
    {
        Assert.True(HotkeyGesture.TryParse(input, out var gesture));
        Assert.NotNull(gesture);
        Assert.Equal(canonical, gesture.ToString());
        Assert.True(gesture.IsValid);
    }

    [Theory]
    [InlineData("2")]
    [InlineData("Ctrl")]
    [InlineData("Ctrl+")]
    [InlineData("Ctrl+Shift")]
    [InlineData("Ctrl+Space")]
    [InlineData("Ctrl+13")]
    public void TryParse_RejectsIncompleteOrUnsupportedGestures(string input)
    {
        Assert.False(HotkeyGesture.TryParse(input, out _));
    }

    [Fact]
    public void Win32Values_MapToRegisterHotKeyConstants()
    {
        var gesture = HotkeyGesture.Parse("Ctrl+Alt+2");

        Assert.Equal(0x0002u | 0x0001u, gesture.Win32Modifiers);
        Assert.Equal((uint)'2', gesture.VirtualKey);
    }
}
