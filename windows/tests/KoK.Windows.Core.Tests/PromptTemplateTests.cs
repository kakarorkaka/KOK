using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public class PromptTemplateTests
{
    [Fact]
    public void Fill_ReplacesAllSupportedBraceAndCaseVariants()
    {
        var template = "{{TARGET_LANG}} {TARGET_LANG} {{target_lang}} {target_lang} from {{SOURCE_LANG}}";
        var result = PromptTemplate.Fill(template, "Japanese", "English");

        Assert.Equal("Japanese Japanese Japanese Japanese from English", result);
    }

    [Fact]
    public void UnresolvedPlaceholders_ReportsUnknownNamesOnlyOnce()
    {
        var placeholders = PromptTemplate.UnresolvedPlaceholders("{{TARGET_LANG}} {foo} {{BAR}} {foo}");

        Assert.Equal(new[] { "{foo}", "{{BAR}}" }, placeholders);
    }
}
