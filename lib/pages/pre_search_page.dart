import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:liquid_glass_widgets/liquid_glass_widgets.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:pica_comic/foundation/pair.dart';
import 'package:pica_comic/pages/comic_page.dart';
import 'package:pica_comic/pages/search_result_page.dart';
import 'package:pica_comic/pages/search/search_language_preset.dart';
import 'package:pica_comic/pages/search/search_suggestion_tile.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';
import 'package:pica_comic/pages/aggregated_search_page.dart';
import 'package:pica_comic/utils/app_links.dart';
import 'package:pica_comic/utils/clipboard_sanitizer.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:sliver_tools/sliver_tools.dart';



class _FloatingSearchBar extends StatefulWidget {
  const _FloatingSearchBar(
      {Key? key,
      required this.supportingText,
      required this.onFinish,
      required this.controller,
      required this.onPaste,
      this.onChanged,
      this.focusNode})
      : super(key: key);

  final void Function(String) onFinish;
  final String supportingText;
  final TextEditingController controller;
  final Future<void> Function() onPaste;
  final void Function(String)? onChanged;
  final FocusNode? focusNode;

  @override
  State<_FloatingSearchBar> createState() => _FloatingSearchBarState();
}

class _FloatingSearchBarState extends State<_FloatingSearchBar> {
  @override
  Widget build(BuildContext context) {
    final ColorScheme colorScheme = Theme.of(context).colorScheme;
    final TextTheme textTheme = Theme.of(context).textTheme;
    var padding = 12.0;
    return Container(
      padding: EdgeInsets.fromLTRB(padding, 0, padding, 0),
      margin: const EdgeInsets.symmetric(horizontal: 12) +
          const EdgeInsets.only(top: 8),
      width: double.infinity,
      constraints: const BoxConstraints(minHeight: 48),
      decoration: BoxDecoration(
        color: colorScheme.primaryContainer,
        borderRadius: BorderRadius.circular(32),
      ),
      child: Row(children: [
        Tooltip(
          message: "返回".tl,
          child: IconButton(
            icon: const Icon(Icons.arrow_back),
            onPressed: () => context.pop(),
          ),
        ),
        Expanded(
          child: Center(
            child: TextField(
              controller: widget.controller,
              onChanged: (s) {
                widget.onChanged?.call(s);
              },
              focusNode: widget.focusNode,
              decoration: InputDecoration(
                isCollapsed: true,
                border: InputBorder.none,
                hintText: widget.supportingText,
                hintStyle: textTheme.bodyLarge?.apply(
                  color: colorScheme.onSurfaceVariant,
                ),
              ),
              textInputAction: TextInputAction.search,
              onSubmitted: widget.onFinish,
            ),
          ),
        ),
        ValueListenableBuilder<TextEditingValue>(
          valueListenable: widget.controller,
          builder: (context, value, _) {
            if (value.text.isEmpty) {
              return const SizedBox.shrink();
            }
            return Tooltip(
              message: "clear",
              child: IconButton(
                icon: const Icon(Icons.clear_rounded),
                iconSize: 18,
                onPressed: () {
                  widget.controller.clear();
                  widget.onChanged?.call('');
                },
              ),
            );
          },
        ),
        Tooltip(
          message: "一键粘贴".tl,
          child: IconButton(
            icon: const Icon(Icons.content_paste_rounded),
            iconSize: 20,
            onPressed: () async {
              await widget.onPaste();
              if (mounted) {
                setState(() {});
              }
            },
          ),
        ),
        Tooltip(
          message: "search",
          child: IconButton(
            icon: const Icon(Icons.search),
            onPressed: () {
              widget.onFinish(widget.controller.text);
            },
          ),
        ),
      ]),
    );
  }
}

class _GlassFloatingSearchBar extends StatelessWidget {
  const _GlassFloatingSearchBar({
    required this.supportingText,
    required this.onFinish,
    required this.controller,
    required this.onPaste,
    this.onChanged,
    this.focusNode,
  });

  final void Function(String) onFinish;
  final String supportingText;
  final TextEditingController controller;
  final Future<void> Function() onPaste;
  final void Function(String)? onChanged;
  final FocusNode? focusNode;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final textTheme = theme.textTheme;

    return ListenableBuilder(
      listenable: controller,
      builder: (context, _) {
        final hasText = controller.text.isNotEmpty;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12) +
              const EdgeInsets.only(top: 8),
          child: GlassSearchableBottomBar(
            tabs: [
              GlassBottomBarTab(
                label: '',
                icon: Icon(
                  Icons.arrow_back,
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white
                      : null,
                ),
                activeIcon: Icon(
                  Icons.arrow_back,
                  color: Theme.of(context).brightness == Brightness.dark
                      ? Colors.white
                      : null,
                ),
              ),
            ],
            selectedIndex: 0,
            isSearchActive: true,
            onTabSelected: (_) => context.pop(),
            searchConfig: GlassSearchBarConfig(
              onSearchToggle: (active) {
                if (!active) {
                  context.pop();
                }
              },
              hintText: supportingText,
              controller: controller,
              focusNode: focusNode,
              onChanged: onChanged,
              onSubmitted: onFinish,
              textInputAction: TextInputAction.search,
              autoFocusOnExpand: false,
              expandWhenActive: true,
              showsCancelButton: false,
              hintStyle: textTheme.bodyLarge?.apply(
                color: colorScheme.onSurfaceVariant,
              ),
              trailingBuilder: (_) => Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  IconButton(
                    icon: const Icon(Icons.content_paste_rounded),
                    iconSize: 18,
                    tooltip: "一键粘贴".tl,
                    onPressed: onPaste,
                  ),
                  IconButton(
                    icon: Icon(hasText ? Icons.clear_rounded : Icons.search),
                    iconSize: hasText ? 18 : 22,
                    onPressed: () {
                      if (hasText) {
                        controller.clear();
                        onChanged?.call('');
                      } else {
                        onFinish(controller.text);
                      }
                    },
                  ),
                ],
              ),
            ),
            showIndicator: false,
            barHeight: 48,
            searchBarHeight: 48,
            tabWidth: 48,
            horizontalPadding: 0,
            verticalPadding: 0,
            spacing: 8,
            tabPadding: EdgeInsets.zero,
            iconSize: 24,
            settings: LiquidGlassSettings(
              blur: 10,
              glassColor: colorScheme.primaryContainer.withValues(alpha: 0.16),
              thickness: 12,
              lightIntensity: 0.8,
              ambientStrength: theme.brightness == Brightness.dark ? 0.22 : 0.34,
              chromaticAberration: 0,
              specularSharpness: GlassSpecularSharpness.soft,
            ),
          ),
        );
      },
    );
  }
}

class PreSearchController extends StateController {
  String target = '';

  SearchPageData get searchPageData =>
      ComicSource.find(target)!.searchPageData!;

  var options = <String>[];

  var suggestions = <Pair<String, TranslationType>>[];

  String? language;

  bool limitHistory = true;

    int aggregatedSearchMode = 0; // 0: disabled, 1: separate, 2: merged

  Timer? _suggestionsDebounce;

  /// 一键粘贴清洗后是否显示「已清理占位符」提示条。
  bool showPasteCleanedTip = false;

  /// 一键粘贴时的原始剪贴板文本，用于「还原原文」。
  String pastedRawText = '';

  void debounceSuggestions(void Function() callback) {
    _suggestionsDebounce?.cancel();
    _suggestionsDebounce = Timer(const Duration(milliseconds: 150), callback);
  }

  void updateOptions() {
    options = [];
    for (var source in ComicSource.sources) {
      if (source.key == target &&
          source.searchPageData?.searchOptions != null) {
        options = List.generate(
          source.searchPageData!.searchOptions!.length,
          (index) => source.searchPageData!.searchOptions![index].defaultValue,
        );
      }
    }
  }

  void updateTarget(String i) {
    target = i;
    // 切换搜索来源时重置本次手动语言覆盖，避免上一源的语言预设残留。
    language = null;
    updateOptions();
    update();
  }

  PreSearchController() {
    var searchSource = <String>[];
    for (var source in ComicSource.sources) {
      if (source.searchPageData != null) {
        searchSource.add(source.key);
      }
    }
    if (searchSource.isEmpty) return;
    if (!searchSource.contains(appdata.appSettings.initialSearchTarget)) {
      appdata.appSettings.initialSearchTarget = searchSource.first;
      appdata.updateSettings();
    }
    target = appdata.appSettings.initialSearchTarget;
    updateOptions();
  }


  @override
  void dispose() {
    _suggestionsDebounce?.cancel();
    super.dispose();
  }
  }

class PreSearchPage extends StatefulWidget {
  const PreSearchPage({this.initialValue = '', super.key});
  final String initialValue;

  @override
  State<PreSearchPage> createState() => _PreSearchPageState();
}

class _PreSearchPageState extends State<PreSearchPage> {
  late final TextEditingController controller =
      TextEditingController(text: widget.initialValue);
  final searchController = StateController.put(PreSearchController());

  @override
  void dispose() {
    searchController.dispose();
    controller.dispose();
    _focusNode.dispose();
    super.dispose();
  }

  Iterable<ComicSource> get comicSources =>
      ComicSource.sources.where((element) => element.searchPageData != null);

  final FocusNode _focusNode = FocusNode();
  bool _searchRoutePending = false;

  void search([String? s, String? type]) {
    if (comicSources.isEmpty || _searchRoutePending) return;
    final rawInput = s ?? controller.text;
    final keyword = rawInput.trim();
    final targetKey = type ?? searchController.target;
    final targetSource = ComicSource.find(targetKey);
    final supportsLanguageFilter =
        targetSource?.searchPageData?.enableLanguageFilter == true;
    final languageOverride =
        supportsLanguageFilter ? searchController.language : null;

    HistoryManager.addSearchHistory(rawInput);

    var context = App.mainNavigatorKey!.currentContext!;
    _focusNode.unfocus();
    _searchRoutePending = true;
    try {
      final Widget Function() pageBuilder =
          searchController.aggregatedSearchMode != 0
              ? () => AggregatedSearchPage(
                    keyword: keyword,
                    displayMode: searchController.aggregatedSearchMode,
                  )
              : () => SearchResultPage(
                    keyword: keyword,
                    sourceKey: targetKey,
                    options: searchController.options,
                    languageOverride: languageOverride,
                  );
      final routeFuture = context.to(pageBuilder);
      routeFuture.whenComplete(() {
        _searchRoutePending = false;
      });
    } catch (_) {
      _searchRoutePending = false;
      rethrow;
    }
  }

  void findSuggestions() {
    if (comicSources.isEmpty) return;
    final input = controller.text;
    final text = input.substring(input.lastIndexOf(' ') + 1);
    var suggestions = searchController.suggestions;

    suggestions.clear();

    // 输入内容能识别出 6~7 位 JM 车牌号时，在建议列表首位提供直达入口
    final jmDirectId = normalizeJmIdInput(controller.text);
    if (jmDirectId != null && ComicSource.find('jm') != null) {
      suggestions.add(Pair("**JM_DIRECT**", TranslationType.other));
    }

    if (canHandle(controller.text)) {
      suggestions.add(Pair("**URL**", TranslationType.other));
    } else {
      var text = controller.text;

      for (var comicSource in ComicSource.sources) {
        // jm 已由上方「直达禁漫」入口统一处理，避免重复显示与带前缀 id
        if (comicSource.key == 'jm') {
          continue;
        }
        if (comicSource.idMatcher?.hasMatch(text) ?? false) {
          suggestions
              .add(Pair("**${comicSource.key}**", TranslationType.other));
        }
      }
    }

    if (!searchController.searchPageData.enableTagsSuggestions) return;

    appendTagSuggestions(text, suggestions);
  }

  /// 一键粘贴：读取剪贴板并按防和谐规则清洗后写入输入框。
  Future<void> handlePaste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    final rawText = data?.text;
    if (rawText == null || rawText.trim().isEmpty) {
      showToast(message: "剪贴板为空".tl);
      return;
    }
    final result = sanitizePastedSearchText(rawText);
    controller.text = result.cleanedText;
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    searchController.pastedRawText = result.rawText;
    searchController.showPasteCleanedTip = result.wasCleaned;
    findSuggestions();
    searchController.update([1, 100]);
  }

  /// 搜索页顶部（建议区上方）的「已清理占位符」提示条。
  Widget buildPasteCleanedTip() {
    return StateBuilder<PreSearchController>(
      id: 100,
      builder: (logic) {
        if (!logic.showPasteCleanedTip) {
          return const SizedBox.shrink();
        }
        return Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
          child: Row(
            children: [
              const Icon(Icons.auto_fix_high, size: 16),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  "已清理占位符".tl,
                  style: const TextStyle(fontSize: 13),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              TextButton(
                style: TextButton.styleFrom(
                  minimumSize: const Size(0, 28),
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  visualDensity: VisualDensity.compact,
                ),
                onPressed: () {
                  controller.text = logic.pastedRawText.trim();
                  controller.selection = TextSelection.collapsed(
                    offset: controller.text.length,
                  );
                  logic.showPasteCleanedTip = false;
                  findSuggestions();
                  logic.update([1, 100]);
                },
                child: Text("还原原文".tl, style: const TextStyle(fontSize: 13)),
              ),
              IconButton(
                icon: const Icon(Icons.close, size: 16),
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
                visualDensity: VisualDensity.compact,
                onPressed: () {
                  logic.showPasteCleanedTip = false;
                  logic.update([1, 100]);
                },
              ),
            ],
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    if (App.isFluent) {
      return fluent.ScaffoldPage(
        content: Column(
          children: [
            SizedBox(
              height: MediaQuery.of(context).padding.top,
            ),
            Builder(
              builder: (context) => _FloatingSearchBar(
                supportingText: '${'搜索'.tl} / ${'链接'.tl} / ID',
                onFinish: (s) {
                  // if (s == "") return;
                  search();
                },
                controller: controller,
                onPaste: handlePaste,
                onChanged: (s) {
                  searchController.debounceSuggestions(() {
                    findSuggestions();
                    searchController.update([1, 100]);
                  });
                },
                focusNode: _focusNode,
              ),
            ),
            const SizedBox(
              height: 8,
            ),
            buildPasteCleanedTip(),
            buildBody(context)
          ],
        ),
      );
    }
    return Scaffold(
      resizeToAvoidBottomInset: true,
      floatingActionButton: enableLiquidGlassUi
          ? GlassIconActionButton(
              icon: Icons.search,
              tooltip: '搜索'.tl,
              onTap: search,
              size: 56,
            )
          : FloatingActionButton(
              onPressed: search,
              child: const Icon(Icons.search),
            ),
      body: Column(
        children: [
          SizedBox(
            height: MediaQuery.of(context).padding.top,
          ),
          Builder(
            builder: (context) => enableLiquidGlassUi
                ? _GlassFloatingSearchBar(
                    supportingText: '${'搜索'.tl} / ${'链接'.tl} / ID',
                    onFinish: (s) {
                      search();
                    },
                    controller: controller,
                    onPaste: handlePaste,
                    onChanged: (s) {
                      findSuggestions();
                      searchController.update([1, 100]);
                    },
                    focusNode: _focusNode,
                  )
                : _FloatingSearchBar(
                    supportingText: '${'搜索'.tl} / ${'链接'.tl} / ID',
                    onFinish: (s) {
                      // if (s == "") return;
                      search();
                    },
                    controller: controller,
                    onPaste: handlePaste,
                    onChanged: (s) {
                      findSuggestions();
                      searchController.update([1, 100]);
                    },
                    focusNode: _focusNode,
                  ),
          ),
          const SizedBox(
            height: 8,
          ),
          buildPasteCleanedTip(),
          buildBody(context)
        ],
      ),
    );
  }

  Widget buildBody(BuildContext context) {
    var widget = StateBuilder<PreSearchController>(
      id: 100,
      builder: (logic) {
        if (comicSources.isEmpty) return buildEmpty(context);
        if (controller.text.removeAllBlank.isEmpty ||
            controller.text.endsWith(" ") ||
            searchController.suggestions.isEmpty) {
          return buildMainView(context, logic);
        } else {
          return buildSuggestions(context);
        }
      },
    );
    return Expanded(
      child: widget,
    );
  }

  Widget buildEmpty(BuildContext context) {
    var msg = "没有漫画源".tl;
    msg += '\n';
    msg += "请添加一些源".tl;
    return NetworkError(
      message: msg,
      retry: () async {
        await context.to(() => const ComicSourceSettings());
        if (!context.mounted) return;
        if (comicSources.isNotEmpty &&
            !comicSources.any((source) => source.key == searchController.target)) {
          final target = comicSources.first.key;
          appdata.appSettings.initialSearchTarget = target;
          appdata.updateSettings();
          searchController.updateTarget(target);
        } else {
          searchController.update();
        }
      },
      withAppbar: false,
      buttonText: "管理".tl,
    );
  }

  Widget buildMainView(BuildContext context, PreSearchController logic) {
    final showSideBar = MediaQuery.of(context).size.width > 950;
    var addWidth = (MediaQuery.of(context).size.width - 950) * 0.25;
    addWidth = addWidth.clamp(0, 50);
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showSideBar)
          SizedBox(
            width: 250 + addWidth,
            height: double.infinity,
            child: buildHistorySideBar(),
          ),
        if (showSideBar)
          const VerticalDivider(
            width: 1,
          ),
        Expanded(
            child: CustomScrollView(
          slivers: [
            if (showSideBar)
              ListTile(
                leading: const Icon(Icons.select_all),
                title: Text("搜索选项".tl),
              ).toSliver(),
            buildTargetSelector(context).toSliver(),
            SliverAnimatedPaintExtent(
              duration: const Duration(milliseconds: 180),
              child: buildSearchOptions(context).toSliver(),
            ),
            if (!showSideBar) ...buildHistoryAndFavoritesForMobile(logic),
            SliverPadding(
              padding: EdgeInsets.only(bottom: context.padding.bottom),
            )
          ],
        )),
        if (showSideBar)
          const VerticalDivider(
            width: 1,
          ),
        if (showSideBar)
          SizedBox(
            width: 250 + addWidth,
            height: double.infinity,
            child: buildFavoriteSideBar(),
          ),
      ],
    );
  }

  Widget buildSuggestions(BuildContext context) {
    return StateBuilder<PreSearchController>(
      builder: (logic) {
        void onSelected(String text, TranslationType? type) {
          var words = controller.text.split(" ");
          if (words.length >= 2 &&
              matchesTag("${words[words.length - 2]} ${words[words.length - 1]}",
                  text, text.translateTagsToCN)) {
            controller.text = controller.text.replaceLast(
                "${words[words.length - 2]} ${words[words.length - 1]}", "");
          } else {
            controller.text =
                controller.text.replaceLast(words[words.length - 1], "");
          }
          if (text.contains(" ")) {
            if (logic.target == 'hitomi' &&
                ["male", "female", "language"].contains(type?.name)) {
              text = text.replaceAll(" ", '_');
              text = "${type?.name}:$text";
            } else {
              text = "\"$text\"";
            }
          }
          if (logic.target == 'ehentai' || logic.target == 'nhentai') {
            if (type != null) {
              controller.text += "${type.name}:$text ";
            } else {
              controller.text += "$text ";
            }
          } else {
            controller.text += "$text ";
          }
          controller.selection = TextSelection.collapsed(
            offset: controller.text.length,
          );
          logic.update([1, 100]);
          _focusNode.requestFocus();
        }

        Widget widget;

        if (controller.text.removeAllBlank.isEmpty) {
          widget = buildMainView(context, logic);
        } else {
          bool showTranslation = App.locale.languageCode == "zh";
          Widget buildItem(Pair<String, TranslationType> value) {
            if (value.left == "**URL**") {
              return ListTile(
                leading: const Icon(Icons.link),
                title: Text("打开链接".tl),
                subtitle: Text(
                  controller.text,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  handleAppLinks(Uri.parse(controller.text));
                },
              );
            }

            if (value.left == "**JM_DIRECT**") {
              final jmId = normalizeJmIdInput(controller.text);
              if (jmId == null) {
                return const SizedBox();
              }
              return ListTile(
                leading: const Icon(Icons.directions_run),
                title: Text("直达禁漫：JM$jmId"),
                subtitle: Text(
                  "打开漫画".tl,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  context.to(
                    () => ComicPage(
                      sourceKey: 'jm',
                      id: jmId,
                    ),
                  );
                },
              );
            }

            if (RegExp(r"^\*\*.*\*\*$").hasMatch(value.left)) {
              var key = value.left.substring(2, value.left.length - 2);
              var comicSource = ComicSource.find(key);
              if (comicSource == null) {
                return const SizedBox();
              }
              return ListTile(
                leading: const Icon(Icons.link),
                title: Text("${"打开漫画".tl}: ${comicSource.name}"),
                subtitle: Text(
                  controller.text,
                  maxLines: 1,
                  overflow: TextOverflow.fade,
                ),
                trailing: const Icon(Icons.arrow_right),
                onTap: () {
                  context.to(
                    () => ComicPage(
                      sourceKey: key,
                      id: controller.text,
                    ),
                  );
                },
              );
            }

            return SearchSuggestionTile(
              tag: value.left,
              type: value.right,
              showTranslation: showTranslation,
              onTap: () => onSelected(value.left, value.right),
            );
          }

          widget = SearchSuggestionList(
            headerLabel: "建议".tl,
            reserveBottomForFab: !App.isFluent,
            onClose: () {
              searchController.suggestions.clear();
              logic.update([100]);
            },
            itemCount: searchController.suggestions.length,
            itemBuilder: (context, index) =>
                buildItem(searchController.suggestions[index]),
          );
        }
        return widget;
      },
      id: 1,
    );
  }

  Widget buildTargetSelector(BuildContext context) {
    buildItem(PreSearchController logic, String id, String text) => Padding(
          padding: const EdgeInsets.all(4),
          child: FilterChipFixedWidth(
            label: Text(text),
            selected: logic.target == id || logic.aggregatedSearchMode != 0,
            onSelected: (b) {
              if (logic.aggregatedSearchMode != 0) return;
              logic.updateTarget(id);
            },
          ),
        );

    return StateBuilder<PreSearchController>(
      builder: (logic) {
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(title: Text("目标".tl)),
            Wrap(
              children: [
                for (var source in comicSources)
                  buildItem(logic, source.key, source.name.tl)
              ],
            ).paddingHorizontal(12),
            ListTile(
              title: Text("聚合搜索".tl),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  spacing: 8,
                  children: [
                    OptionChip(
                      text: "分开展示".tl,
                      isSelected: logic.aggregatedSearchMode == 1,
                      onTap: () {
                        logic.aggregatedSearchMode =
                            logic.aggregatedSearchMode == 1 ? 0 : 1;
                        logic.update();
                      },
                    ),
                    OptionChip(
                      text: "合并展示".tl,
                      isSelected: logic.aggregatedSearchMode == 2,
                      onTap: () {
                        logic.aggregatedSearchMode =
                            logic.aggregatedSearchMode == 2 ? 0 : 2;
                        logic.update();
                      },
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8)
          ],
        );
      },
    );
  }

  Widget buildSearchOptions(BuildContext context) {
    Widget buildLangSelector(PreSearchController logic) {
      return ValueListenableBuilder<TextEditingValue>(
        valueListenable: controller,
        builder: (context, textValue, _) {
          final hasManualSyntax =
              keywordHasExplicitLanguageFilter(textValue.text);
          final effective = effectiveSearchLanguagePresetValue(
            enableLanguageFilter: logic.searchPageData.enableLanguageFilter,
            manualLanguage: logic.language,
            rawInput: textValue.text,
          );
          return SearchLanguagePresetBar(
            effectiveValue: effective,
            disabledByManualSyntax: hasManualSyntax,
            onSelected: (next) {
              logic.language = next;
              logic.update(['mode']);
            },
          );
        },
      );
    }

    return StateBuilder<PreSearchController>(
      id: "mode",
      builder: (logic) {
        // 聚合搜索時隱藏搜索選項
         if (logic.aggregatedSearchMode != 0) {
          return const SizedBox();
        }

        var children = <Widget>[];
        if (logic.searchPageData.customOptionsBuilder != null) {
          children.add(
            logic.searchPageData.customOptionsBuilder!(context, [], (options) {
              logic.options = options;
            }),
          );
        } else {
          final searchOptions =
              logic.searchPageData.searchOptions ?? <SearchOptions>[];
          for (int i = 0; i < searchOptions.length; i++) {
            final option = searchOptions[i];
            // 启用统一语言预设栏时，无条件隐藏源自带的重复「语言」选项，防止双语言控件打架。
            if (logic.searchPageData.enableLanguageFilter &&
                (option.label == "语言" ||
                    option.label.toLowerCase() == "language")) {
              continue;
            }
            children.add(ListTile(
              title: Text(option.label.tl),
            ));
            final isEh = logic.target == 'ehentai';
            if (isEh && option.type == 'dropdown') {
              children.add(Select(
                current: option.options[logic.options[i]]?.tl,
                values: option.options.values.map((e) => e.tl).toList(),
                onTap: (index) {
                  logic.options[i] = option.options.keys.elementAt(index);
                  logic.update();
                },
                minWidth: 96,
              ).paddingHorizontal(16));
              continue;
            }
            final multiSelect = isEh && option.type == 'multi-select';
            final selectedValues = <String>[];
            if (multiSelect) {
              final value = jsonDecode(logic.options[i]);
              selectedValues.addAll(value is List
                  ? value.map((e) => e.toString())
                  : [value.toString()]);
            }
            children.add(Wrap(
              runSpacing: 8,
              spacing: 8,
              children: option.options.entries.map<Widget>((e) {
                return OptionChip(
                  text: e.value.tl,
                  isSelected: multiSelect
                      ? selectedValues.contains(e.key)
                      : logic.options[i] == e.key,
                  onTap: () {
                    if (multiSelect) {
                      if (selectedValues.contains(e.key)) {
                        selectedValues.remove(e.key);
                      } else {
                        selectedValues.add(e.key);
                      }
                      logic.options[i] = jsonEncode(selectedValues);
                    } else {
                      logic.options[i] = e.key;
                    }
                    logic.update();
                  },
                );
              }).toList(),
            ).paddingHorizontal(16));
          }
        }
        if (logic.searchPageData.enableLanguageFilter) {
          children.add(buildLangSelector(logic));
        }
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ).paddingBottom(12);
      },
    );
  }

  Widget buildHistoryItem(String history, PreSearchController logic) {
    return Flyout(
      enableLongPress: true,
      enableSecondaryTap: true,
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要删除此项目吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.searchHistory.remove(history);
                logic.update(["history"]);
                appdata.writeSearchHistory();
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      child: InkWell(
        onTap: () => search(history),
        child: SizedBox(
          width: double.infinity,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 4),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    history,
                    style: const TextStyle(fontSize: 16),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                IconButton(
                  icon: const Icon(Icons.close, size: 18),
                  visualDensity: VisualDensity.compact,
                  tooltip: "删除".tl,
                  onPressed: () {
                    appdata.searchHistory.remove(history);
                    logic.update(["history"]);
                    appdata.writeSearchHistory();
                  },
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget buildFavoriteItem(String tag, PreSearchController logic) {
    return Flyout(
      enableLongPress: true,
      enableSecondaryTap: true,
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要删除此项目吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.favoriteTags.remove(tag);
                appdata.writeFavoriteTags();
                logic.update();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      child: ListTile(
        title: Text(tag),
        trailing: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () {
            appdata.favoriteTags.remove(tag);
            appdata.writeFavoriteTags();
            logic.update();
          },
        ),
        subtitle: Text(tag.split(':').first),
        onTap: () {
          String type = switch (tag.split(':').first) {
            "Picacg" => 'picacg',
            "EHentai" => 'ehentai',
            "JMComic" => 'jm',
            "hitomi" => 'hitomi',
            "HtComic" => 'htmanga',
            "Nhentai" => 'nhentai',
            _ => tag.split(':').first
          };
          final keyword = tag.substring(tag.indexOf(':') + 1);
          search(keyword, type);
        },
      ),
    );
  }

  Widget buildClearHistoryButton(PreSearchController logic) {
    return FlyoutIconButton(
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要清空历史记录吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.searchHistory.clear();
                appdata.writeSearchHistory();
                appdata.writeHistory();
                logic.update(["history"]);
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      icon: const Icon(Icons.delete_forever),
    );
  }

  Widget buildClearFavoriteButton(PreSearchController logic) {
    return FlyoutIconButton(
      navigator: App.navigatorKey.currentState,
      flyoutBuilder: (context) {
        return FlyoutContent(
          title: "要清空收藏吗?".tl,
          actions: [
            FilledButton(
              style: ButtonStyle(
                backgroundColor: WidgetStateProperty.all(
                  Theme.of(context).colorScheme.error,
                ),
              ),
              onPressed: () {
                appdata.favoriteTags.clear();
                appdata.writeFavoriteTags();
                logic.update();
                App.globalBack();
              },
              child: Text("确认".tl),
            )
          ],
        );
      },
      icon: const Icon(Icons.delete_forever),
    );
  }

  Widget buildHistorySideBar() {
    return StateBuilder<PreSearchController>(
      id: "history",
      builder: (logic) {
        return ListView.builder(
          padding: EdgeInsets.zero,
          itemCount: appdata.searchHistory.length + 1,
          itemBuilder: (context, index) {
            if (index == 0) {
              return ListTile(
                leading: const Icon(Icons.history),
                title: Text("历史搜索".tl),
                trailing: buildClearHistoryButton(logic),
              );
            } else {
              var history =
                  appdata.searchHistory[appdata.searchHistory.length - index];
              return buildHistoryItem(history, logic);
            }
          },
        );
      },
    );
  }

  Widget buildFavoriteSideBar() {
    return StateBuilder<PreSearchController>(
      builder: (logic) => ListView.builder(
        padding: EdgeInsets.zero,
        itemCount: appdata.favoriteTags.length + 1,
        itemBuilder: (context, index) {
          if (index == 0) {
            return ListTile(
              leading: const Icon(Icons.favorite_border),
              title: Text("收藏".tl),
              trailing: buildClearFavoriteButton(logic),
            );
          } else {
            final s = appdata.favoriteTags.elementAt(index - 1);
            return buildFavoriteItem(s, logic);
          }
        },
      ),
    );
  }

  Iterable<Widget> buildHistoryAndFavoritesForMobile(
      PreSearchController logic) sync* {
    yield const Divider().paddingHorizontal(16).toSliver();
    yield ListTile(
      leading: const Icon(Icons.history),
      title: Text("历史搜索".tl),
      trailing: buildClearHistoryButton(logic),
    ).toSliver();
    yield StateBuilder<PreSearchController>(
      id: "history",
      builder: (logic) {
        var length = appdata.searchHistory.length;
        if (length < 10) {
          logic.limitHistory = false;
        }
        if (logic.limitHistory) {
          length = length.clamp(0, 10);
        }
        return SliverList.builder(
          itemCount: length,
          itemBuilder: (context, index) {
            if (index == length - 1 && logic.limitHistory) {
              return TextButton(
                child: Text("查看更多".tl),
                onPressed: () {
                  logic.limitHistory = false;
                  logic.update(["history"]);
                },
              ).toAlign(Alignment.center);
            }
            var history =
                appdata.searchHistory[appdata.searchHistory.length - index - 1];
            return buildHistoryItem(history, logic);
          },
        );
      },
    );
    yield const Divider().paddingHorizontal(16).toSliver();
    yield ListTile(
      leading: const Icon(Icons.favorite_border),
      title: Text("收藏".tl),
      trailing: buildClearFavoriteButton(logic),
    ).toSliver();

    yield StateBuilder<PreSearchController>(
      builder: (logic) => SliverList.builder(
        itemCount: appdata.favoriteTags.length,
        itemBuilder: (context, index) {
          final s = appdata.favoriteTags.elementAt(index);
          return buildFavoriteItem(s, logic);
        },
      ),
    );
  }
}
