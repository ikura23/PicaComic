import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/utils/translations.dart';

/// 显式“本次不限语言”的覆盖值，用于区分“未手动选择（跟随全局设置）”(`null`)。
const String kSearchLanguageUnlimited = '';

/// 搜索语言预设顺序与展示文案（统一用于搜索页与结果页）。
const List<({String value, String label})> kSearchLanguagePresets = [
  (value: kSearchLanguageUnlimited, label: '不限'),
  (value: 'chinese', label: '中文'),
  (value: 'japanese', label: '日语'),
  (value: 'english', label: '英语'),
];

/// 结果页展示紧凑语言预设栏时追加的头部高度。
const double searchLanguagePresetBarHeight = 40.0;

final RegExp _explicitLanguageTokenPattern = RegExp(
  r'(^|\s)-?language:',
  caseSensitive: false,
);

/// 读取全局“自动添加语言筛选”配置（`appdata.settings[69]`），不修改全局偏好。
String? globalAutoSearchLanguage() {
  if (appdata.settings.length <= 69) return null;
  final lang = int.tryParse(appdata.settings[69]) ?? 0;
  if (lang < 1 || lang > 3) return null;
  return const ['chinese', 'english', 'japanese'][lang - 1];
}

/// 判断用户手动输入的关键词中是否已包含语言搜索语法（如 `language:chinese`、`-language:japanese`、`language:"chinese"$`）。
bool keywordHasExplicitLanguageFilter(String keyword) {
  return _explicitLanguageTokenPattern.hasMatch(keyword);
}

/// 解析本次查询实际生效的预设语言：
/// - `manualLanguage == null`：未手动选择，跟随全局设置；
/// - `manualLanguage == ''`：手动选择“不限”或取消已选语言，仅本次不自动追加语言条件；
/// - 其余非空字符串：使用用户本次选中的预设语言。
String? resolveEffectiveSearchLanguage({
  required bool enableLanguageFilter,
  required String? manualLanguage,
}) {
  if (!enableLanguageFilter) return null;
  if (manualLanguage != null) {
    final normalized = manualLanguage.trim();
    return normalized.isEmpty ? null : normalized;
  }
  return globalAutoSearchLanguage();
}

/// 返回界面上应当高亮的预设项值：
/// - 若用户输入已包含手输 `language:` 语法，则返回 `null`（不显示与手输冲突的预设高亮）；
/// - 否则无生效语言时高亮“不限”。
String? effectiveSearchLanguagePresetValue({
  required bool enableLanguageFilter,
  required String? manualLanguage,
  String rawInput = '',
}) {
  if (keywordHasExplicitLanguageFilter(rawInput)) {
    return null;
  }
  return resolveEffectiveSearchLanguage(
        enableLanguageFilter: enableLanguageFilter,
        manualLanguage: manualLanguage,
      ) ??
      kSearchLanguageUnlimited;
}

/// 计算点击某一语言预设芯片后的新单次覆盖值：
/// - 点击“不限”：设为本次显式不限；
/// - 再次点击当前已选语言：取消并设为本次显式不限；
/// - 点击其他语言：切换至该语言。
String nextManualSearchLanguage({
  required String? currentEffectiveValue,
  required String tappedValue,
}) {
  if (tappedValue == kSearchLanguageUnlimited ||
      tappedValue == currentEffectiveValue) {
    return kSearchLanguageUnlimited;
  }
  return tappedValue;
}

/// 按当前语言预设合成发往漫画源的查询关键词（不修改输入框原文，并完整保留手输高级语法）。
String composeSearchKeywordWithLanguage({
  required String rawInput,
  required bool enableLanguageFilter,
  required String? manualLanguage,
}) {
  final trimmed = rawInput.trim();
  if (!enableLanguageFilter || keywordHasExplicitLanguageFilter(trimmed)) {
    return trimmed;
  }
  final effectiveLanguage = resolveEffectiveSearchLanguage(
    enableLanguageFilter: enableLanguageFilter,
    manualLanguage: manualLanguage,
  );
  if (effectiveLanguage == null) {
    return trimmed;
  }
  return trimmed.isEmpty
      ? 'language:$effectiveLanguage'
      : '$trimmed language:$effectiveLanguage';
}

/// 搜索页与结果页共用的语言预设标签栏（不限 / 中文 / 日语 / 英语，高亮实际生效项）。
class SearchLanguagePresetBar extends StatelessWidget {
  const SearchLanguagePresetBar({
    super.key,
    required this.effectiveValue,
    required this.onSelected,
    this.showLabel = true,
    this.compact = false,
    this.disabledByManualSyntax = false,
    this.padding,
  });

  /// 当前实际生效的语言预设值；为 `null` 表示由输入框内手输 `language:` 语法接管，不冲突高亮。
  final String? effectiveValue;
  final ValueChanged<String> onSelected;
  final bool showLabel;
  final bool compact;
  final bool disabledByManualSyntax;
  final EdgeInsetsGeometry? padding;

  @override
  Widget build(BuildContext context) {
    final chips = kSearchLanguagePresets.map((preset) {
      final isSelected =
          !disabledByManualSyntax && effectiveValue == preset.value;
      return OptionChip(
        key: ValueKey('search_lang_chip_${preset.value.isEmpty ? 'any' : preset.value}'),
        text: preset.label.tl,
        isSelected: isSelected,
        onTap: () {
          // 存在手输高级语言语法时保持以手输语法为准，避免点击预设产生与请求冲突的假高亮。
          if (disabledByManualSyntax) return;
          onSelected(
            nextManualSearchLanguage(
              currentEffectiveValue: effectiveValue,
              tappedValue: preset.value,
            ),
          );
        },
      );
    }).toList(growable: false);

    Widget wrapDisabled(Widget child) {
      if (!disabledByManualSyntax) return child;
      return Opacity(opacity: 0.5, child: child);
    }

    if (compact) {
      return Padding(
        padding: padding ?? const EdgeInsets.symmetric(horizontal: 12),
        child: SizedBox(
          height: searchLanguagePresetBarHeight,
          child: SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: wrapDisabled(
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (showLabel) ...[
                    Text('语言'.tl),
                    const SizedBox(width: 8),
                  ],
                  for (var i = 0; i < chips.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    chips[i],
                  ],
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Padding(
      padding: padding ?? const EdgeInsets.only(top: 8, left: 16, right: 16),
      child: wrapDisabled(
        Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (showLabel)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text('语言'.tl),
              ),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: chips,
            ),
          ],
        ),
      ),
    );
  }
}
