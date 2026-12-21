import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/category_selector.dart';
import 'package:pica_comic/components/search_result_scroll.dart';
import 'package:pica_comic/foundation/history.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:fluent_ui/fluent_ui.dart' as fluent;
import 'package:pica_comic/foundation/pair.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/nhentai_network/nhentai_main_network.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/foundation/app_page_route.dart';
import 'package:pica_comic/pages/nhentai/nhentai_category_filter_dialog.dart';
import 'package:pica_comic/pages/search/search_language_preset.dart';
import 'package:pica_comic/pages/search/search_suggestion_tile.dart';
import 'package:pica_comic/utils/extensions.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';

class _SearchPageComicList extends ComicsPage<BaseComic> {
  const _SearchPageComicList({
    super.key,
    required this.keyword,
    required this.options,
    required this.header,
    required this.sourceKey,
    this.selectedCategories = const [],
  });

  final String keyword;

  final List<String> options;

  final List<String> selectedCategories;

  @override
  final String sourceKey;

  @override
  final Widget header;

  int _getReadProgressPercent(History history) {
    if (history.maxPage != null && history.maxPage! > 0) {
      final progress = (history.page / history.maxPage! * 100).round();
      return progress.clamp(0, 100);
    }
    return history.page > 0 ? 100 : 0;
  }

  bool _shouldHideComic(BaseComic comic) {
    if (!appdata.appSettings.hideReadInList) return false;
    final history = HistoryManager().findSync(comic.id);
    if (history == null) return false;
    final threshold = appdata.appSettings.hideReadThresholdInList;
    return _getReadProgressPercent(history) >= threshold;
  }

  Future<Res<List<BaseComic>>> _searchSingleKeyword(
      String keyword, int page, ComicSource source) async {
    final loader = source.searchPageData!.loadPage!;

    // The script owns the request, including category filters.
    if (sourceKey == "picacg" && selectedCategories.isNotEmpty) {
      return await loader(keyword, page,
          [options.firstOrNull ?? 'dd', jsonEncode(selectedCategories)]);
    }
    return await loader(keyword, page, options);
  }

  @override
  Future<Res<List<BaseComic>>> getComics(int i) async {
    final source = ComicSource.find(sourceKey);
    if (source == null || source.isBuiltIn) {
      return Res.error("请先添加对应漫画源".tl);
    }
    if (source.searchPageData?.loadPage == null) {
      return Res.error("漫画源不支持搜索".tl);
    }

    final res = await _searchSingleKeyword(keyword, i, source);

    if (res.error || !appdata.appSettings.hideReadInList) {
      return res;
    }

    final filtered =
        res.data.where((comic) => !_shouldHideComic(comic)).toList();
    return Res<List<BaseComic>>(filtered, subData: res.subData);
  }

  @override
  String? get tag => "$sourceKey search page with $keyword";

  @override
  String? get title => null;
}

class SearchResultPage extends StatelessWidget {
  const SearchResultPage({
    super.key,
    required this.keyword,
    this.options = const [],
    required this.sourceKey,
    this.languageOverride,
  });

  final String keyword;

  final List<String> options;

  final String sourceKey;

  /// 单次搜索的语言预设覆盖值：`null` 跟随全局设置，`''` 显式不限，其余为语言键。
  final String? languageOverride;

  @override
  Widget build(BuildContext context) {
    var comicSource = ComicSource.find(sourceKey);
    if (comicSource == null || comicSource.isBuiltIn) {
      return Scaffold(body: NetworkError(
        message: "请先添加对应漫画源".tl,
        retry: () => Navigator.of(context).maybePop(),
        buttonText: "返回".tl,
      ));
    }
    var options = this.options;
    if (comicSource.searchPageData?.searchOptions != null) {
      var searchOptions = comicSource.searchPageData!.searchOptions!;
      if (searchOptions.length != options.length) {
        options = searchOptions.map((e) => e.defaultValue).toList();
      }
    }
    if (comicSource.searchPageData?.overrideSearchResultBuilder != null) {
      final resolvedKeyword = composeSearchKeywordWithLanguage(
        rawInput: keyword,
        enableLanguageFilter:
            comicSource.searchPageData?.enableLanguageFilter == true,
        manualLanguage: languageOverride,
      );
      return comicSource.searchPageData!.overrideSearchResultBuilder!(
        resolvedKeyword,
        options,
      );
    } else {
      return _SearchResultPage(
        keyword: keyword,
        options: options,
        sourceKey: sourceKey,
        languageOverride: languageOverride,
      );
    }
  }
}

class _SearchResultPage extends StatefulWidget {
  const _SearchResultPage({
    required this.keyword,
    required this.options,
    required this.sourceKey,
    this.languageOverride,
  });

  final String keyword;

  final List<String> options;

  final String sourceKey;

  final String? languageOverride;

  @override
  State<_SearchResultPage> createState() => _SearchResultPageState();
}

class _SearchResultPageState extends State<_SearchResultPage> {
  // 在加载态与列表之间以及吸顶模式变化时保留输入焦点和选区。
  final _searchBarKey = GlobalKey();
  var controller = TextEditingController();
  bool _showFab = true;
  late String keyword;
  List<String> selectedCategories = []; // 存储选中的分类
  String nhentaiCategoryFilterParam = '';

  OverlayEntry? get suggestionOverlay => suggestionsController.entry;
  late _SuggestionsController suggestionsController;
  late var sourceKey = widget.sourceKey;
  late var options = widget.options;
  late String? _languageOverride = widget.languageOverride;

  bool get _supportsLanguageFilter =>
      ComicSource.find(sourceKey)?.searchPageData?.enableLanguageFilter == true;

  @override
  void initState() {
    super.initState();
    sourceKey = widget.sourceKey;
    keyword = widget.keyword;
    options = widget.options;
    _languageOverride = widget.languageOverride;

    var plainKeyword = HistoryManager.getPlainSearchKeyword(widget.keyword);
    controller.text = plainKeyword;

    keyword = _buildSearchKeyword(plainKeyword);
    suggestionsController = _SuggestionsController(controller);
  }

  String _addJmBlockingKeywords(String originalKeyword) {
    // 如果没有禁漫天堂专用屏蔽关键词，直接返回
    if (appdata.jmBlockingKeyword.isEmpty) {
      return originalKeyword;
    }

    // 检查是否已经添加了屏蔽关键词部分
    var words = originalKeyword.trim().split(' ').where((s) => s.isNotEmpty);
    var userWords = <String>[];
    var jmBlockingSet = appdata.jmBlockingKeyword.toSet();

    for (var word in words) {
      if (word.startsWith('-') && jmBlockingSet.contains(word.substring(1))) {
        // is a blocking keyword, skip it
      } else {
        userWords.add(word);
      }
    }
    String cleanKeyword = userWords.join(' ');

    if (appdata.jmBlockingKeyword.isEmpty) {
      return cleanKeyword;
    }

    final blockingPart = appdata.jmBlockingKeyword.map((e) => " -$e").join("");
    return "$cleanKeyword$blockingPart";
  }

  @override
  void dispose() {
    if (suggestionOverlay != null) {
      suggestionsController.remove();
    }
    controller.dispose();
    super.dispose();
  }

  void onChanged(String s) {
    suggestionsController.findSuggestions();
    if (suggestionOverlay != null) {
      if (suggestionsController.suggestions.isEmpty) {
        suggestionsController.remove();
      } else {
        suggestionsController.updateWidget();
      }
    } else if (suggestionsController.suggestions.isNotEmpty) {
      suggestionsController.entry = OverlayEntry(
        builder: (context) {
          final routeInsets =
              RouteDisplayInsets.maybeOf(context)?.padding ?? EdgeInsets.zero;
          final pageWidth =
              MediaQuery.sizeOf(context).width - routeInsets.horizontal;
          final top = MediaQuery.paddingOf(context).top +
              searchResultHeaderHeightFor(
                context,
                pageWidth,
                extraHeight: _supportsLanguageFilter
                    ? searchLanguagePresetBarHeight
                    : 0.0,
              ) +
              12;
          return Positioned(
            top: top,
            left: routeInsets.left,
            right: routeInsets.right,
            bottom: 0,
            child: Material(
              child: _Suggestions(
                controller: suggestionsController,
              ),
            ),
          );
        },
      );
      Overlay.of(context).insert(suggestionOverlay!);
    }
  }

  void update() {
    if (controller.text != keyword) {
      setState(() {
        keyword = controller.text;
      });
    }
  }

  String? _preferredSearchLanguage(
    String currentKeyword, {
    String? override,
    bool useCustomOverride = false,
  }) {
    if (!_supportsLanguageFilter) {
      return null;
    }
    if (keywordHasExplicitLanguageFilter(currentKeyword)) {
      return null;
    }
    return resolveEffectiveSearchLanguage(
      enableLanguageFilter: true,
      manualLanguage: useCustomOverride ? override : _languageOverride,
    );
  }

  String _buildSearchKeyword(
    String input, {
    String? override,
    bool useCustomOverride = false,
  }) {
    var newKeyword = input.trim();
    if (sourceKey == "jm") {
      newKeyword = _addJmBlockingKeywords(newKeyword);
    }

    final preferredLanguage = _preferredSearchLanguage(
      newKeyword,
      override: override,
      useCustomOverride: useCustomOverride,
    );
    if (sourceKey == "nhentai" && nhentaiCategoryFilterParam.trim().isNotEmpty) {
      final filterQuery = buildNhentaiCategoryQueryFromParam(
        nhentaiCategoryFilterParam,
        preferredLanguage: preferredLanguage,
      );
      return [newKeyword, filterQuery]
          .where((element) => element.trim().isNotEmpty)
          .join(' ');
    }

    if (preferredLanguage != null) {
      return newKeyword.isEmpty
          ? "language:$preferredLanguage"
          : "$newKeyword language:$preferredLanguage";
    }
    return newKeyword;
  }

  void _onLanguagePresetSelected(String nextManual) {
    final nextKeyword = _buildSearchKeyword(
      controller.text,
      override: nextManual,
      useCustomOverride: true,
    );
    setState(() {
      _languageOverride = nextManual;
      keyword = nextKeyword;
    });
  }

  void _submitSearch(String input) {
    suggestionsController.suggestions.clear();
    suggestionsController.remove();
    HistoryManager.addSearchHistory(input);
    final newKeyword = _buildSearchKeyword(input);
    if (newKeyword == keyword) {
      return;
    }
    setState(() {
      keyword = newKeyword;
      if (sourceKey == "picacg") {
        selectedCategories = [];
      }
    });
  }

  Widget _buildGlassTextAction({
    required String text,
    required VoidCallback onTap,
    EdgeInsetsGeometry padding =
        const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
  }) {
    if (!enableLiquidGlassUi) {
      return TextButton(
        onPressed: onTap,
        child: Text(text),
      );
    }
    return GlassSurface(
      borderRadius: 16,
      onTap: onTap,
      padding: padding,
      child: Text(text),
    );
  }

  Widget _buildGlassIconAction({
    required IconData icon,
    required String tooltip,
    required VoidCallback onTap,
  }) {
    if (!enableLiquidGlassUi) {
      return Button.icon(
        icon: Icon(icon),
        onPressed: onTap,
      );
    }
    return GlassIconActionButton(
      icon: icon,
      tooltip: tooltip,
      onTap: onTap,
    );
  }

  @override
  Widget build(BuildContext context) {
    Widget trailing;
    final showCategoryFilterButton =
        sourceKey == "picacg" || sourceKey == "nhentai";
    if (context.width < 400) {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 为支持分类过滤的源添加分类过滤按钮
          if (showCategoryFilterButton)
            enableLiquidGlassUi
                ? _buildGlassTextAction(
                    text: "分类",
                    onTap: showCategoryFilter,
                    padding:
                        const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  )
                : Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Colors.grey.shade300),
                    ),
                    child: TextButton(
                      onPressed: showCategoryFilter,
                      style: TextButton.styleFrom(
                        foregroundColor: Colors.black,
                        padding:
                            const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      ),
                      child: const Text("分类"),
                    ),
                  ),
          if (showCategoryFilterButton) const SizedBox(width: 4),
          _buildGlassIconAction(
            icon: Icons.more_horiz,
            tooltip: "更多".tl,
            onTap: more,
          ),
        ],
      );
    } else {
      trailing = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // 为支持分类过滤的源添加分类过滤按钮
          if (showCategoryFilterButton)
            enableLiquidGlassUi
                ? _buildGlassTextAction(
                    text: "分类过滤",
                    onTap: showCategoryFilter,
                  )
                : Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      border: Border.all(color: Theme.of(context).colorScheme.onSurface, width: 1.5),
                    ),
                    child: TextButton(
                      onPressed: showCategoryFilter,
                      style: TextButton.styleFrom(
                        foregroundColor: Theme.of(context).colorScheme.onSurface,
                        padding:
                            const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                      ),
                      child: const Text("分类过滤"),
                    ),
                  ),
          if (showCategoryFilterButton) const SizedBox(width: 4),
          _buildGlassIconAction(
            icon: Icons.dataset_outlined,
            tooltip: "切换源".tl,
            onTap: changeSource,
          ),
          const SizedBox(
            width: 4,
          ),
          _buildGlassIconAction(
            icon: Icons.tune,
            tooltip: "搜索选项".tl,
            onTap: showSearchOptions,
          ),
        ],
      );
    }

    final searchBar = FloatingSearchBar(
      key: _searchBarKey,
      onSearch: _submitSearch,
      controller: controller,
      onChanged: onChanged,
      trailing: trailing,
    );
    final showLangBar = _supportsLanguageFilter;
    final extraHeaderHeight =
        showLangBar ? searchLanguagePresetBarHeight : 0.0;
    final baseHeader = context.width > 600
        ? Column(
            children: [
              const SizedBox(height: 36.0),
              Expanded(child: searchBar),
            ],
          )
        : searchBar;
    final headerChild = showLangBar
        ? Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(child: baseHeader),
              ValueListenableBuilder<TextEditingValue>(
                valueListenable: controller,
                builder: (context, textValue, _) {
                  final hasManualSyntax =
                      keywordHasExplicitLanguageFilter(textValue.text);
                  final effectiveLangValue = effectiveSearchLanguagePresetValue(
                    enableLanguageFilter: showLangBar,
                    manualLanguage: _languageOverride,
                    rawInput: textValue.text,
                  );
                  return SearchLanguagePresetBar(
                    effectiveValue: effectiveLangValue,
                    disabledByManualSyntax: hasManualSyntax,
                    onSelected: _onLanguagePresetSelected,
                    compact: true,
                  );
                },
              ),
            ],
          )
        : baseHeader;
    final searchBody = SearchResultScrollView(
      showFab: _showFab,
      onDismissSuggestions: () {
        if (suggestionsController.entry != null) {
          suggestionsController.remove();
        }
      },
      onShowFabChanged: (showFab) {
        setState(() {
          _showFab = showFab;
        });
      },
      child: _SearchPageComicList(
        keyword: keyword,
        sourceKey: sourceKey,
        key: Key(keyword +
            options.toString() +
            sourceKey +
            selectedCategories.toString()),
        header: SearchResultHeaderSliver(
          width: context.width,
          showFab: _showFab,
          useMouseScroll: SmoothScrollProvider.isMouseScroll,
          extraHeight: extraHeaderHeight,
          child: headerChild,
        ),
        options: options,
        selectedCategories: selectedCategories,
      ),
    );

    if (App.isFluent) {
      return fluent.ScaffoldPage(
        content: searchBody,
      );
    }
    return Scaffold(
      floatingActionButton: _showFab
          ? enableLiquidGlassUi
              ? GlassIconActionButton(
                  icon: Icons.search,
                  tooltip: "搜索".tl,
                  onTap: () => _submitSearch(controller.text),
                  size: 56,
                )
              : FloatingActionButton(
                  child: const Icon(Icons.search),
                  onPressed: () => _submitSearch(controller.text),
                )
          : null,
      body: searchBody,
    );
  }

  void more() {
    showMenu(
      context: context,
      elevation: 2,
      color: context.colorScheme.surface,
      position: RelativeRect.fromLTRB(
        MediaQuery.of(context).size.width - 48,
        56,
        0,
        0,
      ),
      items: [
        PopupMenuItem(
          value: 0,
          child: Text("切换源".tl),
        ),
        PopupMenuItem(
          value: 1,
          child: Text("搜索选项".tl),
        ),
      ],
    ).then((value) {
      if (value == 0) {
        changeSource();
      } else if (value == 1) {
        showSearchOptions();
      }
    });
  }

  void changeSource() {
    var sources =
        ComicSource.sources.where((e) => e.searchPageData != null).toList();
    String? sourceKey = this.sourceKey;
    showDialog(
      useSafeArea: false,
      context: context,
      builder: (context) {
        return StatefulBuilder(builder: (context, setState) {
          return ContentDialog(
            title: "切换源".tl,
            content: RadioGroup<String>(
              groupValue: sourceKey,
              onChanged: (value) => setState(() => sourceKey = value),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (int i = 0; i < sources.length; i += 2)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        SizedBox(
                          width: 180,
                          child: RadioListTile<String>(
                            title: Text(sources[i].name),
                            value: sources[i].key,
                          ),
                        ),
                        if (i + 1 < sources.length)
                          SizedBox(
                            width: 180,
                            child: RadioListTile<String>(
                              title: Text(sources[i + 1].name),
                              value: sources[i + 1].key,
                            ),
                          ),
                      ],
                    )
                ],
              ),
            ),
            actions: [
              Button.filled(
                child: Text("确认".tl),
                onPressed: () {
                  if (sourceKey != null) {
                    context.pop();
                    var searchData =
                        ComicSource.find(sourceKey!)!.searchPageData!;
                    options = (searchData.searchOptions ?? [])
                        .map((e) => e.defaultValue)
                        .toList();
                    if (searchData.overrideSearchResultBuilder != null) {
                      this.context.off(() {
                        return SearchResultPage(
                          keyword: controller.text.trim(),
                          options: options,
                          sourceKey: sourceKey!,
                          languageOverride: null,
                        );
                      });
                    } else {
                      this.setState(() {
                        this.sourceKey = sourceKey!;
                        _languageOverride = null;
                        selectedCategories = [];
                        nhentaiCategoryFilterParam = '';
                        keyword = _buildSearchKeyword(controller.text);
                      });
                    }
                  }
                },
              )
            ],
          );
        });
      },
    );
  }

  void showCategoryFilter() {
    if (sourceKey == "nhentai") {
      showDialog(
        context: context,
        builder: (context) => NhentaiCategoryFilterDialog(
          initialParam: nhentaiCategoryFilterParam,
          onConfirm: (nextParam) {
            setState(() {
              nhentaiCategoryFilterParam = nextParam;
              keyword = _buildSearchKeyword(controller.text);
            });
          },
        ),
      );
      return;
    }

    showDialog(
      context: context,
      builder: (context) => CategorySelectorDialog(
        categories: const [
          "嗶咔漢化",
          "全彩",
          "長篇",
          "同人",
          "短篇",
          "圓神領域",
          "碧藍幻想",
          "CG雜圖",
          "英語 ENG",
          "生肉",
          "純愛",
          "百合花園",
          "耽美花園",
          "偽娘哲學",
          "後宮閃光",
          "扶他樂園",
          "單行本",
          "姐姐系",
          "妹妹系",
          "SM",
          "性轉換",
          "足の恋",
          "人妻",
          "NTR",
          "強暴",
          "非人類",
          "艦隊收藏",
          "Love Live",
          "SAO 刀劍神域",
          "Fate",
          "東方",
          "WEBTOON",
          "禁書目錄",
          "歐美",
          "Cosplay",
          "重口地帶"
        ],
        initialSelectedCategories: selectedCategories,
        onCategoriesSelected: (newSelectedCategories) {
          setState(() {
            selectedCategories = newSelectedCategories;
          });
        },
      ),
    );
  }

  void showSearchOptions() {
    showDialog(
      context: context,
      useSafeArea: false,
      builder: (context) => _SearchOptions(
        current: options,
        sourceKey: sourceKey,
        languageOverride: _languageOverride,
        rawInput: controller.text,
        onChanged: (options, nextLanguage) {
          setState(() {
            this.options = options;
            if (nextLanguage != _languageOverride) {
              _languageOverride = nextLanguage;
              keyword = _buildSearchKeyword(controller.text);
            }
          });
        },
      ),
    );
  }
}

class _SuggestionsController {
  _SuggestionsState? _state;

  final TextEditingController controller;

  OverlayEntry? entry;

  void updateWidget() {
    _state?.update();
  }

  void remove() {
    entry?.remove();
    entry?.dispose();
    entry = null;
  }

  var suggestions = <Pair<String, TranslationType>>[];

  void findSuggestions() {
    final input = controller.text;
    final text = input.substring(input.lastIndexOf(' ') + 1);
    var suggestions = this.suggestions;

    suggestions.clear();

    appendTagSuggestions(text, suggestions);
  }

  _SuggestionsController(this.controller);
}

class _Suggestions extends StatefulWidget {
  const _Suggestions({required this.controller});

  final _SuggestionsController controller;

  @override
  State<_Suggestions> createState() => _SuggestionsState();
}

class _SuggestionsState extends State<_Suggestions> {
  void update() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    if (widget.controller._state == this) widget.controller._state = null;
    super.dispose();
  }

  @override
  void initState() {
    widget.controller._state = this;
    super.initState();
  }

  @override
  void didUpdateWidget(covariant _Suggestions oldWidget) {
    if (oldWidget.controller != widget.controller) {
      oldWidget.controller._state = null;
      widget.controller._state = this;
    }
    super.didUpdateWidget(oldWidget);
  }

  @override
  Widget build(BuildContext context) {
    return buildSuggestions(context);
  }

  Widget buildSuggestions(BuildContext context) {
    bool showTranslation = App.locale.languageCode == "zh";

    return SearchSuggestionList(
      headerLabel: "建议".tl,
      reserveKeyboardInset: true,
      onClose: () {
        widget.controller.suggestions.clear();
        widget.controller.remove();
      },
      itemCount: widget.controller.suggestions.length,
      itemBuilder: (context, index) {
        final value = widget.controller.suggestions[index];
        return SearchSuggestionTile(
          tag: value.left,
          type: value.right,
          showTranslation: showTranslation,
          onTap: () => onSelected(value.left, value.right),
        );
      },
    );
  }

  void onSelected(String text, TranslationType? type) {
    var controller = widget.controller.controller;
    var words = controller.text.split(" ");
    if (words.length >= 2 &&
        matchesTag("${words[words.length - 2]} ${words[words.length - 1]}", text,
            text.translateTagsToCN)) {
      controller.text = controller.text.replaceLast(
          "${words[words.length - 2]} ${words[words.length - 1]}", "");
    } else {
      controller.text =
          controller.text.replaceLast(words[words.length - 1], "");
    }
    if (type != null) {
      controller.text += "${type.name}:$text ";
    } else {
      controller.text += "$text ";
    }
    controller.selection = TextSelection.collapsed(
      offset: controller.text.length,
    );
    widget.controller.suggestions.clear();
    widget.controller.remove();
  }
}

class _SearchOptions extends StatefulWidget {
  const _SearchOptions({
    required this.current,
    required this.sourceKey,
    required this.onChanged,
    this.languageOverride,
    this.rawInput = '',
  });

  final List<String> current;

  final String sourceKey;

  final String? languageOverride;

  final String rawInput;

  final void Function(List<String>, String?) onChanged;

  @override
  State<_SearchOptions> createState() => _SearchOptionsState();
}

class _SearchOptionsState extends State<_SearchOptions> {
  late SearchPageData data;

  var options = <String>[];
  String? _languageOverride;

  @override
  void initState() {
    data = ComicSource.find(widget.sourceKey)!.searchPageData!;
    options = widget.sourceKey == 'ehentai'
        ? List<String>.of(widget.current)
        : widget.current;
    _languageOverride = widget.languageOverride;
    if (data.searchOptions != null &&
        options.length != data.searchOptions!.length) {
      options = data.searchOptions!.map((e) => e.defaultValue).toList();
    }
    super.initState();
  }

  @override
  Widget build(BuildContext context) {
    return ContentDialog(
      title: "搜索选项".tl,
      content: buildSearchOptions(context),
      actions: [
        Button.filled(
          child: Text("确认".tl),
          onPressed: () {
            context.pop();
            widget.onChanged(options, _languageOverride);
          },
        )
      ],
    );
  }

  Widget _buildOptionChip(BuildContext context, int index, MapEntry<String, String> e) {
    final multiSelect = widget.sourceKey == 'ehentai' &&
        data.searchOptions![index].type == 'multi-select';
    final selectedValues = <String>[];
    if (multiSelect) {
      final value = jsonDecode(options[index]);
      selectedValues.addAll(value is List
          ? value.map((e) => e.toString())
          : [value.toString()]);
    }
    final selected = multiSelect
        ? selectedValues.contains(e.key)
        : options[index] == e.key;
    return InkWell(
      onTap: () {
        setState(() {
          if (multiSelect) {
            if (selected) {
              selectedValues.remove(e.key);
            } else {
              selectedValues.add(e.key);
            }
            options[index] = jsonEncode(selectedValues);
          } else {
            options[index] = e.key;
          }
        });
      },
      borderRadius: BorderRadius.circular(8),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 180),
        decoration: BoxDecoration(
          color: selected
              ? context.colorScheme.primaryContainer
              : context.colorScheme.primaryContainer.withValues(alpha: 0.2),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Text(e.value.tl),
        ),
      ),
    );
  }

  Widget buildSearchOptions(BuildContext context) {
    var children = <Widget>[];
    if (data.customOptionsBuilder != null) {
      children.add(
        data.customOptionsBuilder!(context, options, (options) {
          this.options = options;
        }),
      );
    } else {
      final searchOptions = data.searchOptions ?? <SearchOptions>[];
      for (int i = 0; i < searchOptions.length; i++) {
        final option = searchOptions[i];
        // 启用统一语言预设栏时，无条件隐藏源自带的重复「语言」选项，防止双语言控件打架。
        if (data.enableLanguageFilter &&
            (option.label == "语言" ||
                option.label.toLowerCase() == "language")) {
          continue;
        }
        final optionContent = Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ListTile(
              title: Text(option.label),
            ),
            if (widget.sourceKey == 'ehentai' && option.type == 'dropdown')
              Select(
                current: option.options[options[i]]?.tl,
                values: option.options.values.map((e) => e.tl).toList(),
                onTap: (index) {
                  setState(() {
                    options[i] = option.options.keys.elementAt(index);
                  });
                },
                minWidth: 96,
              ).paddingHorizontal(16)
            else
              Wrap(
                runSpacing: 8,
                spacing: 8,
                children: option.options.entries
                    .map((e) => _buildOptionChip(context, i, e))
                    .toList(),
              ).paddingHorizontal(16),
          ],
        );
        children.add(optionContent);
      }
    }
    if (data.enableLanguageFilter) {
      final hasManualSyntax = keywordHasExplicitLanguageFilter(widget.rawInput);
      children.add(
        SearchLanguagePresetBar(
          effectiveValue: effectiveSearchLanguagePresetValue(
            enableLanguageFilter: true,
            manualLanguage: _languageOverride,
            rawInput: widget.rawInput,
          ),
          disabledByManualSyntax: hasManualSyntax,
          onSelected: (next) {
            setState(() {
              _languageOverride = next;
            });
          },
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: children,
    ).paddingBottom(12);
  }
}
