using System.Text.Json;
using System.Text.Json.Nodes;
using KoK.Windows.Core;

namespace KoK.Windows.Core.Tests;

public sealed class UserActionsTests : IDisposable
{
    private readonly string _directory =
        Path.Combine(Path.GetTempPath(), "kok-win-actions-tests-" + Guid.NewGuid().ToString("N"));

    public void Dispose()
    {
        try
        {
            if (Directory.Exists(_directory))
            {
                Directory.Delete(_directory, recursive: true);
            }
        }
        catch
        {
            // best effort
        }
    }

    private string StorePath => Path.Combine(_directory, "actions.json");

    private UserActionStore NewStore(string? path = null) => new(path ?? StorePath);

    private UserActionStore NewEmptyStore(string? path = null)
    {
        var store = NewStore(path);
        foreach (var action in store.Items.ToList())
        {
            store.Remove(action.Id);
        }

        return store;
    }

    private static Dictionary<string, object?> PortableAction(
        string name,
        Guid? id = null,
        string instruction = "请处理这段合成内容。",
        bool isEnabled = true,
        bool isPinned = false,
        bool allowsReplacement = false)
    {
        return new Dictionary<string, object?>
        {
            ["id"] = (id ?? Guid.NewGuid()).ToString(),
            ["name"] = name,
            ["instruction"] = instruction,
            ["isEnabled"] = isEnabled,
            ["isPinned"] = isPinned,
            ["allowsReplacement"] = allowsReplacement
        };
    }

    private static string ImportJson(
        IEnumerable<Dictionary<string, object?>> actions,
        int version = 1)
    {
        return JsonSerializer.Serialize(new Dictionary<string, object?>
        {
            ["version"] = version,
            ["actions"] = actions.ToArray()
        });
    }

    private static string ImportJsonForCount(int count) =>
        ImportJson(Enumerable.Range(0, count).Select(index => PortableAction($"批量动作 {index}")));

    private static void AssertFileUnchanged(string path, byte[]? expected)
    {
        if (expected is null)
        {
            Assert.False(File.Exists(path));
            return;
        }

        Assert.Equal(expected, File.ReadAllBytes(path));
    }

    [Fact]
    public void Templates_ExposeFourteenUniqueValidActions()
    {
        var templates = UserActionStore.Templates;

        Assert.Equal(
            new[]
            {
                "润色表达", "简短一点", "帮我回复", "解释一下", "提取重点",
                "列出行动项", "换个说法", "检查语气", "整理成清单", "写个开头",
                "去 AI 味", "检查错别字", "读懂报错", "写成英文邮件"
            },
            templates.Select(action => action.Name).ToArray());
        Assert.Equal(14, templates.Select(action => action.Id).Distinct().Count());
        Assert.All(templates, action =>
        {
            Assert.True(action.Enabled);
            Assert.False(action.Pinned);
            Assert.Equal(string.Empty, action.Shortcut);
            Assert.False(string.IsNullOrWhiteSpace(action.Instruction));
        });
        Assert.Equal(
            new[] { "去 AI 味", "检查错别字" },
            templates.Where(action => action.AllowReplace).Select(action => action.Name).ToArray());

        var nextAccess = UserActionStore.Templates;
        Assert.Empty(templates.Select(action => action.Id).Intersect(nextAccess.Select(action => action.Id)));
    }

    [Fact]
    public void FreshStore_SeedsFiveDefaultsWithoutWritingTheFile()
    {
        var store = NewStore();

        Assert.Equal(
            new[] { "润色表达", "简短一点", "帮我回复", "解释一下", "提取重点" },
            store.Items.Select(action => action.Name).ToArray());
        Assert.All(store.Items, action =>
        {
            Assert.True(action.Enabled);
            Assert.False(action.Pinned);
            Assert.False(action.AllowReplace);
            Assert.Equal(string.Empty, action.Shortcut);
            Assert.NotEqual(Guid.Empty, action.Id);
        });
        Assert.Equal(5, store.Search(string.Empty).Count());
        Assert.False(File.Exists(StorePath));
    }

    [Fact]
    public void Save_AddsUpdatesAndPersistsWhileKeepingOrder()
    {
        var store = NewEmptyStore();
        var first = new UserAction
        {
            Name = "日报草稿",
            Instruction = "整理今天的进展",
            Shortcut = "Ctrl+Alt+J"
        };
        var second = new UserAction { Name = "另一条", Instruction = "内容" };

        store.Save(first);
        Assert.Equal(first, Assert.Single(store.Items));
        store.Save(second);

        var updated = first with
        {
            Name = "日报成稿",
            Instruction = "整理并检查今天的进展",
            Shortcut = "Ctrl+Alt+K",
            Enabled = false,
            Pinned = true,
            AllowReplace = true
        };
        store.Save(updated);

        Assert.Equal(new[] { first.Id, second.Id }, store.Items.Select(action => action.Id).ToArray());
        Assert.Equal(updated, store.Items[0]);
        Assert.True(File.Exists(StorePath));

        var reloaded = NewStore();
        Assert.Equal(store.Items.ToArray(), reloaded.Items.ToArray());
        Assert.Equal(updated, reloaded.Items[0]);
    }

    [Fact]
    public void Remove_PersistsAndKeepsAnEmptyStoreEmpty()
    {
        var store = NewEmptyStore();
        var first = new UserAction { Name = "第一条", Instruction = "内容" };
        var second = new UserAction { Name = "第二条", Instruction = "内容" };
        store.Save(first);
        store.Save(second);

        store.Remove(first.Id);

        Assert.Equal(new[] { second.Id }, store.Items.Select(action => action.Id).ToArray());
        Assert.Equal(store.Items.ToArray(), NewStore().Items.ToArray());
        var missing = Assert.Throws<KeyNotFoundException>(() => store.Remove(first.Id));
        Assert.Contains("找不到", missing.Message);

        store.Remove(second.Id);

        Assert.Empty(store.Items);
        Assert.Empty(NewStore().Items);
        Assert.True(File.Exists(StorePath));
    }

    [Fact]
    public void Save_RejectsInvalidActionsWithoutChangingItemsOrFile()
    {
        var store = NewEmptyStore();
        var baselineAction = new UserAction
        {
            Name = "基线",
            Instruction = "内容",
            Shortcut = "Ctrl+Alt+B"
        };
        store.Save(baselineAction);
        var baselineItems = store.Items.ToArray();
        var baselineBytes = File.ReadAllBytes(StorePath);

        var invalid = new[]
        {
            new UserAction { Name = " \t\n", Instruction = "内容" },
            new UserAction { Name = new string('名', 33), Instruction = "内容" },
            new UserAction { Name = "空指令", Instruction = " \t\n" },
            new UserAction { Name = "超长指令", Instruction = new string('文', 4001) },
            new UserAction { Name = "坏快捷键", Instruction = "内容", Shortcut = "A" },
            new UserAction { Name = "坏快捷键", Instruction = "内容", Shortcut = "Ctrl+" }
        };

        foreach (var action in invalid)
        {
            Assert.Throws<ArgumentException>(() => store.Save(action));
            Assert.Equal(baselineItems, store.Items.ToArray());
            Assert.Equal(baselineBytes, File.ReadAllBytes(StorePath));
        }

        var boundary = new UserAction
        {
            Name = new string('名', 32),
            Instruction = new string('文', 4000),
            Shortcut = "Ctrl+Alt+Shift+F12"
        };
        store.Save(boundary);

        Assert.Contains(store.Items, action => action.Id == boundary.Id);
        Assert.NotEqual(baselineBytes, File.ReadAllBytes(StorePath));
    }

    [Fact]
    public void Save_RejectsDuplicateNamesAndShortcutsIncludingWidthAndCaseFolding()
    {
        var store = NewEmptyStore();
        var first = new UserAction
        {
            Name = "同义改写",
            Instruction = "一",
            Shortcut = "Ctrl+Alt+A"
        };
        var plan = new UserAction
        {
            Name = "Plan Review",
            Instruction = "二",
            Shortcut = "Ctrl+Alt+P"
        };
        store.Save(first);
        store.Save(plan);
        var baselineItems = store.Items.ToArray();
        var baselineBytes = File.ReadAllBytes(StorePath);

        Assert.Throws<InvalidOperationException>(() => store.Save(new UserAction
        {
            Name = " 同义改写 ",
            Instruction = "三",
            Shortcut = "Ctrl+Alt+B"
        }));
        Assert.Throws<InvalidOperationException>(() => store.Save(new UserAction
        {
            Name = "ｐｌａｎ　ｒｅｖｉｅｗ",
            Instruction = "三",
            Shortcut = "Ctrl+Alt+W"
        }));
        Assert.Throws<InvalidOperationException>(() => store.Save(new UserAction
        {
            Name = "不同名",
            Instruction = "三",
            Shortcut = "Ctrl+Alt+A"
        }));
        Assert.Throws<InvalidOperationException>(() => store.Save(new UserAction
        {
            Name = "不同名二",
            Instruction = "三",
            Shortcut = "alt+ctrl+a"
        }));
        Assert.Throws<InvalidOperationException>(() => store.Save(new UserAction
        {
            Name = "停用但保留键",
            Instruction = "三",
            Shortcut = "Ctrl+Alt+A",
            Enabled = false
        }));
        Assert.Equal(baselineItems, store.Items.ToArray());
        Assert.Equal(baselineBytes, File.ReadAllBytes(StorePath));

        var selfUpdate = first with { Instruction = "已更新", Pinned = true };
        store.Save(selfUpdate);
        Assert.Equal(selfUpdate, store.Items.Single(action => action.Id == first.Id));

        Assert.Throws<InvalidOperationException>(
            () => store.Save(plan with { Shortcut = "Ctrl+Alt+A" }));
        Assert.Equal(plan, store.Items.Single(action => action.Id == plan.Id));
    }

    [Fact]
    public void Save_EnforcesTwoHundredLimitButAllowsUpdatesAtLimit()
    {
        var store = NewEmptyStore();
        Assert.Equal(200, store.Import(ImportJsonForCount(200)));
        var baseline = store.Items.ToArray();
        var baselineBytes = File.ReadAllBytes(StorePath);

        Assert.Throws<InvalidOperationException>(
            () => store.Save(new UserAction { Name = "第 201 条", Instruction = "内容" }));
        Assert.Equal(baseline, store.Items.ToArray());
        Assert.Equal(baselineBytes, File.ReadAllBytes(StorePath));

        var updated = baseline[0] with { Instruction = "更新后的内容" };
        store.Save(updated);

        Assert.Equal(200, store.Items.Count);
        Assert.Equal(updated, store.Items[0]);
        Assert.Equal(store.Items.ToArray(), NewStore().Items.ToArray());
    }

    [Fact]
    public void Search_FiltersDisabledAndOrdersPinnedThenRecentThenOriginal()
    {
        var store = NewEmptyStore();
        var pinnedOld = new UserAction
        {
            Name = "排序 置顶旧",
            Instruction = "唯一指令甲",
            Pinned = true
        };
        var plainFirst = new UserAction { Name = "排序 普通先", Instruction = "内容" };
        var recent = new UserAction { Name = "排序 最近", Instruction = "内容" };
        var pinnedNew = new UserAction { Name = "排序 置顶新", Instruction = "内容", Pinned = true };
        var disabled = new UserAction
        {
            Name = "排序 停用",
            Instruction = "内容",
            Enabled = false,
            Pinned = true
        };
        var plainLast = new UserAction { Name = "排序 普通后", Instruction = "内容" };

        foreach (var action in new[] { pinnedOld, plainFirst, recent, pinnedNew, disabled, plainLast })
        {
            store.Save(action);
        }

        var beforeUnknownUse = File.ReadAllBytes(StorePath);
        store.MarkUsed(Guid.NewGuid());
        Assert.Equal(beforeUnknownUse, File.ReadAllBytes(StorePath));

        store.MarkUsed(plainFirst.Id);
        store.MarkUsed(pinnedNew.Id);
        store.MarkUsed(recent.Id);
        store.MarkUsed(disabled.Id);

        var expected = new[]
        {
            pinnedNew.Id, pinnedOld.Id, recent.Id, plainFirst.Id, plainLast.Id
        };
        Assert.Equal(expected, store.Search("排序").Select(action => action.Id).ToArray());
        Assert.Equal(expected, store.Search(string.Empty).Select(action => action.Id).ToArray());
        Assert.Equal(
            new[] { recent.Id },
            store.Search("最近 排序").Select(action => action.Id).ToArray());
        Assert.Empty(store.Search("唯一指令甲"));
        Assert.Equal(expected, NewStore().Search("排序").Select(action => action.Id).ToArray());
    }

    [Fact]
    public void Search_MatchesCaseWidthDiacriticAndTokensOnNameOnly()
    {
        var store = NewEmptyStore();
        var english = new UserAction
        {
            Name = "Plan Review",
            Instruction = "instruction keyword"
        };
        var chinese = new UserAction
        {
            Name = "计划复盘",
            Instruction = "plan review"
        };
        var accented = new UserAction { Name = "Café Notes", Instruction = "内容" };
        store.Save(english);
        store.Save(chinese);
        store.Save(accented);

        Assert.Equal(
            new[] { english.Id },
            store.Search("review plan").Select(action => action.Id).ToArray());
        Assert.Equal(
            new[] { english.Id },
            store.Search("ｐｌａｎ　ｒｅｖｉｅｗ").Select(action => action.Id).ToArray());
        Assert.Equal(
            new[] { chinese.Id },
            store.Search("复盘　计划").Select(action => action.Id).ToArray());
        Assert.Empty(store.Search("instruction keyword"));
        Assert.Equal(
            new[] { accented.Id },
            store.Search("cafe").Select(action => action.Id).ToArray());
        Assert.Empty(store.Search("cafe notes extra"));
    }

    [Fact]
    public void Export_UsesMacPortableShapeAndLeavesOutShortcutsAndUsage()
    {
        var store = NewEmptyStore();
        var source = new UserAction
        {
            Name = "导出动作",
            Instruction = "导出内容",
            Shortcut = "Ctrl+Alt+A",
            Pinned = true,
            AllowReplace = true
        };
        store.Save(source);
        store.MarkUsed(source.Id);

        var json = store.Export();
        using var document = JsonDocument.Parse(json);
        var root = document.RootElement;

        Assert.Equal(JsonValueKind.Object, root.ValueKind);
        Assert.Equal(2, root.EnumerateObject().Count());
        Assert.True(root.TryGetProperty("version", out var versionElement));
        Assert.Equal(1, versionElement.GetInt32());
        Assert.True(root.TryGetProperty("actions", out var actionsElement));
        Assert.Equal(JsonValueKind.Array, actionsElement.ValueKind);
        Assert.Equal(1, actionsElement.GetArrayLength());

        var item = actionsElement[0];
        Assert.Equal(6, item.EnumerateObject().Count());
        foreach (var name in new[]
                 {
                     "id", "name", "instruction", "isEnabled", "isPinned", "allowsReplacement"
                 })
        {
            Assert.True(item.TryGetProperty(name, out _), name);
        }

        Assert.Equal(source.Id, item.GetProperty("id").GetGuid());
        Assert.Equal("导出动作", item.GetProperty("name").GetString());
        Assert.Equal("导出内容", item.GetProperty("instruction").GetString());
        Assert.True(item.GetProperty("isEnabled").GetBoolean());
        Assert.True(item.GetProperty("isPinned").GetBoolean());
        Assert.True(item.GetProperty("allowsReplacement").GetBoolean());
        Assert.False(item.TryGetProperty("shortcut", out _));
        Assert.False(item.TryGetProperty("usage", out _));
        Assert.False(root.TryGetProperty("paletteShortcut", out _));
        Assert.False(root.TryGetProperty("usage", out _));
        Assert.Contains("导出动作", json);
        Assert.DoesNotContain("Ctrl+Alt+A", json);
    }

    [Fact]
    public void Import_AcceptsMacStarterJsonAndAppendsDisabledShortcutFreeCopies()
    {
        var payload = """
            {
              "version": 1,
              "actions": [
                {
                  "id": "03ce9dbb-d1f7-4027-8f6a-b6d94937e86c",
                  "name": "会议变待办",
                  "instruction": "请把下面这段会议记录或转写整理成待办。只依据我提供的原文，不补造未说过的结论、负责人或时间；原文没写明的，负责人和截止时间都标为【待确认】。按以下结构输出：① 会议结论：只列已经明确达成的事项；② 待办清单：用表格列出「事项｜负责人｜截止时间｜原文依据（短引用）」，每条事项写成可执行的动词短语；③ 待确认：列出有分歧、未定或信息不足的地方。把决定和待议事项分开，不要替我创建任务、写日历或通知任何人，只输出整理结果。",
                  "isEnabled": true,
                  "shortcut": "Ctrl+Alt+Z",
                  "isPinned": false,
                  "allowsReplacement": false,
                  "usage": [{"sequence": 99}]
                },
                {
                  "id": "d83f9cd7-17f1-468c-bfe2-4bee14b8249b",
                  "name": "反馈变工单",
                  "instruction": "请把下面这段客户反馈整理成一张工单草稿。只依据我提供的反馈内容，不编造客户身份、订单号、版本号、复现步骤或影响范围；原文没有的信息写【原文未说明】。按以下结构输出：① 标题：一句话概括问题；② 问题摘要：2～3 句；③ 复现步骤：按原文顺序编号，缺失就写【原文未说明】；④ 预期结果与实际结果：分开写；⑤ 影响范围与严重程度建议：附上判断理由，并标明是建议；⑥ 待确认信息：列出跟进前需要向客户核实的问题。不要访问任何系统，不要创建、回复或更新工单，只输出草稿。",
                  "isEnabled": false,
                  "isPinned": true,
                  "allowsReplacement": true
                }
              ],
              "paletteShortcut": {"key": "ignored"},
              "usage": [{"actionID": "ignored", "sequence": 1}]
            }
            """;

        var store = NewStore();
        var before = store.Items.ToArray();

        var count = store.Import(payload);

        Assert.Equal(2, count);
        Assert.Equal(7, store.Items.Count);
        Assert.Equal(before, store.Items.Take(before.Length).ToArray());
        var imported = store.Items.Skip(before.Length).ToArray();
        Assert.Equal(new[] { "会议变待办", "反馈变工单" }, imported.Select(action => action.Name).ToArray());
        Assert.All(imported, action =>
        {
            Assert.False(action.Enabled);
            Assert.Equal(string.Empty, action.Shortcut);
        });
        Assert.Equal(
            "请把下面这段会议记录或转写整理成待办。只依据我提供的原文，不补造未说过的结论、负责人或时间；原文没写明的，负责人和截止时间都标为【待确认】。按以下结构输出：① 会议结论：只列已经明确达成的事项；② 待办清单：用表格列出「事项｜负责人｜截止时间｜原文依据（短引用）」，每条事项写成可执行的动词短语；③ 待确认：列出有分歧、未定或信息不足的地方。把决定和待议事项分开，不要替我创建任务、写日历或通知任何人，只输出整理结果。",
            imported[0].Instruction);
        Assert.False(imported[0].Pinned);
        Assert.False(imported[0].AllowReplace);
        Assert.True(imported[1].Pinned);
        Assert.True(imported[1].AllowReplace);
        Assert.NotEqual(Guid.Parse("03ce9dbb-d1f7-4027-8f6a-b6d94937e86c"), imported[0].Id);
        Assert.NotEqual(Guid.Parse("d83f9cd7-17f1-468c-bfe2-4bee14b8249b"), imported[1].Id);
        Assert.NotEqual(imported[0].Id, imported[1].Id);
        Assert.Equal(store.Items.ToArray(), NewStore().Items.ToArray());
        Assert.DoesNotContain(store.Search("会议"), action => action.Id == imported[0].Id);
    }

    [Fact]
    public void Import_AutoNumbersDuplicateNamesAndKeepsExistingActionsUnchanged()
    {
        var store = NewStore();
        var longName = new string('名', 32);
        store.Save(new UserAction { Name = longName, Instruction = "内容" });
        var before = store.Items.ToArray();
        var payload = ImportJson(new[]
        {
            PortableAction(
                "润色表达",
                id: before[0].Id,
                instruction: "第一条导入"),
            PortableAction(
                "润色表达",
                instruction: "第二条导入",
                isPinned: true,
                allowsReplacement: true)
        });

        var count = store.Import(payload);

        Assert.Equal(2, count);
        Assert.Equal(before, store.Items.Take(before.Length).ToArray());
        var imported = store.Items.Skip(before.Length).ToArray();
        Assert.Equal(
            new[] { "润色表达（2）", "润色表达（3）" },
            imported.Select(action => action.Name).ToArray());
        Assert.True(imported[1].Pinned);
        Assert.True(imported[1].AllowReplace);
        Assert.Equal("第二条导入", imported[1].Instruction);
        Assert.All(imported, action =>
        {
            Assert.False(action.Enabled);
            Assert.Equal(string.Empty, action.Shortcut);
        });
        Assert.Equal(2, imported.Select(action => action.Id).Distinct().Count());
        Assert.DoesNotContain(imported, action => before.Any(existing => existing.Id == action.Id));
        Assert.Equal(store.Items.ToArray(), NewStore().Items.ToArray());

        Assert.Equal(
            1,
            store.Import(ImportJson(new[] { PortableAction(longName) })));
        var importedLongName = store.Items[^1];
        Assert.Equal(new string('名', 29) + "（2）", importedLongName.Name);
        Assert.Equal(32, importedLongName.Name.Length);
    }

    [Fact]
    public void Import_RejectsDuplicateIdsAndBadDocumentsAtomically()
    {
        var store = NewEmptyStore();
        var baselineAction = new UserAction { Name = "基线动作", Instruction = "内容" };
        store.Save(baselineAction);
        var baselineItems = store.Items.ToArray();
        var baselineBytes = File.ReadAllBytes(StorePath);
        void AssertUnchanged()
        {
            Assert.Equal(baselineItems, store.Items.ToArray());
            Assert.Equal(baselineBytes, File.ReadAllBytes(StorePath));
        }

        var duplicateId = Guid.NewGuid();
        var duplicateIdPayload = ImportJson(new[]
        {
            PortableAction("甲", id: duplicateId),
            PortableAction("乙", id: duplicateId)
        });
        var duplicateError = Assert.Throws<InvalidDataException>(() => store.Import(duplicateIdPayload));
        Assert.Contains("重复", duplicateError.Message);
        AssertUnchanged();

        var tooMany = ImportJsonForCount(201);
        Assert.Throws<InvalidOperationException>(() => store.Import(tooMany));
        AssertUnchanged();

        var oversized = new string(' ', 5 * 1024 * 1024 + 1);
        Assert.Throws<ArgumentException>(() => store.Import(oversized));
        AssertUnchanged();

        Assert.Throws<NotSupportedException>(() => store.Import(
            ImportJson(Array.Empty<Dictionary<string, object?>>(), version: 2)));
        AssertUnchanged();

        Assert.Throws<JsonException>(() => store.Import("{"));
        AssertUnchanged();

        var missingField = PortableAction("缺字段");
        missingField.Remove("allowsReplacement");
        Assert.Throws<JsonException>(() => store.Import(ImportJson(new[] { missingField })));
        AssertUnchanged();

        var invalidRows = ImportJson(new[]
        {
            PortableAction("合法动作"),
            PortableAction("   ")
        });
        Assert.Throws<ArgumentException>(() => store.Import(invalidRows));
        AssertUnchanged();

        var empty = ImportJson(Array.Empty<Dictionary<string, object?>>());
        Assert.Equal(0, store.Import(empty));
        AssertUnchanged();
    }

    [Fact]
    public void Import_RespectsTheTwoHundredLimitAcrossExistingAndIncoming()
    {
        var store = NewStore();
        var baselineItems = store.Items.ToArray();
        var baselineBytes = File.Exists(StorePath) ? File.ReadAllBytes(StorePath) : null;

        Assert.Throws<InvalidOperationException>(() => store.Import(ImportJsonForCount(196)));
        Assert.Equal(baselineItems, store.Items.ToArray());
        AssertFileUnchanged(StorePath, baselineBytes);

        Assert.Equal(195, store.Import(ImportJsonForCount(195)));
        Assert.Equal(200, store.Items.Count);
        Assert.All(store.Items.Skip(5), action =>
        {
            Assert.False(action.Enabled);
            Assert.Equal(string.Empty, action.Shortcut);
        });
        var fullItems = store.Items.ToArray();
        var fullBytes = File.ReadAllBytes(StorePath);

        Assert.Throws<InvalidOperationException>(
            () => store.Import(ImportJson(new[] { PortableAction("加一") })));
        Assert.Equal(fullItems, store.Items.ToArray());
        Assert.Equal(fullBytes, File.ReadAllBytes(StorePath));
        Assert.Equal(fullItems, NewStore().Items.ToArray());

        var exported = store.Export();
        var destinationPath = Path.Combine(_directory, "destination.json");
        var destination = NewEmptyStore(destinationPath);

        Assert.Equal(200, destination.Import(exported));
        Assert.Equal(200, destination.Items.Count);
        Assert.All(destination.Items, action =>
        {
            Assert.False(action.Enabled);
            Assert.Equal(string.Empty, action.Shortcut);
        });
        Assert.Equal(200, NewStore(destinationPath).Items.Count);
    }

    [Fact]
    public void ExportImport_RoundTripsPortableFieldsWithoutLocalState()
    {
        var source = NewEmptyStore(Path.Combine(_directory, "source.json"));
        var replaceable = new UserAction
        {
            Name = "允许替换",
            Instruction = "允许替换原文",
            Shortcut = "Ctrl+Alt+A",
            Pinned = true,
            AllowReplace = true
        };
        var disabled = new UserAction
        {
            Name = "停用动作",
            Instruction = "停用内容",
            Enabled = false,
            Shortcut = "Ctrl+Alt+B"
        };
        source.Save(replaceable);
        source.Save(disabled);
        source.MarkUsed(replaceable.Id);

        var exported = source.Export();
        var destinationPath = Path.Combine(_directory, "destination.json");
        var destination = NewEmptyStore(destinationPath);

        var count = destination.Import(exported);

        Assert.Equal(2, count);
        var imported = destination.Items.ToArray();
        Assert.Equal(
            new[] { "允许替换", "停用动作" },
            imported.Select(action => action.Name).ToArray());
        Assert.Equal(
            new[] { "允许替换原文", "停用内容" },
            imported.Select(action => action.Instruction).ToArray());
        Assert.All(imported, action =>
        {
            Assert.False(action.Enabled);
            Assert.Equal(string.Empty, action.Shortcut);
        });
        Assert.True(imported[0].Pinned);
        Assert.True(imported[0].AllowReplace);
        Assert.False(imported[1].Pinned);
        Assert.False(imported[1].AllowReplace);
        Assert.DoesNotContain(imported, action => action.Id == replaceable.Id || action.Id == disabled.Id);
        Assert.Equal(destination.Items.ToArray(), NewStore(destinationPath).Items.ToArray());
    }

    [Fact]
    public void LocalFile_CorruptOrUnsupportedDataIsReadOnlyAndNeverOverwritten()
    {
        Directory.CreateDirectory(_directory);
        var rawValues = new[]
        {
            "{not-json",
            "{\"version\":99,\"actions\":[]}",
            "not-action-data",
            string.Empty
        };

        for (var index = 0; index < rawValues.Length; index++)
        {
            var path = Path.Combine(_directory, $"corrupt-{index}.json");
            File.WriteAllText(path, rawValues[index]);
            var raw = File.ReadAllBytes(path);
            var store = new UserActionStore(path);

            Assert.Empty(store.Items);
            Assert.Empty(store.Search(string.Empty));
            var saveError = Assert.Throws<InvalidOperationException>(
                () => store.Save(new UserAction { Name = "不能保存", Instruction = "不能保存" }));
            Assert.Contains("未被覆盖", saveError.Message);
            Assert.Throws<InvalidOperationException>(() => store.Remove(Guid.NewGuid()));
            Assert.Throws<InvalidOperationException>(() => store.Import(
                ImportJson(new[] { PortableAction("不能导入") })));
            Assert.Throws<InvalidOperationException>(() => store.Export());
            store.MarkUsed(Guid.NewGuid());

            Assert.Empty(store.Items);
            Assert.Equal(raw, File.ReadAllBytes(path));
        }
    }

    [Fact]
    public void LocalFile_InconsistentArchivesAreRejectedWithoutOverwriting()
    {
        var sourcePath = Path.Combine(_directory, "source.json");
        var source = NewEmptyStore(sourcePath);
        var sourceAction = new UserAction
        {
            Name = "源动作",
            Instruction = "源指令",
            Shortcut = "Ctrl+Alt+A",
            Pinned = true
        };
        source.Save(sourceAction);
        source.MarkUsed(sourceAction.Id);
        var raw = File.ReadAllText(sourcePath);

        string Mutate(Action<JsonObject, JsonArray, JsonArray> change)
        {
            var root = JsonNode.Parse(raw)!.AsObject();
            var actions = root["actions"]!.AsArray();
            var usage = root["usage"]!.AsArray();
            change(root, actions, usage);
            return root.ToJsonString();
        }

        var cases = new (string Label, string Json)[]
        {
            ("重复标识", Mutate((root, actions, usage) =>
            {
                actions.Add(actions[0]!.DeepClone());
            })),
            ("重名", Mutate((root, actions, usage) =>
            {
                var copy = actions[0]!.DeepClone();
                copy["id"] = Guid.NewGuid().ToString();
                copy["shortcut"] = string.Empty;
                actions.Add(copy);
            })),
            ("快捷键冲突", Mutate((root, actions, usage) =>
            {
                var copy = actions[0]!.DeepClone();
                copy["id"] = Guid.NewGuid().ToString();
                copy["name"] = "另一个名字";
                actions.Add(copy);
            })),
            ("重复使用记录", Mutate((root, actions, usage) =>
            {
                usage.Add(usage[0]!.DeepClone());
            })),
            ("未知使用记录", Mutate((root, actions, usage) =>
            {
                usage.Add(new JsonObject
                {
                    ["actionID"] = Guid.NewGuid().ToString(),
                    ["sequence"] = 2
                });
            }))
        };

        for (var index = 0; index < cases.Length; index++)
        {
            var (label, json) = cases[index];
            var path = Path.Combine(_directory, $"inconsistent-{index}.json");
            File.WriteAllText(path, json);
            var rawBytes = File.ReadAllBytes(path);
            var store = new UserActionStore(path);

            Assert.True(store.Items.Count == 0, label);
            Assert.Throws<InvalidOperationException>(
                () => store.Save(new UserAction { Name = "保存会覆盖", Instruction = "内容" }));
            Assert.Equal(rawBytes, File.ReadAllBytes(path));
        }
    }
}
