using KoK.Windows.Core;
using static KoK.Windows.Core.VoiceGesture.Effect;

namespace KoK.Windows.Core.Tests;

public class VoiceInteractionTests
{
    [Theory]
    [InlineData(60)]
    [InlineData(299)]
    public void OneTapOneToggleEvenWhenRepeated(int ms)
    {
        var key = new VoiceGesture();
        Assert.True(key.Down(false, false));
        Assert.False(key.Down(false, false));
        Assert.Equal(StartInput, key.Release(ms));
        Assert.Equal(None, key.Release(ms));
        Assert.False(key.Down(true, false));
        Assert.Equal(None, key.Deadline());
        Assert.Equal(FinishInput, key.Release(1500));
    }

    [Fact]
    public void HoldingACommandCannotBecomeDictation()
    {
        var key = new VoiceGesture();
        Assert.True(key.Down(false, false));
        Assert.Equal(BeginCommand, key.Deadline());
        Assert.Equal(None, key.Deadline());
        Assert.Equal(FinishCommand, key.Release(430));
        Assert.Equal(None, key.Deadline());
    }

    [Fact]
    public void MissedDeadlineNeverStartsLateDictation()
    {
        var key = new VoiceGesture();
        key.Down(false, false);
        Assert.Equal(None, key.Release(VoiceGesture.HoldMilliseconds));
        Assert.Equal(None, key.Deadline());
    }

    [Fact]
    public void ChordBlocksPendingAndCancelsStartedCommand()
    {
        var key = new VoiceGesture();
        key.Down(false, false);
        Assert.Equal(None, key.Chord());
        Assert.Equal(None, key.Deadline());
        Assert.Equal(None, key.Release(150));
        key.Down(false, false);
        key.Deadline();
        Assert.Equal(CancelCommand, key.Chord());
        Assert.Equal(None, key.Chord());
        Assert.Equal(None, key.Release(400));
        key.Down(true, false);
        Assert.Equal(None, key.Chord());
        Assert.Equal(None, key.Release(150));
    }

    [Fact]
    public void BusyRecorderCannotStartOrFinishAnyMode()
    {
        var key = new VoiceGesture();
        Assert.False(key.Down(true, true));
        Assert.Equal(None, key.Deadline());
        Assert.Equal(None, key.Release(80));
        Assert.True(key.Down(false, false));
    }

    [Theory]
    [InlineData("帮我回复")]
    [InlineData("翻译一下。 ")]
    [InlineData("这张照片里面有几个人")]
    [InlineData("Please explain this image.")]
    [InlineData("What does this paragraph mean?")]
    public void ReferencesWithoutMaterialNeedReview(string question) =>
        Assert.True(VoiceInteraction.MissingSource(question));

    [Fact]
    public void ContextFreeQuestionAndDraftAppend()
    {
        Assert.False(VoiceInteraction.MissingSource("明天几点日出"));
        Assert.Equal("原草稿\n口述", VoiceInteraction.Append("原草稿", "口述"));
        Assert.Equal("口述", VoiceInteraction.Append("", "口述"));
    }

    [Theory]
    [InlineData("不能在 3:45 发送", "能在 3:45 发送。")]
    [InlineData("付 520 元", "付 5200 元。")]
    [InlineData("有两个人", "有三个人。")]
    [InlineData("交给 KoK", "交给 KDK。")]
    [InlineData("别发送", "好的，我已经帮你发送了。")]
    [InlineData("十一点开会", "")]
    public void UnsafePolishFallsBackToSource(string original, string altered) =>
        Assert.Equal(original, VoiceInteraction.CheckedPolish(original, altered));

    [Fact]
    public void PolishPreservesTermsAndDropsFillers()
    {
        const string original = "嗯明天明天 3:45 发给 KoK";
        const string cleaned = "明天 3:45 发给 KoK。";
        Assert.Equal(cleaned, VoiceInteraction.CheckedPolish(original, cleaned));
        var request = VoiceInteraction.PolishRequest(original, PolishStrength.Light);
        Assert.Equal(ChatRole.System, request[0].Role);
        Assert.Equal(original, request[1].Content);
        Assert.All(request, message => Assert.Null(message.ImageJpeg));
    }

    [Fact]
    public void UpgradeRequiresExplicitOptInBeforeSingleKeyOrCleanup()
    {
        var legacy = KoKJson.Deserialize<AppSettings>("{}")!;
        Assert.False(legacy.VoiceTriggerConfirmed);
        Assert.False(legacy.VoicePolish);
        Assert.Equal(VoiceTrigger.RightControl, legacy.VoiceTrigger);
    }
}
