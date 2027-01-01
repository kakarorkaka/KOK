using System.Runtime.InteropServices;
using System.Windows.Threading;
using KoK.Windows.Core;
using KoK.Windows.Views;

namespace KoK.Windows.Platform;

/// Passive modifier-only gesture. We forward every event immediately. Other keys only
/// cancel the current gesture: their values never leave the callback or get recorded.
internal sealed class VoiceTriggerMonitor : IDisposable
{
    private const int Right = 0xA3, Left = 0xA2;
    private readonly AppHost _host;
    private readonly Hook _callback;
    private readonly Dispatcher _dispatcher = Dispatcher.CurrentDispatcher;
    private readonly DispatcherTimer _hold = new(DispatcherPriority.Input)
        { Interval = TimeSpan.FromMilliseconds(VoiceGesture.HoldMilliseconds) };
    // Only sample mouse buttons during a candidate gesture. Ctrl-click and
    // Ctrl-drag are normal selection gestures and must not activate the mic.
    private readonly DispatcherTimer _buttons = new(DispatcherPriority.Input)
        { Interval = TimeSpan.FromMilliseconds(20) };
    private VoiceGesture _state = new();
    private IntPtr _hook;
    private int _key;
    private int _generation;
    private bool _down;
    private bool _command;
    private long _started;
    private ContextOrigin _origin;

    public VoiceTriggerMonitor(AppHost host)
    {
        _host = host;
        _callback = Observe;
        _hold.Tick += Deadline;
        _buttons.Tick += CheckButtons;
    }

    public void Refresh()
    {
        var key = !_host.Settings.VoiceTriggerConfirmed ? 0 : _host.Settings.VoiceTrigger switch
        {
            VoiceTrigger.RightControl => Right, VoiceTrigger.LeftControl => Left, _ => 0
        };
        if (key == _key) return;
        Reset();
        if (key == 0) return;
        _hook = SetWindowsHookEx(13, _callback, GetModuleHandle(null), 0);
        if (_hook != IntPtr.Zero) _key = key;
        else _host.Tray.ShowError("语音键未能启用", "仍可使用语音快捷键，请检查系统权限。");
    }

    private static bool Pressed(int key) => (GetAsyncKeyState(key) & 0x8000) != 0;

    private static bool MousePressed() => Pressed(1) || Pressed(2) || Pressed(4) || Pressed(5) || Pressed(6);

    private void CheckButtons(object? sender, EventArgs args)
    {
        if (!MousePressed()) return;
        _buttons.Stop();
        _hold.Stop();
        Apply(_state.Chord());
    }

    private IntPtr Observe(int code, IntPtr message, IntPtr data)
    {
        if (code == 0 && _key != 0 && (Marshal.ReadInt32(data, 8) & 0x10) == 0)
        {
            var down = (int)message is 0x100 or 0x104;
            var generation = _generation;
            if (Marshal.ReadInt32(data) == _key && down != _down)
            {
                _down = down;
                var time = Environment.TickCount64;
                var chord = down && (Pressed(_key == Right ? Left : Right) ||
                    Pressed(0x10) || Pressed(0x12) || Pressed(0x5B) || Pressed(0x5C) || MousePressed());
                var origin = down ? ContextOrigin.Current() : default;
                _dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() =>
                {
                    if (generation == _generation) Change(down, time, chord, origin);
                }));
            }
            else if (_down && down && Marshal.ReadInt32(data) != _key)
            {
                _dispatcher.BeginInvoke(DispatcherPriority.Input, new Action(() =>
                {
                    if (generation == _generation) { _buttons.Stop(); _hold.Stop(); Apply(_state.Chord()); }
                }));
            }
        }
        return CallNextHookEx(IntPtr.Zero, code, message, data);
    }

    private void Change(bool down, long time, bool chord, ContextOrigin origin)
    {
        var voice = _host.VoiceController;
        if (down)
        {
            _origin = origin;
            _started = time;
            _buttons.Start();
            if (_state.Down(voice.Dictating, chord || ShortcutRecorder.IsRecording ||
                _host.Screenshots.Busy || (voice.Busy && !voice.Dictating))) _hold.Start();
        }
        else
        {
            _hold.Stop();
            _buttons.Stop();
            if (MousePressed()) Apply(_state.Chord());
            Apply(_state.Release(time - _started));
        }
    }

    private void Deadline(object? sender, EventArgs args)
    {
        _hold.Stop();
        if (_down && Pressed(_key) && !MousePressed() && _origin.Active) Apply(_state.Deadline());
        else Apply(_state.Chord());
    }

    private void Apply(VoiceGesture.Effect effect)
    {
        var voice = _host.VoiceController;
        switch (effect)
        {
            case VoiceGesture.Effect.StartInput when !voice.Busy && _origin.Active:
                voice.ToggleInput();
                break;
            case VoiceGesture.Effect.FinishInput when voice.Dictating:
                voice.ToggleInput();
                break;
            case VoiceGesture.Effect.BeginCommand when !voice.Busy:
                _command = voice.BeginCommand(_origin);
                break;
            case VoiceGesture.Effect.CancelCommand when _command:
                _command = false;
                voice.CancelCommand();
                break;
            case VoiceGesture.Effect.FinishCommand when _command:
                _command = false;
                voice.EndCommand();
                break;
        }
    }

    private void Reset()
    {
        _generation++;
        _buttons.Stop();
        _hold.Stop();
        _key = 0;
        _down = false;
        if (_hook != IntPtr.Zero) UnhookWindowsHookEx(_hook);
        _hook = IntPtr.Zero;
        if (_command) _host.VoiceController.CancelCommand();
        _command = false;
        _state = new();
    }

    public void Dispose()
    {
        Reset();
        _hold.Tick -= Deadline;
        _buttons.Tick -= CheckButtons;
    }

    private delegate IntPtr Hook(int code, IntPtr message, IntPtr data);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern IntPtr SetWindowsHookEx(int type, Hook hook, IntPtr module, uint threadId);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr message, IntPtr data);
    [DllImport("user32.dll")] private static extern short GetAsyncKeyState(int key);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] private static extern IntPtr GetModuleHandle(string? name);
}
