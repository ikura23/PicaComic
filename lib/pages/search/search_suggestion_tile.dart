import 'package:flutter/material.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/utils/tags_translation.dart';
import 'package:pica_comic/utils/translations.dart';

/// Localized label for the small namespace pill shown on a search suggestion.
String localizedSearchSuggestionCategory(
  TranslationType type, {
  Locale? locale,
}) {
  final effectiveLocale = locale ?? App.locale;
  if (effectiveLocale.languageCode == 'zh') {
    final translations = effectiveLocale.countryCode == 'TW'
        ? TagsTranslation.tagsCategoryTranslationsTW
        : TagsTranslation.tagsCategoryTranslationsCN;
    return translations[type.name] ?? type.name;
  }
  final name = type.name;
  if (name.isEmpty) return name;
  return '${name[0].toUpperCase()}${name.substring(1)}';
}

/// Compact Material 3 bilingual suggestion row used by search pages.
///
/// The original tag is constrained so long English tags wrap or ellipsize
/// instead of pushing into the category pill; the translated tag sits below
/// it and the pill is kept at the trailing edge.
class SearchSuggestionTile extends StatelessWidget {
  const SearchSuggestionTile({
    super.key,
    required this.tag,
    required this.type,
    required this.onTap,
    this.showTranslation = true,
    this.locale,
  });

  final String tag;
  final TranslationType type;
  final VoidCallback onTap;
  final bool showTranslation;
  final Locale? locale;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final effectiveLocale = locale ?? App.locale;
    final translation =
        TagsTranslation.translationTagWithNamespace(tag, type.name);
    final normalizedTag = tag.trim().toLowerCase();
    final normalizedTranslation = translation.trim().toLowerCase();
    final showSubtitle = showTranslation &&
        normalizedTranslation.isNotEmpty &&
        normalizedTranslation != normalizedTag;
    final categoryLabel = localizedSearchSuggestionCategory(
      type,
      locale: effectiveLocale,
    );
    final titleStyle = theme.textTheme.bodyLarge?.copyWith(
          fontWeight: FontWeight.w500,
          height: 1.25,
        ) ??
        const TextStyle(
          fontSize: 16,
          fontWeight: FontWeight.w500,
          height: 1.25,
        );
    final subtitleStyle = theme.textTheme.bodySmall?.copyWith(
          color: colorScheme.onSurfaceVariant,
          height: 1.3,
        ) ??
        TextStyle(
          fontSize: 12,
          color: colorScheme.onSurfaceVariant,
          height: 1.3,
        );

    return Semantics(
      button: true,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        tag,
                        style: titleStyle,
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      if (showSubtitle) ...[
                        const SizedBox(height: 2),
                        Text(
                          translation,
                          style: subtitleStyle,
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ],
                    ],
                  ),
                ),
                const SizedBox(width: 8),
                _SuggestionCategoryPill(
                  label: categoryLabel,
                  colorScheme: colorScheme,
                  textTheme: theme.textTheme,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SuggestionCategoryPill extends StatelessWidget {
  const _SuggestionCategoryPill({
    required this.label,
    required this.colorScheme,
    required this.textTheme,
  });

  final String label;
  final ColorScheme colorScheme;
  final TextTheme textTheme;

  @override
  Widget build(BuildContext context) {
    final labelStyle = (textTheme.labelSmall ?? const TextStyle(fontSize: 11))
        .copyWith(
      color: colorScheme.onSecondaryContainer,
      fontWeight: FontWeight.w600,
      letterSpacing: 0.1,
      height: 1.1,
    );
    return Container(
      constraints: const BoxConstraints(maxWidth: 104),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: colorScheme.secondaryContainer,
        borderRadius: BorderRadius.circular(999),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        softWrap: false,
        style: labelStyle,
      ),
    );
  }
}

/// Shared suggestion list with a compact header and bottom clearance for the
/// floating search action button and/or an on-screen keyboard.
class SearchSuggestionList extends StatelessWidget {
  const SearchSuggestionList({
    super.key,
    required this.itemCount,
    required this.itemBuilder,
    this.onClose,
    this.headerLabel,
    this.reserveBottomForFab = false,
    this.reserveKeyboardInset = false,
    this.fabClearance = 88,
  });

  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;
  final VoidCallback? onClose;
  final String? headerLabel;
  final bool reserveBottomForFab;
  final bool reserveKeyboardInset;
  final double fabClearance;

  double _bottomPadding(BuildContext context) {
    final mediaQuery = MediaQuery.of(context);
    var bottom = mediaQuery.padding.bottom + 12;
    if (reserveKeyboardInset) {
      bottom += mediaQuery.viewInsets.bottom;
    }
    if (reserveBottomForFab) {
      bottom += fabClearance;
    }
    return bottom;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final showHeader = headerLabel != null || onClose != null;
    final header = showHeader
        ? Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
            child: Row(
              children: [
                if (headerLabel != null) ...[
                  Icon(
                    Icons.lightbulb_outline_rounded,
                    size: 18,
                    color: colorScheme.primary,
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      headerLabel!,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.titleSmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ] else
                  const Spacer(),
                if (onClose != null)
                  IconButton(
                    tooltip: '关闭'.tl,
                    icon: const Icon(Icons.close_rounded, size: 20),
                    visualDensity: VisualDensity.compact,
                    padding: EdgeInsets.zero,
                    constraints: const BoxConstraints(
                      minWidth: 36,
                      minHeight: 36,
                    ),
                    onPressed: onClose,
                  ),
              ],
            ),
          )
        : null;

    return Column(
      children: [
        if (header != null) header,
        Expanded(
          child: ListView.builder(
            padding: EdgeInsets.fromLTRB(8, 2, 8, _bottomPadding(context)),
            itemCount: itemCount,
            itemBuilder: itemBuilder,
          ),
        ),
      ],
    );
  }
}
