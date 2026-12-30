using System.Runtime.CompilerServices;

namespace KoK.Windows.Core;

/// <summary>
/// Translates through the same engine abstraction as chat. DeepL is synchronous
/// and is wrapped as a one-chunk stream.
/// </summary>
public sealed class TranslationService
{
    private readonly KoKApiClient _client;

    public TranslationService(KoKApiClient client)
    {
        _client = client;
    }

    public IReadOnlyList<ChatMessage> BuildMessages(
        string text,
        TranslateDirection direction,
        string? promptTemplate = null)
    {
        var target = direction.MakeTarget(text);
        var resolved = PromptTemplate.Fill(
            DefaultPrompts.ResolveTranslation(promptTemplate ?? ""),
            target.LanguageName,
            target.SourceName);
        return
        [
            new ChatMessage { Role = ChatRole.System, Content = resolved },
            new ChatMessage { Role = ChatRole.User, Content = text }
        ];
    }

    public async IAsyncEnumerable<string> StreamAsync(
        string text,
        TranslateDirection direction,
        EngineConfig engine,
        string? promptTemplate,
        [EnumeratorCancellation] CancellationToken cancellationToken = default,
        bool requireCompletion = false)
    {
        var target = direction.MakeTarget(text);
        if (engine.Type == EngineType.DeepL)
        {
            await foreach (var chunk in _client
                               .StreamDeepLAsync(text, target, engine, cancellationToken)
                               .WithCancellation(cancellationToken)
                               .ConfigureAwait(false))
            {
                yield return chunk;
            }
            yield break;
        }

        var messages = BuildMessages(text, direction, promptTemplate);
        await foreach (var chunk in _client
                           .StreamAsync(messages, engine, cancellationToken, requireCompletion)
                           .WithCancellation(cancellationToken)
                           .ConfigureAwait(false))
        {
            yield return chunk;
        }
    }
}
