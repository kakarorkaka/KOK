using System.Globalization;
using System.Speech.Recognition;
using System.Text;

namespace KoK.Windows.Services;

public sealed record VoiceLanguageInfo(string CultureName, string DisplayName);

/// <summary>
/// Shared surface for the system speech wrapper and the cloud Hy-ASR session.
/// </summary>
public interface IVoiceRecognitionSession : IDisposable
{
    bool IsListening { get; }
    string Transcript { get; }
    bool Finalized { get; }
    event Action<string>? TranscriptChanged;
    event Action<string>? ErrorOccurred;
    void Start(string? preferredCulture);
    Task<string> StopAsync();
    void Cancel();
}

/// <summary>
/// Thin wrapper around Windows desktop speech recognition (System.Speech).
/// It intentionally keeps only the incremental dictation text; no audio is stored.
/// </summary>
public sealed class VoiceRecognitionService : IVoiceRecognitionSession
{
    private readonly object _gate = new();
    private readonly List<string> _finals = [];
    private string _hypothesis = "";
    private SpeechRecognitionEngine? _engine;
    private bool _stopping;
    private bool _disposed;

    public bool IsListening { get; private set; }
    public bool Finalized { get; private set; }

    public event Action<string>? TranscriptChanged;
    public event Action<string>? ErrorOccurred;

    public string Transcript
    {
        get
        {
            lock (_gate)
            {
                return BuildTranscriptLocked().Trim();
            }
        }
    }

    public static IReadOnlyList<VoiceLanguageInfo> InstalledLanguages()
    {
        try
        {
            return SpeechRecognitionEngine.InstalledRecognizers()
                .GroupBy(info => info.Culture.Name, StringComparer.OrdinalIgnoreCase)
                .Select(group =>
                {
                    var info = group.First();
                    var description = string.IsNullOrWhiteSpace(info.Description)
                        ? info.Culture.DisplayName
                        : info.Description;
                    return new VoiceLanguageInfo(info.Culture.Name, $"{description} ({info.Culture.Name})");
                })
                .OrderBy(info => info.CultureName, StringComparer.OrdinalIgnoreCase)
                .ToList();
        }
        catch
        {
            return [];
        }
    }

    /// <summary>Start a fresh dictation session, preferring the requested culture.</summary>
    public void Start(string? preferredCulture)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (IsListening)
        {
            throw new InvalidOperationException("语音识别已经在进行中");
        }

        var installed = SpeechRecognitionEngine.InstalledRecognizers();
        if (installed.Count == 0)
        {
            throw new InvalidOperationException(
                "Windows 没有安装可用的语音识别语言。请在 Windows 设置 → 语言中安装语音识别，然后重试。");
        }

        var info = ChooseRecognizer(installed, preferredCulture);
        var engine = new SpeechRecognitionEngine(info);
        try
        {
            lock (_gate)
            {
                _finals.Clear();
                _hypothesis = "";
                _stopping = false;
            }
            engine.LoadGrammar(new DictationGrammar());
            engine.SpeechHypothesized += OnSpeechHypothesized;
            engine.SpeechRecognized += OnSpeechRecognized;
            engine.RecognizeCompleted += OnRecognizeCompleted;
            engine.SetInputToDefaultAudioDevice();
            _engine = engine;
            IsListening = true;
            engine.RecognizeAsync(RecognizeMode.Multiple);
        }
        catch (Exception error)
        {
            DetachAndDispose(engine);
            IsListening = false;
            throw new InvalidOperationException(
                $"无法开始语音识别：{error.Message}。请检查麦克风权限和默认录音设备。", error);
        }
    }

    /// <summary>Stop listening, wait briefly for the current utterance, and return all text.</summary>
    public async Task<string> StopAsync()
    {
        SpeechRecognitionEngine? engine;
        lock (_gate)
        {
            engine = _engine;
            if (engine is null)
            {
                IsListening = false;
                return Transcript;
            }
            _stopping = true;
            IsListening = false;
        }

        var completed = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
        EventHandler<RecognizeCompletedEventArgs> handler = (_, e) => completed.TrySetResult(!e.Cancelled && e.Error == null);
        engine.RecognizeCompleted += handler;
        try
        {
            try
            {
                engine.RecognizeAsyncStop();
            }
            catch (InvalidOperationException)
            {
                completed.TrySetResult(true);
            }
            await Task.WhenAny(completed.Task, Task.Delay(TimeSpan.FromMilliseconds(1200))).ConfigureAwait(false);
            Finalized = completed.Task.IsCompletedSuccessfully && completed.Task.Result;
        }
        finally
        {
            engine.RecognizeCompleted -= handler;
        }

        string text;
        lock (_gate)
        {
            // A hypothesis without the final recognition event is a draft,
            // even when the engine itself shut down without reporting an error.
            if (_hypothesis.Length != 0) Finalized = false;
            text = BuildTranscriptLocked().Trim();
            _engine = null;
        }
        DetachAndDispose(engine);
        return text;
    }

    /// <summary>Abort immediately; no transcript is returned to the caller.</summary>
    public void Cancel()
    {
        SpeechRecognitionEngine? engine;
        lock (_gate)
        {
            engine = _engine;
            _engine = null;
            _finals.Clear();
            _hypothesis = "";
            IsListening = false;
        }
        if (engine is not null)
        {
            DetachAndDispose(engine);
        }
    }

    private static RecognizerInfo ChooseRecognizer(
        IReadOnlyCollection<RecognizerInfo> installed,
        string? preferredCulture)
    {
        if (!string.IsNullOrWhiteSpace(preferredCulture))
        {
            var exact = installed.FirstOrDefault(info =>
                info.Culture.Name.Equals(preferredCulture, StringComparison.OrdinalIgnoreCase));
            if (exact is not null)
            {
                return exact;
            }

            var language = preferredCulture.Split('-')[0];
            var sameLanguage = installed.FirstOrDefault(info =>
                info.Culture.TwoLetterISOLanguageName.Equals(language, StringComparison.OrdinalIgnoreCase));
            if (sameLanguage is not null)
            {
                return sameLanguage;
            }
        }

        return installed.First();
    }

    private void OnSpeechHypothesized(object? sender, SpeechHypothesizedEventArgs e)
    {
        string transcript;
        lock (_gate)
        {
            if (_stopping || _engine is null)
            {
                return;
            }
            _hypothesis = e.Result?.Text ?? "";
            transcript = BuildTranscriptLocked().Trim();
        }
        TranscriptChanged?.Invoke(transcript);
    }

    private void OnSpeechRecognized(object? sender, SpeechRecognizedEventArgs e)
    {
        var text = e.Result?.Text?.Trim() ?? "";
        if (text.Length == 0)
        {
            return;
        }
        string transcript;
        lock (_gate)
        {
            // RecognizeAsyncStop can still replace the hypothesis with the
            // final utterance before RecognizeCompleted. Ignore stale sessions.
            if (_engine is null || !ReferenceEquals(sender, _engine))
            {
                return;
            }
            _finals.Add(text);
            _hypothesis = "";
            transcript = BuildTranscriptLocked().Trim();
        }
        TranscriptChanged?.Invoke(transcript);
    }

    private void OnRecognizeCompleted(object? sender, RecognizeCompletedEventArgs e)
    {
        if (_stopping)
        {
            return;
        }
        if (e.Error is not null)
        {
            ErrorOccurred?.Invoke(e.Error.Message);
        }
    }

    private string BuildTranscriptLocked()
    {
        if (_finals.Count == 0)
        {
            return _hypothesis;
        }
        var result = _finals[0];
        for (var index = 1; index < _finals.Count; index++)
        {
            result = JoinSpeech(result, _finals[index]);
        }
        return _hypothesis.Length == 0 ? result : JoinSpeech(result, _hypothesis);
    }

    private static string JoinSpeech(string left, string right)
    {
        if (left.Length == 0) return right;
        if (right.Length == 0) return left;
        if (char.IsWhiteSpace(left[^1]) || char.IsWhiteSpace(right[0])) return left + right;
        if (IsCjk(left[^1]) || IsCjk(right[0])) return left + right;
        if (char.IsPunctuation(right[0]) || char.IsSymbol(right[0])) return left + right;
        return left + " " + right;
    }

    private static bool IsCjk(char c) => c switch
    {
        >= '\u3000' and <= '\u303F' => true,
        >= '\u3040' and <= '\u30FF' => true,
        >= '\u3400' and <= '\u4DBF' => true,
        >= '\u4E00' and <= '\u9FFF' => true,
        >= '\uF900' and <= '\uFAFF' => true,
        >= '\uFF00' and <= '\uFFEF' => true,
        _ => false
    };

    private void DetachAndDispose(SpeechRecognitionEngine engine)
    {
        try
        {
            engine.SpeechHypothesized -= OnSpeechHypothesized;
            engine.SpeechRecognized -= OnSpeechRecognized;
            engine.RecognizeCompleted -= OnRecognizeCompleted;
            engine.RecognizeAsyncCancel();
            engine.SetInputToNull();
        }
        catch
        {
            // already stopped or audio device disappeared
        }
        engine.Dispose();
    }

    public void Dispose()
    {
        if (_disposed)
        {
            return;
        }
        _disposed = true;
        Cancel();
    }
}
