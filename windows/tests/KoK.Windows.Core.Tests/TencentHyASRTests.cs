using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class TencentHyASRTests
{
    [Fact]
    public void SignedUrl_MatchesTheServerVerifiedVector()
    {
        var configuration = new TencentHyASRConfiguration(
            "1250000000", "AKIDtest", "secret");
        var url = TencentHyASRProtocol.MakeSignedUrl(
            configuration,
            Guid.Parse("11111111-1111-1111-1111-111111111111"),
            timestamp: 1700000000,
            nonce: 123456789,
            hotwordList: "腾讯云|8,ASR|3");

        Assert.Equal(
            "wss://asr.cloud.tencent.com/asr/v2/1250000000?engine_model_type=Hy-ASR"
            + "&expired=1700003600&hotword_list=%E8%85%BE%E8%AE%AF%E4%BA%91%7C8%2CASR%7C3"
            + "&needvad=1&nonce=123456789&secretid=AKIDtest&timestamp=1700000000"
            + "&voice_format=1&voice_id=11111111-1111-1111-1111-111111111111"
            + "&signature=YDqQJdtrtvMVUn3RhQEZV2mfjdA%3D",
            url);
    }

    [Fact]
    public void IncompleteConfiguration_DoesNotProduceAUrl()
    {
        Assert.Null(TencentHyASRProtocol.MakeSignedUrl(
            new TencentHyASRConfiguration("", "AKIDtest", "secret"),
            Guid.NewGuid(), 1700000000, 123456789));
    }

    [Fact]
    public void TranscriptAccumulator_ReplacesPartialAndJoinsByIndex()
    {
        var accumulator = new TencentHyASRTranscriptAccumulator();
        accumulator.Accept(0, "", 0);
        Assert.Equal("", accumulator.Text);
        accumulator.Accept(0, "你", 1);
        Assert.Equal("你", accumulator.Text);
        accumulator.Accept(1, "先说一句", 1);
        accumulator.Accept(1, "先说一句话", 1);
        accumulator.Accept(2, "第二句", 2);

        Assert.Equal("你先说一句话第二句", accumulator.Text);
    }

    [Fact]
    public void Hotwords_SkipSpacesAndDuplicates_AndCapAt128()
    {
        var result = TencentHyASRHotwords.Make(
            ["王小明", "API Key", "王小明", "深言科技"],
            ["API", "API Key", "SenseVoice"]);
        Assert.Equal("王小明|8,深言科技|8,API|3,SenseVoice|3", result);

        var many = Enumerable.Range(0, 200).Select(index => $"词{index}");
        Assert.Equal(128, TencentHyASRHotwords.Make(many, []).Split(',').Length);
    }

    [Fact]
    public void NewWindowsSettings_DefaultToBuiltinHyAsr()
    {
        var directory = Path.Combine(Path.GetTempPath(), "kok-win-asr-" + Guid.NewGuid().ToString("N"));
        try
        {
            var path = Path.Combine(directory, "settings.json");
            var store = new SettingsStore(path);
            Assert.Equal(VoiceRecognitionEngine.BuiltinHyASR, store.Settings.VoiceRecognitionEngine);

            store.Settings.VoiceRecognitionEngine = VoiceRecognitionEngine.TencentHyASR;
            store.Settings.TencentAsrAppId = "1250000000";
            store.Settings.TencentAsrSecretId = "id";
            store.Settings.TencentAsrSecretKey = "key";
            store.Save();

            var reloaded = new SettingsStore(path);
            Assert.Equal(VoiceRecognitionEngine.TencentHyASR, reloaded.Settings.VoiceRecognitionEngine);
            Assert.Equal("1250000000", reloaded.Settings.TencentAsrAppId);
            Assert.Equal("id", reloaded.Settings.TencentAsrSecretId);
            Assert.Equal("key", reloaded.Settings.TencentAsrSecretKey);
        }
        finally
        {
            try { Directory.Delete(directory, recursive: true); } catch { }
        }
    }

    [Fact]
    public void HandshakeCodes_MapToActionableMessages()
    {
        Assert.Contains("QcloudASRFullAccess", TencentHyASRProtocol.HandshakeMessage(4002, "x"));
        Assert.Contains("后付费", TencentHyASRProtocol.HandshakeMessage(4004, "x"));
    }
}
