import 'dart:math';

import 'package:flutter/material.dart';

const double searchResultHeaderWideHeight = 96.0;
const double searchResultHeaderNarrowHeight = 60.0;

double searchResultHeaderHeight(double width) {
  return width > 600
      ? searchResultHeaderWideHeight
      : searchResultHeaderNarrowHeight;
}

/// Keeps the fixed search header usable when the system font scale grows.
double searchResultHeaderHeightFor(
  BuildContext context,
  double width, {
  double extraHeight = 0.0,
}) {
  final baseHeight = searchResultHeaderHeight(width) + extraHeight;
  final scaledBodyFont = MediaQuery.textScalerOf(context).scale(16);
  if (scaledBodyFont <= 16) {
    return baseHeight;
  }
  return baseHeight + (scaledBodyFont - 16) * 1.5;
}

bool searchFabVisibleForScrollDelta(double? scrollDelta) {
  return (scrollDelta ?? 0) < 0;
}

class SearchResultHeaderSliver extends StatelessWidget {
  const SearchResultHeaderSliver({
    super.key,
    required this.width,
    required this.showFab,
    required this.useMouseScroll,
    required this.child,
    this.extraHeight = 0.0,
  });

  final double width;
  final bool showFab;
  final bool useMouseScroll;
  final Widget child;
  final double extraHeight;

  @override
  Widget build(BuildContext context) {
    final height = searchResultHeaderHeightFor(
      context,
      width,
      extraHeight: extraHeight,
    );
    return SliverPersistentHeader(
      pinned: showFab && useMouseScroll,
      floating: !useMouseScroll,
      delegate: _SearchResultHeaderDelegate(
        minHeight: height,
        maxHeight: height,
        child: child,
      ),
    );
  }
}

class _SearchResultHeaderDelegate extends SliverPersistentHeaderDelegate {
  _SearchResultHeaderDelegate({
    required this.child,
    required this.maxHeight,
    required this.minHeight,
  });

  final double minHeight;
  final double maxHeight;
  final Widget child;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox.expand(
      child: child,
    );
  }

  @override
  double get maxExtent => max(maxHeight, minHeight);

  @override
  double get minExtent => min(maxHeight, minHeight);

  @override
  bool shouldRebuild(SliverPersistentHeaderDelegate oldDelegate) {
    return oldDelegate is! _SearchResultHeaderDelegate ||
        maxHeight != oldDelegate.maxHeight ||
        minHeight != oldDelegate.minHeight ||
        child != oldDelegate.child;
  }
}

class SearchResultScrollView extends StatefulWidget {
  const SearchResultScrollView({
    super.key,
    required this.child,
    required this.showFab,
    required this.onShowFabChanged,
    required this.onDismissSuggestions,
  });

  final Widget child;
  final bool showFab;
  final ValueChanged<bool> onShowFabChanged;
  final VoidCallback onDismissSuggestions;

  @override
  State<SearchResultScrollView> createState() => _SearchResultScrollViewState();
}

class _SearchResultScrollViewState extends State<SearchResultScrollView> {
  late bool _showFab;

  @override
  void initState() {
    super.initState();
    _showFab = widget.showFab;
  }

  @override
  void didUpdateWidget(covariant SearchResultScrollView oldWidget) {
    super.didUpdateWidget(oldWidget);
    _showFab = widget.showFab;
  }

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollUpdateNotification>(
      onNotification: (notification) {
        widget.onDismissSuggestions();
        final nextShowFab = searchFabVisibleForScrollDelta(
          notification.scrollDelta,
        );
        final previousShowFab = _showFab;
        _showFab = nextShowFab;
        if (_showFab == previousShowFab) return true;
        widget.onShowFabChanged(_showFab);
        return false;
      },
      child: widget.child,
    );
  }
}
