using System.Net.WebSockets;
using System.Text;
using System.Text.Json;
using System.Threading.Channels;
using KoK.Windows.Core;
using NAudio.Wave;

namespace KoK.Windows.Services;

/// <summary>
/// 腾讯云混元 ASR 3.0 实时 WebSocket 会话。和 macOS 版使用同一协议：
/// 16k/16bit/单声道 PCM、每 200ms 一块（6400 字节）、slice_type=1 非稳态、
/// slice_type=2 定稿，发 {"type":"end"} 后等 final=1。
/// 「KoK 内置」由 api.openvoice.top 签短时 URL；「腾讯云」使用本机填写凭证。
/// </summary>
public sealed class TencentHyASRRecognitionService : IVoiceRecognitionSession
{
    private const int ChunkBytes = 6400;
    private static readonly TimeSpan HandshakeTimeout = TimeSpan.FromSeconds(5);
    private static readonly TimeSpan FinalTimeout = TimeSpan.FromSeconds(3);

    private readonly object _gate = new();
    private readonly string _installId;
    private readonly bool _useBuiltin;
    private readonly TencentHyASRConfiguration? _configuration;
    private readonly string _hotwordList;

    private ClientWebSocket? _socket;
    private CancellationTokenSource? _cts;
    private WaveInEvent? _waveIn;
    private Channel<byte[]>? _audio;
    private Task? _connection;
    private Task? _sendTask;
    public bool Finalized { get; private set; }
    public string? LastError { get; private set; }
    private Task? _receiveTask;
    private TaskCompletionSource<bool>? _final;
    private readonly TencentHyASRTranscriptAccumulator _accumulator = new();
    private readonly List<byte> _pending = [];
    private string _transcript = "";
    private bool _isListening;
    private bool _stopping;
    private bool _disposed;

    public event Action<string>? TranscriptChanged;
    public event Action<string>? ErrorOccurred;

    public bool IsListening
    {
        get { lock (_gate) return _isListening; }
    }

    public string Transcript
    {
        get { lock (_gate) return _transcript; }
    }

    public TencentHyASRRecognitionService(AppSettings settings)
    {
        _useBuiltin = settings.VoiceRecognitionEngine == VoiceRecognitionEngine.BuiltinHyASR;
        _installId = settings.InstallId;
        _configuration = new TencentHyASRConfiguration(
            settings.TencentAsrAppId,
            settings.TencentAsrSecretId,
            settings.TencentAsrSecretKey);
        _hotwordList = TencentHyASRHotwords.Make(
            TencentHyASRHotwords.PersonalTerms(settings.VoiceTerms),
            TencentHyASRHotwords.BuiltInTerms);
    }

    /// <summary>先启动麦克风，握手成功后按顺序发送内存中的语音。握手失败会通知调用方终止会话。</summary>
    public void Start(string? preferredCulture)
    {
        ObjectDisposedException.ThrowIf(_disposed, this);
        if (IsListening)
        {
            throw new InvalidOperationException("语音识别已经在进行中");
        }
        if (!_useBuiltin && _configuration is not { IsComplete: true })
        {
            throw new InvalidOperationException(
                "腾讯云混元 ASR 配置不完整，请检查 AppID、SecretID 和 SecretKey");
        }

        try
        {
            // Capture from the first syllable while the relay signs and connects.
            // The controller caps recording at 60 s. The queue stays in memory.
            Finalized = false;
            _cts = new CancellationTokenSource();
            _socket = new ClientWebSocket();
            _transcript = "";
            _accumulator.Reset();
            _audio = Channel.CreateBounded<byte[]>(new BoundedChannelOptions(310)
                { SingleReader = true, SingleWriter = false });
            _final = new TaskCompletionSource<bool>(TaskCreationOptions.RunContinuationsAsynchronously);
            _waveIn = new WaveInEvent
            {
                WaveFormat = new WaveFormat(16000, 16, 1),
                BufferMilliseconds = 50,
                NumberOfBuffers = 4
            };
            _waveIn.DataAvailable += OnDataAvailable;
            _waveIn.RecordingStopped += OnRecordingStopped;
            lock (_gate)
            {
                _pending.Clear();
                _stopping = false;
                _isListening = true;
            }
            _waveIn.StartRecording();
            _connection = ConnectAsync(_socket, _cts.Token);
        }
        catch (Exception error)
        {
            Cleanup();
            throw new InvalidOperationException($"无法开始混元语音识别：{error.Message}", error);
        }
    }

    private async Task ConnectAsync(ClientWebSocket socket, CancellationToken token)
    {
        try
        {
            await HandshakeAsync(socket, token).ConfigureAwait(false);
            token.ThrowIfCancellationRequested();
            _receiveTask = ReceiveLoopAsync(token);
            _sendTask = SendLoopAsync(token);
        }
        catch (Exception error)
        {
            if (!token.IsCancellationRequested) Fail($"无法连接语音服务。{error.Message}");
        }
    }

    private async Task HandshakeAsync(ClientWebSocket socket, CancellationToken token)
    {
        Uri uri;
        var voiceId = Guid.NewGuid();
        if (_useBuiltin)
        {
            uri = await TencentHyASRBuiltinSigner
                .RequestSignedUrlAsync(_installId, voiceId, _hotwordList, token)
                .ConfigureAwait(false);
        }
        else
        {
            var signed = TencentHyASRProtocol.MakeSignedUrl(
                _configuration!,
                voiceId,
                DateTimeOffset.UtcNow.ToUnixTimeSeconds(),
                Random.Shared.Next(100_000_000, 1_000_000_000),
                _hotwordList);
            if (signed is null)
            {
                throw new InvalidOperationException("腾讯云混元 ASR 配置不完整");
            }
            uri = new Uri(signed);
        }

        using (var handshake = CancellationTokenSource.CreateLinkedTokenSource(token))
        {
            handshake.CancelAfter(HandshakeTimeout);
            try
            {
                await socket.ConnectAsync(uri, handshake.Token).ConfigureAwait(false);
                var first = await ReceiveTextAsync(socket, handshake.Token).ConfigureAwait(false);
                using var document = JsonDocument.Parse(first);
                var root = document.RootElement;
                var code = TryGetInt(root, "code") ?? -1;
                if (code != 0)
                {
                    var message = TryGetString(root, "message") ?? "未知错误";
                    throw new InvalidOperationException(
                        TencentHyASRProtocol.HandshakeMessage(code, message));
                }
            }
            catch (OperationCanceledException) when (!token.IsCancellationRequested)
            {
                throw new InvalidOperationException("腾讯云语音识别没有响应，请稍后重试");
            }
        }

    }

    private async Task SendLoopAsync(CancellationToken cancellationToken)
    {
        try
        {
            var audio = _audio ?? throw new InvalidOperationException("音频队列不存在");
            await foreach (var chunk in audio.Reader.ReadAllAsync(cancellationToken).ConfigureAwait(false))
            {
                var socket = _socket;
                if (socket is null) break;
                await socket.SendAsync(
                    new ArraySegment<byte>(chunk),
                    WebSocketMessageType.Binary,
                    endOfMessage: true,
                    cancellationToken).ConfigureAwait(false);
            }
        }
        catch (OperationCanceledException)
        {
            // normal stop/cancel
        }
        catch (Exception error)
        {
            Fail($"腾讯云语音识别发送失败：{error.Message}");
        }
    }

    private async Task ReceiveLoopAsync(CancellationToken cancellationToken)
    {
        try
        {
            while (!cancellationToken.IsCancellationRequested)
            {
                var socket = _socket;
                if (socket is null) return;
                var message = await ReceiveTextAsync(socket, cancellationToken).ConfigureAwait(false);
                using var document = JsonDocument.Parse(message);
                var root = document.RootElement;
                var code = TryGetInt(root, "code");
                if (code is not null && code != 0)
                {
                    throw new InvalidOperationException(
                        TencentHyASRProtocol.HandshakeMessage(
                            code.Value,
                            TryGetString(root, "message") ?? "未知错误"));
                }

                var changed = false;
                if (root.TryGetProperty("result", out var result) && result.ValueKind == JsonValueKind.Object)
                {
                    var index = TryGetInt(result, "index") ?? 0;
                    var text = TryGetString(result, "voice_text_str") ?? "";
                    var sliceType = TryGetInt(result, "slice_type");
                    lock (_gate)
                    {
                        _accumulator.Accept(index, text, sliceType);
                        var next = _accumulator.Text;
                        changed = next != _transcript;
                        _transcript = next;
                    }
                }
                if (changed) TranscriptChanged?.Invoke(Transcript);
                if (TryGetInt(root, "final") == 1)
                {
                    _final?.TrySetResult(true);
                    return;
                }
            }
        }
        catch (OperationCanceledException)
        {
            // normal stop/cancel or socket abort
        }
        catch (WebSocketException error)
        {
            Fail($"腾讯云语音识别连接出错：{error.Message}");
        }
        catch (Exception error)
        {
            Fail($"腾讯云语音识别出错：{error.Message}");
        }
    }

    private void OnDataAvailable(object? sender, WaveInEventArgs e)
    {
        lock (_gate)
        {
            if (_stopping || _disposed || e.BytesRecorded <= 0) return;
            _pending.AddRange(e.Buffer.AsSpan(0, e.BytesRecorded).ToArray());
            while (_pending.Count >= ChunkBytes)
            {
                _audio?.Writer.TryWrite(_pending.GetRange(0, ChunkBytes).ToArray());
                _pending.RemoveRange(0, ChunkBytes);
            }
        }
    }

    private void OnRecordingStopped(object? sender, StoppedEventArgs e)
    {
        if (e.Exception is not null)
        {
            Fail($"录音已中断：{e.Exception.Message}");
        }
    }

    public async Task<string> StopAsync()
    {
        lock (_gate)
        {
            _stopping = true;
            _isListening = false;
            if (_pending.Count > 0)
            {
                // Preserve the final sub-200 ms syllable on quick releases.
                var tail = new byte[ChunkBytes];
                _pending.CopyTo(tail);
                _audio?.Writer.TryWrite(tail);
                _pending.Clear();
            }
            _audio?.Writer.TryComplete();
        }
        try { _waveIn?.StopRecording(); } catch { }
        try
        {
            if (_connection != null) await _connection.WaitAsync(TimeSpan.FromSeconds(8)).ConfigureAwait(false);
            if (_sendTask != null) await _sendTask.WaitAsync(TimeSpan.FromSeconds(3)).ConfigureAwait(false);
            if (_socket is { State: WebSocketState.Open } socket)
            {
                using var end = new CancellationTokenSource(FinalTimeout);
                await SendTextAsync(socket, "{\"type\":\"end\"}", end.Token).ConfigureAwait(false);
            }
            if (_final != null) Finalized = await _final.Task.WaitAsync(FinalTimeout).ConfigureAwait(false);
        }
        catch (Exception)
        {
            // Incomplete recognition can be reviewed but must never be auto-sent.
            Finalized = false;
        }

        string text;
        lock (_gate)
        {
            text = _transcript.Trim();
        }
        Cleanup();
        return text;
    }

    public void Cancel()
    {
        lock (_gate)
        {
            _stopping = true;
            _isListening = false;
        }
        Cleanup();
    }

    private static async Task SendTextAsync(
        ClientWebSocket socket,
        string text,
        CancellationToken cancellationToken)
    {
        var bytes = Encoding.UTF8.GetBytes(text);
        await socket.SendAsync(
            new ArraySegment<byte>(bytes),
            WebSocketMessageType.Text,
            endOfMessage: true,
            cancellationToken).ConfigureAwait(false);
    }

    private static async Task<string> ReceiveTextAsync(
        ClientWebSocket socket,
        CancellationToken cancellationToken)
    {
        var buffer = new byte[32 * 1024];
        using var stream = new MemoryStream();
        while (true)
        {
            var result = await socket
                .ReceiveAsync(new ArraySegment<byte>(buffer), cancellationToken)
                .ConfigureAwait(false);
            if (result.MessageType == WebSocketMessageType.Close)
            {
                throw new InvalidOperationException("腾讯云语音识别连接已断开，请重试");
            }
            stream.Write(buffer, 0, result.Count);
            if (stream.Length > 2 * 1024 * 1024)
            {
                throw new InvalidOperationException("腾讯云语音识别返回内容过大");
            }
            if (result.EndOfMessage)
            {
                return Encoding.UTF8.GetString(stream.ToArray());
            }
        }
    }

    private void Fail(string message)
    {
        _final?.TrySetResult(false);
        LastError = message;
        ErrorOccurred?.Invoke(message);
    }

    private static int? TryGetInt(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.TryGetInt32(out var result)
            ? result
            : null;

    private static string? TryGetString(JsonElement element, string name) =>
        element.TryGetProperty(name, out var value) && value.ValueKind == JsonValueKind.String
            ? value.GetString()
            : null;

    private void Cleanup()
    {
        _audio?.Writer.TryComplete();
        _audio = null;

        var waveIn = _waveIn;
        _waveIn = null;
        if (waveIn is not null)
        {
            waveIn.DataAvailable -= OnDataAvailable;
            waveIn.RecordingStopped -= OnRecordingStopped;
            try { waveIn.StopRecording(); } catch { }
            try { waveIn.Dispose(); } catch { }
        }

        var cts = _cts;
        _cts = null;
        try { cts?.Cancel(); } catch { }

        var socket = _socket;
        _socket = null;
        try { socket?.Abort(); } catch { }
        try { socket?.Dispose(); } catch { }
        try { cts?.Dispose(); } catch { }

        _final?.TrySetResult(false);
        _final = null;
        _sendTask = null;
        _receiveTask = null;
        lock (_gate)
        {
            _isListening = false;
            _pending.Clear();
        }
    }

    public void Dispose()
    {
        if (_disposed) return;
        _disposed = true;
        try
        {
            Cancel();
        }
        catch
        {
            // best effort during app shutdown
        }
    }
}
