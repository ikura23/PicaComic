import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/utils/translations.dart';

const int episodeCollapsedLimit = 20;

int episodeIndexForDisplay(
  int displayIndex,
  int length, {
  required bool reverseOrder,
}) {
  return reverseOrder ? length - displayIndex - 1 : displayIndex;
}

int episodeNumberForIndex(int episodeIndex, {int baseOffset = 0}) {
  return baseOffset + episodeIndex + 1;
}

int visibleEpisodeCount(
  int total, {
  required bool showFull,
  int collapsedLimit = episodeCollapsedLimit,
}) {
  return showFull ? total : math.min(total, collapsedLimit);
}

bool shouldShowFullEpisodeButton(int total, bool showFull) {
  return total > episodeCollapsedLimit && !showFull;
}

int groupedEpisodeOffset(
  Map<String, List<String>> groupedEps,
  List<String> groupNames,
  int groupIndex,
) {
  var offset = 0;
  for (var j = 0; j < groupIndex; j++) {
    offset += groupedEps[groupNames[j]]!.length;
  }
  return offset;
}

class EpisodeGridSliver extends StatelessWidget {
  const EpisodeGridSliver({
    super.key,
    required this.titles,
    required this.reverseOrder,
    required this.readEpisodes,
    required this.selectingReadEps,
    required this.selectedReadEps,
    required this.showFull,
    required this.onSelectionChanged,
    required this.onEpisodeTap,
    this.baseOffset = 0,
    this.collapsedLimit = episodeCollapsedLimit,
  });

  final List<String> titles;
  final int baseOffset;
  final bool reverseOrder;
  final Set<int> readEpisodes;
  final bool selectingReadEps;
  final Set<int> selectedReadEps;
  final bool showFull;
  final int collapsedLimit;
  final VoidCallback onSelectionChanged;
  final void Function(int episodeIndex, int episodeNumber) onEpisodeTap;

  @override
  Widget build(BuildContext context) {
    final colorScheme = Theme.of(context).colorScheme;
    final length = visibleEpisodeCount(
      titles.length,
      showFull: showFull,
      collapsedLimit: collapsedLimit,
    );
    return SliverPadding(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      sliver: SliverGrid(
        delegate: SliverChildBuilderDelegate(childCount: length, (context, i) {
          final episodeIndex = episodeIndexForDisplay(
            i,
            titles.length,
            reverseOrder: reverseOrder,
          );
          final epNumber = episodeNumberForIndex(
            episodeIndex,
            baseOffset: baseOffset,
          );
          final visited = readEpisodes.contains(epNumber);
          final isSelected =
              selectingReadEps && selectedReadEps.contains(epNumber);
          return Padding(
            padding: const EdgeInsets.fromLTRB(8, 4, 8, 4),
            child: InkWell(
              borderRadius: const BorderRadius.all(Radius.circular(16)),
              child: Material(
                elevation: isSelected ? 0 : 5,
                color: isSelected
                    ? colorScheme.primaryContainer
                    : colorScheme.surface,
                surfaceTintColor: colorScheme.surfaceTint,
                shape: RoundedRectangleBorder(
                  borderRadius: const BorderRadius.all(Radius.circular(12)),
                  side: isSelected
                      ? BorderSide(color: colorScheme.primary, width: 1.5)
                      : BorderSide.none,
                ),
                shadowColor: Colors.transparent,
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  child: Center(
                    child: Text(
                      titles[episodeIndex],
                      maxLines: 1,
                      textAlign: TextAlign.center,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: isSelected
                            ? colorScheme.onPrimaryContainer
                            : (visited ? colorScheme.outline : null),
                      ),
                    ),
                  ),
                ),
              ),
              onTap: () {
                if (selectingReadEps) {
                  if (selectedReadEps.contains(epNumber)) {
                    selectedReadEps.remove(epNumber);
                  } else {
                    selectedReadEps.add(epNumber);
                  }
                  onSelectionChanged();
                } else {
                  onEpisodeTap(episodeIndex, epNumber);
                }
              },
            ),
          );
        }),
        gridDelegate: const SliverGridDelegateWithFixedHeight(
            maxCrossAxisExtent: 200, itemHeight: 48),
      ),
    );
  }
}

class EpisodeShowAllButton extends StatelessWidget {
  const EpisodeShowAllButton({
    super.key,
    required this.total,
    required this.onPressed,
  });

  final int total;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: FilledButton.tonal(
        style: ButtonStyle(
          shape: WidgetStateProperty.all(const RoundedRectangleBorder(
              borderRadius: BorderRadius.all(Radius.circular(8)))),
        ),
        onPressed: onPressed,
        child: Text("${"显示全部".tl} ($total)"),
      ),
    );
  }
}
