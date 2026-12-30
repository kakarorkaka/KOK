using System.Globalization;
using System.Text;
using System.Text.Json;
using System.Text.Json.Serialization;

namespace KoK.Windows.Core;

/// <summary>One user-defined natural-language action.</summary>
public sealed record UserAction
{
    public Guid Id { get; init; } = Guid.NewGuid();
    public string Name { get; init; } = string.Empty;
    public string Instruction { get; init; } = string.Empty;
    public string Shortcut { get; init; } = string.Empty;
    public bool Enabled { get; init; } = true;
    public bool Pinned { get; init; }
    public bool AllowReplace { get; init; }
}

/// <summary>
/// JSON-backed local action store. Templates, defaults, search ordering and
/// the portable exchange format mirror the macOS ActionStore. Imported actions
/// are always disabled and lose their shortcuts; this store does not register
/// system hotkeys or handle built-in shortcut conflicts.
/// </summary>
public sealed class UserActionStore
{
    private const int SchemaVersion = 1;
    private const int MaxNameLength = 32;
    private const int MaxInstructionLength = 4000;
    private const int MaxNameBytes = 512;
    private const int MaxInstructionBytes = 20_000;
    private const int MaxActions = 200;
    private const int DefaultActionCount = 5;
    private const int MaxImportBytes = 5 * 1024 * 1024;

    private const string ReadOnlyMessage = "本机动作数据当前为只读，无法保存更改；原始数据未被覆盖。";
    private const string EmptyNameMessage = "动作名称不能为空。";
    private const string NameTooLongMessage = "动作名称不能超过 32 个字符。";
    private const string EmptyInstructionMessage = "动作指令不能为空。";
    private const string InstructionTooLongMessage = "动作指令不能超过 4000 个字符。";
    private const string InvalidShortcutMessage =
        "快捷键不可用：请使用 Ctrl、Alt、Shift 或 Win 搭配字母、数字或 F1–F12 的组合。";
    private const string DuplicateIdMessage = "动作数据中存在重复的标识，已拒绝处理。";
    private const string TooManyActionsMessage = "动作总数不能超过 200 条。";
    private const string ImportTooManyMessage = "一次最多导入 200 个动作。";
    private const string ImportTooLargeMessage = "导入数据不能超过 5 MiB。";
    private const string InvalidImportMessage = "导入失败：数据格式无效或字段不完整。";
    private const string CorruptDataMessage = "本机动作数据格式无效或内容不一致。";
    private const string ActionNotFoundMessage = "找不到要操作的动作。";
    private const string ExportFailedMessage = "无法生成动作导出数据。";

    private static readonly UTF8Encoding StrictUtf8 = new(false, true);
    private static readonly UTF8Encoding Utf8NoBom = new(false);

    private readonly object _gate = new();
    private readonly string _filePath;
    private readonly List<UserAction> _items = [];
    private readonly Dictionary<Guid, ulong> _usage = [];
    private bool _readOnly;

    public UserActionStore(string path)
    {
        if (string.IsNullOrWhiteSpace(path))
        {
            throw new ArgumentException("动作数据文件路径不能为空。", nameof(path));
        }

        _filePath = Path.GetFullPath(path);
        Load();
    }

    /// <summary>
    /// The static templates are created on every access so that different
    /// stores (and different imports) never share action identifiers.
    /// </summary>
    public static IReadOnlyList<UserAction> Templates => new UserAction[]
    {
        new()
        {
            Name = "润色表达",
            Instruction = "请在不改变原意的前提下，润色下面这段内容，让表达更自然、清晰、得体。直接给出润色后的文本，不要解释。"
        },
        new()
        {
            Name = "简短一点",
            Instruction = "请把下面这段内容精简得更短，同时保留关键信息、原意和必要限定。直接给出精简后的文本，不要解释。"
        },
        new()
        {
            Name = "帮我回复",
            Instruction = "请根据下面这段内容，帮我写一条得体的回复。语气自然，回应关键问题，不编造未知信息，可直接发送。只给出回复文本。"
        },
        new()
        {
            Name = "解释一下",
            Instruction = "请用通俗、清晰的语言解释下面这段内容，保留关键术语，必要时给出一个简单例子。直接给出解释，不要重复原文。"
        },
        new()
        {
            Name = "提取重点",
            Instruction = "请从下面这段内容中提取最重要的信息，按要点简洁列出，不遗漏关键数字、结论和待办事项。只输出要点。"
        },
        new()
        {
            Name = "列出行动项",
            Instruction = "请从下面这段内容中整理出可执行的行动项，写清谁需要做什么、何时完成（原文没有的信息不要编造）。用清单输出。"
        },
        new()
        {
            Name = "换个说法",
            Instruction = "请用另一种表达方式重写下面这段内容，保持原意、事实和语气不变，让句式更自然。只给出改写后的文本。"
        },
        new()
        {
            Name = "检查语气",
            Instruction = "请检查下面这段内容的语气是否清晰、礼貌、适合当前沟通场景；如有冒犯或含混之处，请说明并给出修改后的版本。"
        },
        new()
        {
            Name = "整理成清单",
            Instruction = "请把下面这段内容整理成结构清晰的清单，按主题归类，保留原文的重要细节和顺序。直接输出清单。"
        },
        new()
        {
            Name = "写个开头",
            Instruction = "请根据下面这段内容写一个自然、简洁的开头，概括主题并引导读者继续阅读。不要加入原文没有的事实。"
        },
        new()
        {
            Name = "去 AI 味",
            Instruction = "像写给熟悉的同事一样改写。删去空洞套话、口号和不必要的总结，保留事实、数据、语气和必要的限定。不编造经历，只给正文。",
            AllowReplace = true
        },
        new()
        {
            Name = "检查错别字",
            Instruction = "只修正明显的错别字、语法和标点问题。不要改动专有名词、数字、格式、用词习惯或语气。无误时原样返回，只输出修订文本。",
            AllowReplace = true
        },
        new()
        {
            Name = "读懂报错",
            Instruction = "用中文说明报错发生在哪一步，区分已知信息和推测，给出最值得先检查的一处和验证方法。不要虚构代码、路径或行号。"
        },
        new()
        {
            Name = "写成英文邮件",
            Instruction = "把原文写成自然简洁的英文邮件。保留时间、专有名词和不确定语气，不自行添加承诺或落款。只输出邮件正文。"
        }
    };

    public IReadOnlyList<UserAction> Items
    {
        get
        {
            lock (_gate)
            {
                return _items.ToArray();
            }
        }
    }

    /// <summary>
    /// Enabled actions whose names contain every query token, ordered by
    /// pinned, most recently used, then original insertion order.
    /// </summary>
    public IEnumerable<UserAction> Search(string query)
    {
        lock (_gate)
        {
            var tokens = SearchTokens(query);
            var matches = new List<(UserAction Action, int Index)>();
            for (var index = 0; index < _items.Count; index++)
            {
                var action = _items[index];
                if (action.Enabled && MatchesSearch(tokens, action.Name))
                {
                    matches.Add((action, index));
                }
            }

            return matches
                .OrderByDescending(entry => entry.Action.Pinned)
                .ThenByDescending(entry => _usage.TryGetValue(entry.Action.Id, out var sequence) ? sequence : 0UL)
                .ThenBy(entry => entry.Index)
                .Select(entry => entry.Action)
                .ToList();
        }
    }

    /// <summary>Add or replace an action by id. Every accepted change is saved immediately.</summary>
    public void Save(UserAction action)
    {
        ArgumentNullException.ThrowIfNull(action);
        lock (_gate)
        {
            EnsureWritable();
            var candidate = Normalize(action);
            Validate(candidate);

            var index = _items.FindIndex(existing => existing.Id == candidate.Id);
            if (index < 0)
            {
                if (_items.Count >= MaxActions)
                {
                    throw new InvalidOperationException(TooManyActionsMessage);
                }

                RejectConflicts(candidate, ignoredIndex: -1);
                var updated = new List<UserAction>(_items.Count + 1);
                updated.AddRange(_items);
                updated.Add(candidate);
                PersistLocked(updated, _usage);
                return;
            }

            RejectConflicts(candidate, index);
            var next = _items.ToList();
            next[index] = candidate;
            PersistLocked(next, _usage);
        }
    }

    public void Remove(Guid id)
    {
        lock (_gate)
        {
            EnsureWritable();
            var index = _items.FindIndex(action => action.Id == id);
            if (index < 0)
            {
                throw new KeyNotFoundException(ActionNotFoundMessage);
            }

            var updated = _items.ToList();
            updated.RemoveAt(index);
            var updatedUsage = new Dictionary<Guid, ulong>(_usage);
            updatedUsage.Remove(id);
            PersistLocked(updated, updatedUsage);
        }
    }

    /// <summary>Move an existing action to the front of the recent-use ordering.</summary>
    public void MarkUsed(Guid id)
    {
        lock (_gate)
        {
            if (_readOnly || _items.All(action => action.Id != id))
            {
                return;
            }

            ulong previousSequence = 0;
            foreach (var value in _usage.Values)
            {
                if (value > previousSequence)
                {
                    previousSequence = value;
                }
            }

            if (previousSequence == ulong.MaxValue)
            {
                return;
            }

            var updatedUsage = new Dictionary<Guid, ulong>(_usage)
            {
                [id] = previousSequence + 1
            };
            PersistLocked(_items, updatedUsage);
        }
    }

    /// <summary>
    /// Import a macOS-compatible portable archive. The whole import is
    /// validated before anything is changed or written.
    /// </summary>
    public int Import(string json)
    {
        ArgumentNullException.ThrowIfNull(json);
        lock (_gate)
        {
            EnsureWritable();
            if (Encoding.UTF8.GetByteCount(json) > MaxImportBytes)
            {
                throw new ArgumentException(ImportTooLargeMessage, nameof(json));
            }

            var payload = json.Length > 0 && json[0] == '\uFEFF' ? json[1..] : json;
            var incoming = ParsePortable(payload);
            if (_items.Count + incoming.Count > MaxActions)
            {
                throw new InvalidOperationException(TooManyActionsMessage);
            }

            var incomingIds = new HashSet<Guid>();
            foreach (var item in incoming)
            {
                if (!incomingIds.Add(item.Id))
                {
                    throw new InvalidDataException(DuplicateIdMessage);
                }

                Validate(new UserAction
                {
                    Id = item.Id,
                    Name = item.Name,
                    Instruction = item.Instruction,
                    Enabled = false,
                    Pinned = item.IsPinned,
                    AllowReplace = item.AllowsReplacement
                });
            }

            if (incoming.Count == 0)
            {
                return 0;
            }

            var takenNames = new HashSet<string>(
                _items.Select(action => NameKey(action.Name)),
                StringComparer.Ordinal);
            var additions = new List<UserAction>(incoming.Count);
            foreach (var item in incoming)
            {
                var imported = new UserAction
                {
                    Name = AvailableImportedName(item.Name, takenNames),
                    Instruction = item.Instruction,
                    Enabled = false,
                    Pinned = item.IsPinned,
                    AllowReplace = item.AllowsReplacement
                };
                Validate(imported);
                additions.Add(imported);
            }

            var updated = new List<UserAction>(_items.Count + additions.Count);
            updated.AddRange(_items);
            updated.AddRange(additions);
            PersistLocked(updated, _usage);
            return additions.Count;
        }
    }

    /// <summary>Export the portable macOS archive (no shortcuts or local usage).</summary>
    public string Export()
    {
        lock (_gate)
        {
            EnsureWritable();
            var archive = new PortableArchiveDto
            {
                Version = SchemaVersion,
                Actions = _items.Select(action => new PortableActionDto
                {
                    Id = action.Id,
                    Name = action.Name,
                    Instruction = action.Instruction,
                    IsEnabled = action.Enabled,
                    IsPinned = action.Pinned,
                    AllowsReplacement = action.AllowReplace
                }).ToList()
            };

            try
            {
                return KoKJson.Serialize(archive);
            }
            catch (Exception error)
            {
                throw new InvalidOperationException(ExportFailedMessage, error);
            }
        }
    }

    private static IEnumerable<UserAction> CreateDefaultActions() =>
        Templates.Take(DefaultActionCount);

    private void Load()
    {
        lock (_gate)
        {
            _items.Clear();
            _usage.Clear();
            _readOnly = false;

            if (!File.Exists(_filePath))
            {
                _items.AddRange(CreateDefaultActions());
                return;
            }

            try
            {
                var json = File.ReadAllText(_filePath, StrictUtf8);
                using var document = JsonDocument.Parse(json);
                var root = document.RootElement;
                if (root.ValueKind != JsonValueKind.Object)
                {
                    throw InvalidImport();
                }

                var version = ReadVersion(root);
                if (version != SchemaVersion)
                {
                    throw new NotSupportedException(
                        $"不支持的数据版本（{version}），当前仅支持版本 1。");
                }

                var actionsElement = RequireActionsArray(root);
                if (actionsElement.GetArrayLength() > MaxActions)
                {
                    throw new InvalidOperationException(TooManyActionsMessage);
                }

                var parsed = ParseActionsArray(actionsElement, readShortcut: true);
                var actions = new List<UserAction>(parsed.Count);
                var ids = new HashSet<Guid>();
                var names = new HashSet<string>(StringComparer.Ordinal);
                var gestures = new HashSet<HotkeyGesture>();
                foreach (var item in parsed)
                {
                    var action = new UserAction
                    {
                        Id = item.Id,
                        Name = item.Name,
                        Instruction = item.Instruction,
                        Shortcut = NormalizeShortcut(item.Shortcut),
                        Enabled = item.IsEnabled,
                        Pinned = item.IsPinned,
                        AllowReplace = item.AllowsReplacement
                    };
                    Validate(action);
                    if (!ids.Add(action.Id))
                    {
                        throw new InvalidDataException(DuplicateIdMessage);
                    }

                    if (!names.Add(NameKey(action.Name)))
                    {
                        throw new InvalidOperationException(
                            $"已存在同名动作「{action.Name}」，请使用其他名称。");
                    }

                    if (action.Shortcut.Length > 0)
                    {
                        var gesture = ParseGesture(action.Shortcut)
                            ?? throw new ArgumentException(InvalidShortcutMessage, nameof(action));
                        if (!gestures.Add(gesture))
                        {
                            throw new InvalidOperationException(
                                $"快捷键「{action.Shortcut}」已被占用，请更换组合。");
                        }
                    }

                    actions.Add(action);
                }

                var usage = ReadUsage(root, ids);
                _items.AddRange(actions);
                foreach (var pair in usage)
                {
                    _usage[pair.Key] = pair.Value;
                }
            }
            catch (Exception)
            {
                // Preserve a damaged or unsupported local file. It is never
                // overwritten automatically in this session.
                _items.Clear();
                _usage.Clear();
                _readOnly = true;
            }
        }
    }

    private void EnsureWritable()
    {
        if (_readOnly)
        {
            throw new InvalidOperationException(ReadOnlyMessage);
        }
    }

    private void RejectConflicts(UserAction candidate, int ignoredIndex)
    {
        var candidateNameKey = NameKey(candidate.Name);
        var candidateGesture = candidate.Shortcut.Length > 0
            ? ParseGesture(candidate.Shortcut)
            : null;
        for (var index = 0; index < _items.Count; index++)
        {
            if (index == ignoredIndex)
            {
                continue;
            }

            var existing = _items[index];
            if (string.Equals(NameKey(existing.Name), candidateNameKey, StringComparison.Ordinal))
            {
                throw new InvalidOperationException(
                    $"已存在同名动作「{candidate.Name}」，请使用其他名称。");
            }

            if (candidateGesture is null || existing.Shortcut.Length == 0)
            {
                continue;
            }

            var existingGesture = ParseGesture(existing.Shortcut);
            if (existingGesture is not null && existingGesture == candidateGesture)
            {
                throw new InvalidOperationException(
                    $"快捷键「{candidate.Shortcut}」已被占用，请更换组合。");
            }
        }
    }

    private void PersistLocked(List<UserAction> items, Dictionary<Guid, ulong> usage)
    {
        EnsureWritable();
        var itemSnapshot = items.ToList();
        var usageSnapshot = new Dictionary<Guid, ulong>(usage);
        var archive = new LocalArchiveDto
        {
            Version = SchemaVersion,
            Actions = itemSnapshot.Select(action => new LocalActionDto
            {
                Id = action.Id,
                Name = action.Name,
                Instruction = action.Instruction,
                Shortcut = action.Shortcut,
                IsEnabled = action.Enabled,
                IsPinned = action.Pinned,
                AllowsReplacement = action.AllowReplace
            }).ToList(),
            Usage = usageSnapshot
                .OrderBy(pair => pair.Value)
                .Select(pair => new LocalUsageDto
                {
                    ActionId = pair.Key,
                    Sequence = pair.Value
                })
                .ToList()
        };
        var json = KoKJson.Serialize(archive);
        var directory = Path.GetDirectoryName(_filePath);
        if (!string.IsNullOrEmpty(directory))
        {
            Directory.CreateDirectory(directory);
        }

        var temporaryPath = _filePath + ".tmp";
        try
        {
            File.WriteAllText(temporaryPath, json, Utf8NoBom);
            File.Move(temporaryPath, _filePath, overwrite: true);
        }
        catch
        {
            try
            {
                File.Delete(temporaryPath);
            }
            catch
            {
                // Best effort: the original file is still intact.
            }

            throw;
        }

        _items.Clear();
        _items.AddRange(itemSnapshot);
        _usage.Clear();
        foreach (var pair in usageSnapshot)
        {
            _usage[pair.Key] = pair.Value;
        }
    }

    private static UserAction Normalize(UserAction action) => action with
    {
        Name = action.Name ?? string.Empty,
        Instruction = action.Instruction ?? string.Empty,
        Shortcut = NormalizeShortcut(action.Shortcut)
    };

    private static string NormalizeShortcut(string? shortcut) =>
        string.IsNullOrWhiteSpace(shortcut) ? string.Empty : shortcut;

    private static void Validate(UserAction action)
    {
        if (string.IsNullOrWhiteSpace(action.Name))
        {
            throw new ArgumentException(EmptyNameMessage, nameof(action));
        }

        if (TextLength(action.Name) > MaxNameLength
            || Encoding.UTF8.GetByteCount(action.Name) > MaxNameBytes)
        {
            throw new ArgumentException(NameTooLongMessage, nameof(action));
        }

        if (string.IsNullOrWhiteSpace(action.Instruction))
        {
            throw new ArgumentException(EmptyInstructionMessage, nameof(action));
        }

        if (TextLength(action.Instruction) > MaxInstructionLength
            || Encoding.UTF8.GetByteCount(action.Instruction) > MaxInstructionBytes)
        {
            throw new ArgumentException(InstructionTooLongMessage, nameof(action));
        }

        if (!string.IsNullOrEmpty(action.Shortcut)
            && !HotkeyGesture.TryParse(action.Shortcut, out _))
        {
            throw new ArgumentException(InvalidShortcutMessage, nameof(action));
        }
    }

    private static HotkeyGesture? ParseGesture(string shortcut) =>
        HotkeyGesture.TryParse(shortcut, out var gesture) ? gesture : null;

    private static string NameKey(string name) =>
        name.Trim().Normalize(NormalizationForm.FormKC).ToLowerInvariant();

    private static string AvailableImportedName(string requested, HashSet<string> taken)
    {
        if (taken.Add(NameKey(requested)))
        {
            return requested;
        }

        var baseName = requested.Trim();
        var number = 2;
        while (true)
        {
            var suffix = $"（{number}）";
            var prefix = PrefixTextElements(
                baseName,
                Math.Max(0, MaxNameLength - TextLength(suffix)));
            var candidate = prefix + suffix;
            if (taken.Add(NameKey(candidate)))
            {
                return candidate;
            }

            number++;
        }
    }

    private static int TextLength(string text) =>
        StringInfo.ParseCombiningCharacters(text).Length;

    private static string PrefixTextElements(string text, int maxElements)
    {
        if (maxElements <= 0)
        {
            return string.Empty;
        }

        var starts = StringInfo.ParseCombiningCharacters(text);
        return starts.Length <= maxElements ? text : text[..starts[maxElements]];
    }

    private static List<string> SearchTokens(string? query)
    {
        var tokens = new List<string>();
        var seen = new HashSet<string>(StringComparer.Ordinal);
        foreach (var token in NormalizeSearch(query ?? string.Empty)
                     .Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries))
        {
            if (seen.Add(token))
            {
                tokens.Add(token);
            }
        }

        return tokens;
    }

    private static bool MatchesSearch(List<string> tokens, string name)
    {
        if (tokens.Count == 0)
        {
            return true;
        }

        var searchable = NormalizeSearch(name);
        foreach (var token in tokens)
        {
            if (!searchable.Contains(token, StringComparison.Ordinal))
            {
                return false;
            }
        }

        return true;
    }

    private static string NormalizeSearch(string text)
    {
        var decomposed = text
            .Normalize(NormalizationForm.FormKC)
            .Normalize(NormalizationForm.FormD);
        var builder = new StringBuilder(decomposed.Length);
        foreach (var character in decomposed)
        {
            var category = CharUnicodeInfo.GetUnicodeCategory(character);
            if (category is UnicodeCategory.NonSpacingMark
                or UnicodeCategory.SpacingCombiningMark
                or UnicodeCategory.EnclosingMark)
            {
                continue;
            }

            builder.Append(character);
        }

        return builder
            .ToString()
            .Normalize(NormalizationForm.FormKC)
            .ToLowerInvariant();
    }

    private static List<ParsedAction> ParsePortable(string json)
    {
        JsonDocument document;
        try
        {
            document = JsonDocument.Parse(json);
        }
        catch (JsonException error)
        {
            throw new JsonException(InvalidImportMessage, error);
        }

        using (document)
        {
            var root = document.RootElement;
            if (root.ValueKind != JsonValueKind.Object)
            {
                throw InvalidImport();
            }

            var version = ReadVersion(root);
            if (version != SchemaVersion)
            {
                throw new NotSupportedException(
                    $"不支持的数据版本（{version}），当前仅支持版本 1。");
            }

            var actionsElement = RequireActionsArray(root);
            if (actionsElement.GetArrayLength() > MaxActions)
            {
                throw new InvalidOperationException(ImportTooManyMessage);
            }

            return ParseActionsArray(actionsElement, readShortcut: false);
        }
    }

    private static List<ParsedAction> ParseActionsArray(JsonElement actions, bool readShortcut)
    {
        var result = new List<ParsedAction>();
        foreach (var item in actions.EnumerateArray())
        {
            if (item.ValueKind != JsonValueKind.Object)
            {
                throw InvalidImport();
            }

            if (!TryGetObjectProperty(item, "id", out var idElement)
                || idElement.ValueKind != JsonValueKind.String
                || !Guid.TryParse(idElement.GetString(), out var id))
            {
                throw InvalidImport();
            }

            var name = ReadRequiredString(item, "name");
            var instruction = ReadRequiredString(item, "instruction");
            var isEnabled = ReadRequiredBool(item, "isEnabled", "enabled");
            var isPinned = ReadRequiredBool(item, "isPinned", "pinned");
            var allowsReplacement = ReadRequiredBool(
                item,
                "allowsReplacement",
                "allowReplace");

            var shortcut = string.Empty;
            if (readShortcut
                && TryGetObjectProperty(item, "shortcut", out var shortcutElement)
                && shortcutElement.ValueKind != JsonValueKind.Null)
            {
                if (shortcutElement.ValueKind != JsonValueKind.String)
                {
                    throw InvalidImport();
                }

                shortcut = shortcutElement.GetString() ?? string.Empty;
            }

            result.Add(new ParsedAction(
                id,
                name,
                instruction,
                shortcut,
                isEnabled,
                isPinned,
                allowsReplacement));
        }

        return result;
    }

    private static int ReadVersion(JsonElement root)
    {
        if (!TryGetObjectProperty(root, "version", out var versionElement)
            || versionElement.ValueKind != JsonValueKind.Number
            || !versionElement.TryGetInt32(out var version))
        {
            throw InvalidImport();
        }

        return version;
    }

    private static JsonElement RequireActionsArray(JsonElement root)
    {
        if (!TryGetObjectProperty(root, "actions", out var actionsElement)
            || actionsElement.ValueKind != JsonValueKind.Array)
        {
            throw InvalidImport();
        }

        return actionsElement;
    }

    private static bool TryGetObjectProperty(
        JsonElement element,
        string name,
        out JsonElement value)
    {
        if (element.TryGetProperty(name, out value))
        {
            return true;
        }

        foreach (var property in element.EnumerateObject())
        {
            if (string.Equals(property.Name, name, StringComparison.OrdinalIgnoreCase))
            {
                value = property.Value;
                return true;
            }
        }

        value = default;
        return false;
    }

    private static string ReadRequiredString(JsonElement element, string name)
    {
        if (!TryGetObjectProperty(element, name, out var value)
            || value.ValueKind != JsonValueKind.String)
        {
            throw InvalidImport();
        }

        return value.GetString() ?? string.Empty;
    }

    private static bool ReadRequiredBool(JsonElement element, params string[] names)
    {
        foreach (var name in names)
        {
            if (!TryGetObjectProperty(element, name, out var value))
            {
                continue;
            }

            if (value.ValueKind == JsonValueKind.True)
            {
                return true;
            }

            if (value.ValueKind == JsonValueKind.False)
            {
                return false;
            }

            throw InvalidImport();
        }

        throw InvalidImport();
    }

    private static JsonException InvalidImport() => new(InvalidImportMessage);

    private static Dictionary<Guid, ulong> ReadUsage(
        JsonElement root,
        HashSet<Guid> knownIds)
    {
        var usage = new Dictionary<Guid, ulong>();
        if (!TryGetObjectProperty(root, "usage", out var usageElement)
            || usageElement.ValueKind == JsonValueKind.Null)
        {
            return usage;
        }

        if (usageElement.ValueKind != JsonValueKind.Array)
        {
            throw InvalidImport();
        }

        var sequences = new HashSet<ulong>();
        foreach (var record in usageElement.EnumerateArray())
        {
            if (record.ValueKind != JsonValueKind.Object
                || !TryGetObjectProperty(record, "actionID", out var actionElement)
                || actionElement.ValueKind != JsonValueKind.String
                || !Guid.TryParse(actionElement.GetString(), out var actionId)
                || !TryGetObjectProperty(record, "sequence", out var sequenceElement)
                || sequenceElement.ValueKind != JsonValueKind.Number
                || !sequenceElement.TryGetUInt64(out var sequence)
                || sequence == 0)
            {
                throw InvalidImport();
            }

            if (!knownIds.Contains(actionId)
                || usage.ContainsKey(actionId)
                || !sequences.Add(sequence))
            {
                throw new InvalidDataException(CorruptDataMessage);
            }

            usage[actionId] = sequence;
        }

        return usage;
    }

    private sealed record ParsedAction(
        Guid Id,
        string Name,
        string Instruction,
        string Shortcut,
        bool IsEnabled,
        bool IsPinned,
        bool AllowsReplacement);

    private sealed class PortableArchiveDto
    {
        [JsonPropertyName("version")]
        public int Version { get; set; }

        [JsonPropertyName("actions")]
        public List<PortableActionDto> Actions { get; set; } = [];
    }

    private sealed class PortableActionDto
    {
        [JsonPropertyName("id")]
        public Guid Id { get; set; }

        [JsonPropertyName("name")]
        public string Name { get; set; } = string.Empty;

        [JsonPropertyName("instruction")]
        public string Instruction { get; set; } = string.Empty;

        [JsonPropertyName("isEnabled")]
        public bool IsEnabled { get; set; }

        [JsonPropertyName("isPinned")]
        public bool IsPinned { get; set; }

        [JsonPropertyName("allowsReplacement")]
        public bool AllowsReplacement { get; set; }
    }

    private sealed class LocalArchiveDto
    {
        [JsonPropertyName("version")]
        public int Version { get; set; }

        [JsonPropertyName("actions")]
        public List<LocalActionDto> Actions { get; set; } = [];

        [JsonPropertyName("usage")]
        public List<LocalUsageDto> Usage { get; set; } = [];
    }

    private sealed class LocalActionDto
    {
        [JsonPropertyName("id")]
        public Guid Id { get; set; }

        [JsonPropertyName("name")]
        public string Name { get; set; } = string.Empty;

        [JsonPropertyName("instruction")]
        public string Instruction { get; set; } = string.Empty;

        [JsonPropertyName("shortcut")]
        public string Shortcut { get; set; } = string.Empty;

        [JsonPropertyName("isEnabled")]
        public bool IsEnabled { get; set; }

        [JsonPropertyName("isPinned")]
        public bool IsPinned { get; set; }

        [JsonPropertyName("allowsReplacement")]
        public bool AllowsReplacement { get; set; }
    }

    private sealed class LocalUsageDto
    {
        [JsonPropertyName("actionID")]
        public Guid ActionId { get; set; }

        [JsonPropertyName("sequence")]
        public ulong Sequence { get; set; }
    }
}
