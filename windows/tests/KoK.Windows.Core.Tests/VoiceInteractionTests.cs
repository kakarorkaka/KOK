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

    [Theory]
    [InlineData("好的")]
    [InlineData("谢谢！")]
    [InlineData("马上到")]
    [InlineData("明早九点半我在楼下等你。")]
    public void AlreadyFinishedMessagesCanStayLocal(string text)
    {
        Assert.False(VoiceInteraction.NeedsPolish(text, PolishStrength.Standard));
        Assert.False(VoiceInteraction.NeedsPolish(text, PolishStrength.Light));
        Assert.True(VoiceInteraction.NeedsPolish(text, PolishStrength.Formal));
    }

    [Theory]
    [InlineData("嗯那个我觉得可以。")]
    [InlineData("今天今天不来。")]
    [InlineData("能帮我看下这个吗")]
    [InlineData("明天有时间吗。")]
    [InlineData("周三不对周四见。")]
    [InlineData("更新 KoK 7.0。")]
    [InlineData("we we should go")]
    public void DisfluenciesRemainEligibleForCleanup(string text)
    {
        Assert.True(VoiceInteraction.NeedsPolish(text, PolishStrength.Standard));
        Assert.True(VoiceInteraction.PolishBudget(text.Length) < TimeSpan.FromSeconds(5));
    }

    [Theory]
    [InlineData("我们下周三，不对，下周四下午两点在三楼会议室同步一次，主要讨论 V4.1 Flash 和 SenseVoice 的评测结果。","我们下周四下午两点在三楼会议室同步一次，主要讨论 V4.1 Flash 和 SenseVoice 的评测结果。")]
    [InlineData("那个我们三点说错了四点再碰一下。","我们四点再碰一下。")]
    [InlineData("报价 300 元，不对，350 元。","报价 350 元。")]
    [InlineData("这个版本我觉得可以先发，先发一版，然后周五再看反馈，周五看完反馈再决定要不要改。","这个版本我觉得可以先发一版，然后周五再看反馈，看完反馈再决定要不要改。")]
    [InlineData("呃，那个，我想说的是，就是明天如果下雨的话，我们就改到线上，嗯，线上会议，然后你记得把链接发给大家，好吧，就这些。","明天如果下雨的话，我们就改到线上会议，然后你记得把链接发给大家。")]
    [InlineData("um I I really need OpenAI and KoK","I really need OpenAI and KoK.")]
    [InlineData("帮我解释一下这个函数是什么意思","帮我解释一下，这个函数是什么意思？")]
    public void AcceptsClearSelfCorrectionsAndPreservesIntent(string original, string result) =>
        Assert.Equal(result, VoiceInteraction.CheckedPolish(original, result));

    [Theory]
    [InlineData("周三，不对，下周四上午开会", "周三上午开会。")]
    [InlineData("下周三或者下周四上午开会", "下周四上午开会。")]
    [InlineData("预算最多是 3500 元", "预算是 3500 元。")]
    [InlineData("如果可以，周五发", "可以，周五发。")]
    [InlineData("周五先不要上线，周六再发布", "周五先上线，周六再不要发布。")]
    [InlineData("不要上线，可以先测试", "可以上线，不要测试。")]
    [InlineData("五百元给张三，五百元给李四", "五百元给张三，给李四。")]
    [InlineData("报价为 300 元", "报价为 300 万元。")]
    [InlineData("签字之前先付款", "签字之后先付款。")]
    [InlineData("温度 -20 度", "温度 20 度。")]
    [InlineData("王小明说请注意一下", "王晓明说请注意一下。")]
    [InlineData("运行 --dry-run 检查文件", "运行 dry-run 检查文件。")]
    [InlineData("打开 https://demo.example/test?q=1", "打开 https://demo.example/test?x=1。")]
    [InlineData("保持 getUserID 不变", "保持 getUserId 不变。")]
    [InlineData("下周三下午和大家讨论一下", "下周三上午和大家讨论一下。")]
    [InlineData("请问是否可以提前一天发货", "提前一天发货。")]
    [InlineData("把文件移到 /Users/demo/QA", "把文件移到 Users/demo/QA。")]
    [InlineData("报销金额是 300 元", "报销金额是 300 美元。")]
    [InlineData("给我写一封邮件告诉大家明天来开会", "我已经写一封邮件告诉大家明天来开会。")]
    public void RejectsChangesToIntentOrIdentifiers(string original, string result) =>
        Assert.Equal(original, VoiceInteraction.CheckedPolish(original, result));

    [Fact]
    public void LocalVocabularyProtectsTermsDespiteOtherEdits()
    {
        const string original = "嗯王小明今天晚点开会，应该可以吧";
        Assert.Equal(original, VoiceInteraction.CheckedPolish(original, "王晓明今天晚点开会，应该可以吧。", "王小明"));
    }
}
