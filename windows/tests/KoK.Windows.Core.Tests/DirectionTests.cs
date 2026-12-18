using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class DirectionTests
{
    [Fact]
    public void Auto_TranslatesChineseToEnglish_AndEverythingElseToChinese()
    {
        var fromChinese = TranslateDirection.Auto.MakeTarget("你好，世界");
        Assert.Equal("EN-US", fromChinese.Code);
        Assert.Equal("English", fromChinese.LanguageName);
        Assert.Equal("Simplified Chinese", fromChinese.SourceName);

        var fromEnglish = TranslateDirection.Auto.MakeTarget("Hello world");
        Assert.Equal("ZH", fromEnglish.Code);
        Assert.Equal("Simplified Chinese", fromEnglish.LanguageName);
        Assert.Equal("English", fromEnglish.SourceName);
    }

    [Theory]
    [InlineData(TranslateDirection.Zh, "ZH", "Simplified Chinese")]
    [InlineData(TranslateDirection.En, "EN-US", "English")]
    [InlineData(TranslateDirection.Ja, "JA", "Japanese")]
    [InlineData(TranslateDirection.Ko, "KO", "Korean")]
    public void ExplicitDirection_UsesTheExpectedDeepLCodeAndPromptName(
        TranslateDirection direction,
        string code,
        string targetName)
    {
        var target = direction.MakeTarget("whatever");

        Assert.Equal(code, target.Code);
        Assert.Equal(targetName, target.LanguageName);
    }
}
