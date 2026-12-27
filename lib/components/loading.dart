part of 'components.dart';

class NetworkError extends StatelessWidget {
  const NetworkError({
    super.key,
    required this.message,
    this.retry,
    this.withAppbar = true,
    this.buttonText,
    this.onCopyRepairComplete,
  });

  final String message;

  final void Function()? retry;

  final bool withAppbar;

  final String? buttonText;

  final VoidCallback? onCopyRepairComplete;

  @override
  Widget build(BuildContext context) {
    final isCopy210 = message.contains('Invalid status code: 210') ||
        RegExp(r'"code"\s*:\s*210(?!\d)').hasMatch(message);
    final isCopyReLoginFailure = message == copyMangaReLoginFailedMessage;
    final copySource = ComicSource.find('copy_manga');
    final clearSetting = copySource?.veneraSettings['clear_device_info'];
    final canRepair = clearSetting is Map &&
        clearSetting['type'] == 'callback';
    final showCopyRepair = (isCopy210 || isCopyReLoginFailure) && canRepair;
    var cfe = showCopyRepair ? null : CloudflareException.fromString(message);
    final displayMessage = isCopy210 && showCopyRepair
        ? "拷贝漫画版本认证\n"
        : isCopyReLoginFailure
            ? "登录已过期且自动重登失败，请重新登录账号。"
            : cfe == null
                ? formatDisplayErrorMessage(message)
                : "需要进行Cloudflare验证".tl;
    void Function()? effectiveRetry = retry;
    String? effectiveButtonText = buttonText;
    if (showCopyRepair) {
      effectiveButtonText = "修复".tl;
      effectiveRetry = () async {
        try {
          onCopyRepairComplete?.call();
          await JsEngine().runCode(
            'ComicSource.sources["copy_manga"].settings["clear_device_info"].callback()',
            'copy_manga_clear_device_info',
          );
          final source = copySource;
          if (source != null && source.isLogin) {
            final success = await source.reLogin();
            if (!success) {
              showToast(message: "重新登录失败".tl);
              return;
            }
            StateController.findOrNull(tag: "me_page_accounts")?.update();
            final favoriteTitle = source.favoriteData?.title;
            if (favoriteTitle != null) {
              StateController.findOrNull<ComicsPageLogic>(
                tag: "Network Comics Page: $favoriteTitle",
              )?.refresh();
            }
          }
          retry?.call();
        } catch (e, s) {
          log("$e\n$s", "Comic source settings", LogLevel.error);
          showToast(message: e.toString());
        }
      };
    }
    final cs = Theme.of(context).colorScheme;
    final isEmptyStateHint = displayMessage.contains('没有探索页面') ||
        displayMessage.contains('请添加一些源');
    final isNetworkHint = displayMessage.contains('超时') ||
        displayMessage.contains('连不上') ||
        displayMessage.contains('代理') ||
        displayMessage.contains('网络');

    Widget body = Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 340),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
              Container(
                width: 56,
                height: 56,
                decoration: BoxDecoration(
                  color: cs.surfaceContainerHighest.withValues(alpha: 0.72),
                  shape: BoxShape.circle,
                ),
                child: Icon(
                  cfe != null
                      ? Icons.verified_user_outlined
                      : isEmptyStateHint
                          ? Icons.explore_outlined
                          : Icons.cloud_off_rounded,
                  size: 28,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 14),
              if (!isEmptyStateHint) ...[
                Text(
                  displayMessage.contains('EH 已封禁当前 IP')
                      ? '当前 IP 被封禁'
                      : cfe != null ? "需要完成安全验证".tl : "暂时连不上".tl,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: cs.onSurface,
                      ),
                ),
                const SizedBox(height: 6),
              ],
              Text(
                displayMessage,
                textAlign: TextAlign.center,
                maxLines: 4,
                style: TextStyle(
                  fontSize: 13.5,
                  height: 1.5,
                  color: cs.onSurfaceVariant,
                ),
              ),
              const SizedBox(height: 18),
              if (effectiveRetry != null)
                Wrap(
                  spacing: 10,
                  runSpacing: 8,
                  alignment: WrapAlignment.center,
                  children: [
                    if (cfe != null)
                      FilledButton.tonal(
                        onPressed: () => passCloudflare(
                          CloudflareException.fromString(message)!,
                          effectiveRetry!,
                        ),
                        child: Text('继续验证'.tl),
                      )
                    else
                      FilledButton.tonalIcon(
                        onPressed: effectiveRetry,
                        icon: const Icon(Icons.refresh_rounded, size: 18),
                        label: Text(effectiveButtonText ?? '重试'.tl),
                      ),
                    if (isNetworkHint && cfe == null)
                      OutlinedButton.icon(
                        onPressed: () =>
                            App.globalTo(() => const SettingsPage(initialPage: 7)),
                        icon: const Icon(Icons.tune_rounded, size: 17),
                        label: Text('网络设置'.tl),
                      ),
                  ],
                ),
              if (!isEmptyStateHint) ...[
                const SizedBox(height: 12),
                TextButton(
                  style: TextButton.styleFrom(
                    foregroundColor: cs.outline,
                    textStyle: const TextStyle(fontSize: 12),
                  ),
                  onPressed: () {
                    saveFile(
                      data: utf8.encode(LogManager().toString()),
                      filename: 'log.txt',
                    );
                  },
                  child: Text("导出日志".tl),
                ),
              ],
              ],
            ),
          ),
        ),
      ),
    );
    if (withAppbar) {
      body = Column(
        children: [
          const Appbar(title: Text("")),
          Expanded(
            child: body,
          )
        ],
      );
    }
    return Material(
      color: cs.surface,
      child: body,
    );
  }
}

class ListLoadingIndicator extends StatelessWidget {
  const ListLoadingIndicator({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return const SizedBox(
      width: double.infinity,
      height: 80,
      child: Center(
        child: FiveDotLoadingAnimation(),
      ),
    );
  }
}

abstract class LoadingState<T extends StatefulWidget, S extends Object>
    extends State<T> {
  bool isLoading = false;

  S? data;

  String? error;

  Future<Res<S>> loadData();

  Widget buildContent(BuildContext context, S data);

  Widget? buildFrame(BuildContext context, Widget child) => null;

  Widget buildLoading() {
    return Center(
      child: const CircularProgressIndicator(
        strokeWidth: 2,
      ).fixWidth(32).fixHeight(32),
    );
  }

  int _request = 0;

  void retry() {
    if (!mounted || isLoading) return;
    setState(() {
      isLoading = true;
      error = null;
    });
    unawaited(_load());
  }

  Future<void> _load() async {
    final request = ++_request;
    try {
      final result = await Future.sync(loadData);
      if (!mounted || request != _request) return;
      setState(() {
        data = result.dataOrNull;
        error = result.errorMessage;
        isLoading = false;
      });
    } catch (e) {
      if (!mounted || request != _request) return;
      setState(() {
        error = formatFriendlyNetworkError(e);
        isLoading = false;
      });
    }
  }

  Widget buildError() {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              error!,
              maxLines: 3,
            ),
            const SizedBox(height: 12),
            Button.text(
              onPressed: retry,
              child: Text("重试".tl),
            )
          ],
        ),
      ),
    ).paddingHorizontal(16);
  }

  @override
  @mustCallSuper
  void initState() {
    super.initState();
    isLoading = true;
    scheduleMicrotask(() {
      if (mounted) unawaited(_load());
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget child;

    if (isLoading) {
      child = buildLoading();
    } else if (error != null) {
      child = buildError();
    } else {
      child = buildContent(context, data!);
    }

    return buildFrame(context, child) ?? child;
  }
}

abstract class MultiPageLoadingState<T extends StatefulWidget, S extends Object>
    extends State<T> {
  bool _isFirstLoading = true;

  bool _isLoading = false;

  List<S>? data;

  String? _error;

  int _page = 1;

  int _maxPage = 1;

  Future<Res<List<S>>> loadData(int page);

  Widget? buildFrame(BuildContext context, Widget child) => null;

  Widget buildContent(BuildContext context, List<S> data);

  bool get isLoading => _isLoading || _isFirstLoading;

  bool get isFirstLoading => _isFirstLoading;

  bool get haveNextPage => _page <= _maxPage;

  int _generation = 0;

  void nextPage() {
    if (!mounted || !haveNextPage || isLoading || _error != null) return;
    unawaited(_loadPage());
  }

  void reset() {
    if (!mounted) return;
    _generation++;
    setState(() {
      _isFirstLoading = true;
      _isLoading = false;
      data = null;
      _error = null;
      _page = 1;
      _maxPage = 1;
    });
    firstLoad();
  }

  void firstLoad() {
    final request = _generation;
    scheduleMicrotask(() {
      if (mounted && request == _generation && !_isLoading && _isFirstLoading) {
        unawaited(_loadPage());
      }
    });
  }

  Future<void> _loadPage() async {
    final request = _generation;
    final page = _page;
    _isLoading = true;
    Res<List<S>> result;
    try {
      result = await loadData(page);
    } catch (e) {
      result = Res.error(formatFriendlyNetworkError(e));
    }
    if (!mounted || request != _generation) return;
    _isLoading = false;
    if (result.error && !_isFirstLoading) {
      context.showMessage(message: formatDisplayErrorMessage(result.errorMessageWithoutNull));
      return;
    }
    setState(() {
      _isFirstLoading = false;
      _error = result.errorMessage;
      if (result.success) {
        _page = page + 1;
        if (result.subData is int) _maxPage = result.subData as int;
        (data ??= <S>[]).addAll(result.data);
      }
    });
  }

  @override
  void initState() {
    super.initState();
    firstLoad();
  }

  Widget buildLoading(BuildContext context) {
    if (App.isFluent) {
      return const Center(
        child: fluent.ProgressRing(strokeWidth: 2.5),
      );
    }
    return Center(
      child: const CircularProgressIndicator(
        strokeWidth: 2,
      ).fixWidth(32).fixHeight(32),
    );
  }

  Widget buildError(BuildContext context, String error) {
    return Center(
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(error, maxLines: 3),
            const SizedBox(height: 12),
            Button.outlined(
              onPressed: () {
                reset();
              },
              child: Text("重试".tl),
            )
          ],
        ),
      ),
    ).paddingHorizontal(16);
  }

  @override
  Widget build(BuildContext context) {
    Widget child;

    if (_isFirstLoading) {
      child = buildLoading(context);
    } else if (_error != null) {
      child = buildError(context, _error!);
    } else {
      child = NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          if (notification.depth == 0 &&
              notification.metrics.axis == Axis.vertical &&
              notification.metrics.extentAfter < 160) {
            nextPage();
          }
          return false;
        },
        child: buildContent(context, data!),
      );
    }

    return buildFrame(context, child) ?? child;
  }
}

class FiveDotLoadingAnimation extends StatefulWidget {
  const FiveDotLoadingAnimation({super.key});

  @override
  State<FiveDotLoadingAnimation> createState() =>
      _FiveDotLoadingAnimationState();
}

class _FiveDotLoadingAnimationState extends State<FiveDotLoadingAnimation>
    with SingleTickerProviderStateMixin {
  late AnimationController _controller;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1200),
      upperBound: 6,
    )..repeat(min: 0, max: 5.2, period: const Duration(milliseconds: 1200));
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  static const _colors = [
    Colors.red,
    Colors.green,
    Colors.blue,
    Colors.yellow,
    Colors.purple
  ];

  static const _padding = 12.0;

  static const _dotSize = 12.0;

  static const _height = 24.0;

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
        animation: _controller,
        builder: (context, child) {
          return SizedBox(
            width: _dotSize * 5 + _padding * 6,
            height: _height,
            child: Stack(
              children: List.generate(5, (index) => buildDot(index)),
            ),
          );
        });
  }

  Widget buildDot(int index) {
    var value = _controller.value;
    var startValue = index * 0.8;
    return Positioned(
      left: index * _dotSize + (index + 1) * _padding,
      bottom: (math.sin(math.pi / 2 * (value - startValue).clamp(0, 2))) *
          (_height - _dotSize),
      child: Container(
        width: _dotSize,
        height: _dotSize,
        decoration: BoxDecoration(
          color: _colors[index],
          shape: BoxShape.circle,
        ),
      ),
    );
  }
}
