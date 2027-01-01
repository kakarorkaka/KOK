using KoK.Windows.Services;
using System.Windows.Automation;
using System.Windows.Automation.Text;

namespace KoK.Windows.Platform;

/// Only allow direct insertion in the same enabled, editable field with a collapsed
/// selection at the original position. Other applications receive a local draft.
internal sealed record DictationTarget(IntPtr Window, int[] Id, int Position, int Length)
{
    public static async Task<DictationTarget?> ReadAsync(IntPtr window)
    {
        try
        {
            return await Task.Run(() => Read(window)).WaitAsync(TimeSpan.FromMilliseconds(750));
        }
        catch (Exception) { return null; }
    }

    private static DictationTarget? Read(IntPtr window)
    {
        if (window == IntPtr.Zero || window != NativeMethods.GetForegroundWindow() ||
            ClipboardService.IsLikelyTerminal(window)) return null;
        var field = AutomationElement.FocusedElement;
        if (field == null) return null;
        NativeMethods.GetWindowThreadProcessId(window, out var pid);
        var focus = field.Current;
        if (focus.ProcessId != pid || !focus.HasKeyboardFocus || !focus.IsEnabled || focus.IsPassword ||
            focus.IsOffscreen || (focus.ControlType != ControlType.Edit && focus.ControlType != ControlType.Document) ||
            !field.TryGetCurrentPattern(TextPattern.Pattern, out var pattern) || pattern is not TextPattern text)
            return null;
        var selection = text.GetSelection();
        if (selection.Length != 1 || selection[0].CompareEndpoints(TextPatternRangeEndpoint.Start,
            selection[0], TextPatternRangeEndpoint.End) != 0 ||
            selection[0].GetAttributeValue(TextPattern.IsReadOnlyAttribute) is not false) return null;
        var range = text.DocumentRange;
        var length = range.GetText(100001).Length;
        if (length > 100000) return null;
        range.MoveEndpointByRange(TextPatternRangeEndpoint.End, selection[0], TextPatternRangeEndpoint.Start);
        var id = field.GetRuntimeId();
        return id is { Length: > 0 } && window == NativeMethods.GetForegroundWindow()
            ? new(window, id, range.GetText(100001).Length, length) : null;
    }

    public async Task<bool> IsCurrentAsync()
    {
        var now = await ReadAsync(Window);
        return now != null && now.Position == Position && now.Length == Length && now.Id.SequenceEqual(Id);
    }
}
