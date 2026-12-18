using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class StreamParserTests
{
    [Fact]
    public void OpenAIDelta_ReadsContentAndIgnoresMalformedPayloads()
    {
        Assert.Equal("你好", KoKStreamParser.ExtractText(
            """{"choices":[{"delta":{"content":"你好"}}]}""",
            EngineType.OpenAICompatible));
        Assert.Null(KoKStreamParser.ExtractText("not json", EngineType.OpenAICompatible));
        Assert.Null(KoKStreamParser.ExtractText(
            """{"choices":[{"delta":{"reasoning_content":"internal"}}]}""",
            EngineType.OpenAICompatible));
    }

    [Fact]
    public void Gemini_ReadsAllTextParts()
    {
        var json = """{"candidates":[{"content":{"parts":[{"text":"Hello "},{"text":"world"}]}}]}""";

        Assert.Equal("Hello world", KoKStreamParser.ExtractText(json, EngineType.Gemini));
    }

    [Fact]
    public void CompleteOpenAI_ReadsMessageContent()
    {
        var json = """{"choices":[{"message":{"role":"assistant","content":"full answer"}}]}""";

        Assert.Equal("full answer", KoKStreamParser.ExtractCompleteText(json, EngineType.OpenAICompatible));
        Assert.Null(KoKStreamParser.ExtractCompleteText("{}", EngineType.OpenAICompatible));
    }
}
