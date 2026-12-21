import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pica_comic/pages/settings/update_transfer.dart';
import 'package:pica_comic/services/logging/logger.dart';

/// 更新安装包在临时目录下的独立子目录名。
///
/// 启动清理 AutoUpdater.cleanupResidualApks 只会删除临时目录根部的旧
/// `.apk` 文件，这里使用独立子目录避免误删正在等待安装的更新包。
const String kUpdateDownloadDirectoryName = 'update_packages';

const int _maxUpdateFileNameLength = 120;
final RegExp _unsafeUpdateFileNameChars = RegExp(r'[^A-Za-z0-9._-]');
final RegExp _repeatedUnderscores = RegExp(r'_+');
const Set<String> _windowsReservedFileNames = {
  'CON',
  'PRN',
  'AUX',
  'NUL',
  'COM1',
  'COM2',
  'COM3',
  'COM4',
  'COM5',
  'COM6',
  'COM7',
  'COM8',
  'COM9',
  'LPT1',
  'LPT2',
  'LPT3',
  'LPT4',
  'LPT5',
  'LPT6',
  'LPT7',
  'LPT8',
  'LPT9',
};

String _platformFallbackExtension() {
  if (Platform.isWindows) return '.msix';
  if (Platform.isMacOS) return '.dmg';
  if (Platform.isLinux) return '.deb';
  if (Platform.isAndroid) return '.apk';
  return '.hap';
}

String _safeVersionPart(String version) {
  final sanitized = version
      .replaceAll(_unsafeUpdateFileNameChars, '_')
      .replaceAll(_repeatedUnderscores, '_')
      .replaceAll(RegExp(r'^[._-]+|[._-]+$'), '');
  return sanitized.isEmpty ? 'update' : sanitized;
}

/// 从下载 URL 生成只包含安全字符、可直接拼接到更新目录的文件名。
///
/// 不接受路径分隔符、`..`、Windows 保留设备名或超长文件名；URL 无法提取
/// 文件名时回退到 `PicaComic-<version><extension>`。
String buildSafeUpdateFileName(
  String url,
  String version, {
  String? fallbackExtension,
}) {
  var candidate = '';
  try {
    final uri = Uri.parse(url);
    if (uri.pathSegments.isNotEmpty) {
      candidate = uri.pathSegments.last;
    }
  } catch (_) {
    candidate = url;
  }

  // 解码后的路径片段仍可能包含手工编码的分隔符，只保留最后一段。
  candidate = candidate.replaceAll('\\', '/').split('/').last;

  var sanitized = candidate.replaceAll(_unsafeUpdateFileNameChars, '_');
  sanitized = sanitized.replaceAll(_repeatedUnderscores, '_');
  sanitized = sanitized.replaceAll(RegExp(r'^\.+'), '');
  sanitized = sanitized.replaceAll(RegExp(r'[.]+$'), '');

  if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
    var ext = fallbackExtension ?? _platformFallbackExtension();
    if (!RegExp(r'^\.[A-Za-z0-9]{1,12}$').hasMatch(ext)) {
      ext = '';
    }
    sanitized = 'PicaComic-${_safeVersionPart(version)}$ext';
  }

  final dotIndex = sanitized.lastIndexOf('.');
  final stem = dotIndex > 0 ? sanitized.substring(0, dotIndex) : sanitized;
  if (_windowsReservedFileNames.contains(stem.toUpperCase())) {
    sanitized = 'update_$sanitized';
  }

  if (sanitized.length > _maxUpdateFileNameLength) {
    final lastDot = sanitized.lastIndexOf('.');
    final extension = (lastDot > 0 &&
            sanitized.length - lastDot <= 16 &&
            !sanitized.substring(lastDot + 1).contains('.'))
        ? sanitized.substring(lastDot)
        : '';
    final stemPart =
        extension.isEmpty ? sanitized : sanitized.substring(0, lastDot);
    final maxStemLength = _maxUpdateFileNameLength - extension.length;
    final keepLength =
        stemPart.length > maxStemLength ? maxStemLength : stemPart.length;
    sanitized = '${stemPart.substring(0, keepLength)}$extension';
  }

  return sanitized;
}

String _shortStableVersionHash(String input) {
  var hash = 0x811c9dc5;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash.toRadixString(16).padLeft(8, '0');
}

/// 生成更新包的独立存放路径。
///
/// 默认在系统临时目录下创建 `update_packages` 子目录；清理启动残留 APK 的
/// 逻辑不会递归删除该子目录中的文件，也不会误删正在下载或待安装的更新包。
Future<String> resolveUpdateStoragePath(
  String url,
  String version, {
  Future<Directory> Function()? tempDirectoryProvider,
}) async {
  final tempDir =
      await (tempDirectoryProvider ?? getTemporaryDirectory)();
  // 按版本隔离存放目录，防止不同版本复用同名固定资产的旧 .part 拼坏安装包；
  // 若原版本含被清洗字符，则追加短哈希避免不同特殊版本号清洗后撞目录。
  final trimmedVersion = version.trim();
  final baseVersionDir = _safeVersionPart(trimmedVersion);
  final safeVersionDir = baseVersionDir == trimmedVersion
      ? baseVersionDir
      : '${baseVersionDir}_${_shortStableVersionHash(trimmedVersion)}';
  final updateDir = Directory(
    '${tempDir.path}${Platform.pathSeparator}$kUpdateDownloadDirectoryName'
    '${Platform.pathSeparator}$safeVersionDir',
  );
  await updateDir.create(recursive: true);
  final fileName = buildSafeUpdateFileName(url, version);
  return '${updateDir.path}${Platform.pathSeparator}$fileName';
}

/// 根据引擎抛出的错误给出面向用户的简短中文提示。
String describeUpdateTransferError(Object error) {
  final text = error.toString();
  if (text.contains('Permission denied') ||
      text.contains('Operation not permitted') ||
      text.contains('Access is denied')) {
    return '权限不足，无法写入更新文件';
  }
  if (text.contains('No space left') ||
      text.contains('not enough space') ||
      text.contains('磁盘空间不足')) {
    return '磁盘空间不足';
  }
  if (text.contains('文件完整性验证失败') ||
      text.contains('hash') ||
      text.contains('Hash') ||
      text.toLowerCase().contains('checksum') ||
      text.toLowerCase().contains('sha256')) {
    return '文件完整性验证失败，请重试';
  }
  if (text.contains('SocketException') ||
      text.contains('Network') ||
      text.contains('网络') ||
      text.contains('Timeout') ||
      text.contains('timed out') ||
      text.contains('Connection')) {
    return '网络连接错误，请重试';
  }
  if (text.contains('文件大小') || text.contains('size mismatch')) {
    return '文件大小校验失败，请重试';
  }
  return '下载失败，请重试';
}

String formatUpdateBytes(int bytes) {
  if (bytes <= 0) return '0 B';
  if (bytes < 1024) return '$bytes B';
  final kb = bytes / 1024;
  if (kb < 1024) return '${kb.toStringAsFixed(kb >= 100 ? 0 : 1)} KB';
  final mb = kb / 1024;
  if (mb < 1024) return '${mb.toStringAsFixed(mb >= 100 ? 0 : 1)} MB';
  final gb = mb / 1024;
  return '${gb.toStringAsFixed(2)} GB';
}

enum UpdateTaskStatus {
  downloading,
  completed,
  failed,
  canceled,
}

/// 应用级单任务进度控制器。
///
/// 任务状态保存在控制器而不是弹窗/页面中，因此切换路由或关闭对话框后下载
/// 仍会继续；同一时刻只允许一个运行中的更新任务。
class UpdateProgressController extends ChangeNotifier {
  UpdateProgressController({
    UpdateTransferRunner? transferRunner,
    UpdateStoragePathResolver? storageResolver,
  })  : _transferRunner = transferRunner ?? _defaultTransferRunner,
        _storageResolver = storageResolver ?? resolveUpdateStoragePath;

  static final UpdateProgressController instance =
      UpdateProgressController();

  UpdateTransferRunner _transferRunner;
  UpdateStoragePathResolver _storageResolver;

  UpdateTask? _task;
  bool _disposed = false;

  UpdateTask? get task => _task;

  bool get hasTask => _task != null;

  bool get isBusy => _task?.status == UpdateTaskStatus.downloading;

  bool get isInstalling => _task?.installing ?? false;

  /// 允许测试替换底层传输函数；正式运行使用 [transferUpdate]。
  void debugSetTransferRunner(UpdateTransferRunner runner) {
    _transferRunner = runner;
  }

  void debugSetStorageResolver(UpdateStoragePathResolver resolver) {
    _storageResolver = resolver;
  }

  /// 开始一个更新任务。已有任务正在运行时返回 false，避免重复点击启动多个任务。
  bool startUpdate({
    required String url,
    required String version,
    required String expectedHash,
    required int expectedSize,
    Future<void> Function(String filePath)? onInstall,
    Future<void> Function(String filePath)? onReveal,
    bool collapsed = false,
  }) {
    if (url.isEmpty || isBusy) return false;

    final task = UpdateTask(
      url: url,
      version: version,
      expectedHash: expectedHash,
      expectedSize: expectedSize < 0 ? 0 : expectedSize,
      onInstall: onInstall,
      onReveal: onReveal,
      collapsed: collapsed,
    );
    task.cancelToken = CancelToken();
    _task = task;
    _notify();
    unawaited(_runTask(task));
    return true;
  }

  Future<void> _runTask(UpdateTask task) async {
    try {
      final resolvedPath = await _storageResolver(task.url, task.version);
      if (!identical(_task, task)) return;
      task.filePath = resolvedPath;
      if (task.cancelRequested) {
        _markCanceled(task);
        return;
      }
      _notify();

      final verifiedPath = await _transferRunner(
        url: task.url,
        filePath: task.filePath,
        expectedHash: task.expectedHash,
        expectedSize: task.expectedSize,
        cancelToken: task.cancelToken!,
        onProgress: (received, total) {
          if (!identical(_task, task) ||
              task.status != UpdateTaskStatus.downloading ||
              task.cancelRequested) {
            return;
          }
          task.received = received < 0 ? 0 : received;
          if (total > 0) {
            task.total = total;
          }
          _notify();
        },
      );
      if (!identical(_task, task)) return;
      if (task.cancelRequested) {
        _markCanceled(task);
        return;
      }

      final finalPath = verifiedPath.trim();
      task.filePath = finalPath.isNotEmpty ? finalPath : task.filePath;
      if (task.total > 0) {
        task.received = task.total;
      }
      task.status = UpdateTaskStatus.completed;
      task.error = null;
      task.errorMessage = null;
      task.errorDetail = null;
      KazumiLogger().i('Update: transfer completed: ${task.filePath}');
      _notify();
    } catch (e) {
      if (!identical(_task, task)) return;
      if (task.cancelRequested || (e is DioException && CancelToken.isCancel(e))) {
        _markCanceled(task);
        return;
      }
      task.status = UpdateTaskStatus.failed;
      task.error = e;
      task.errorMessage = describeUpdateTransferError(e);
      task.errorDetail = e.toString();
      KazumiLogger().e('Update: transfer failed', error: e);
      _notify();
    }
  }

  void _markCanceled(UpdateTask task) {
    if (!identical(_task, task)) return;
    task.status = UpdateTaskStatus.canceled;
    task.error = null;
    task.errorMessage = null;
    task.errorDetail = null;
    task.cancelRequested = true;
    _notify();
  }

  /// 取消当前下载；引擎通过 [CancelToken] 结束传输后状态变为已取消。
  void cancelUpdate() {
    final task = _task;
    if (task == null ||
        task.status != UpdateTaskStatus.downloading ||
        task.cancelRequested) {
      return;
    }
    task.cancelRequested = true;
    task.cancelToken?.cancel('用户取消更新');
    _notify();
  }

  /// 失败或取消后以相同参数重试，复用已有任务元数据与回调。
  bool retryUpdate() {
    final task = _task;
    if (task == null || task.status == UpdateTaskStatus.downloading) {
      return false;
    }
    return startUpdate(
      url: task.url,
      version: task.version,
      expectedHash: task.expectedHash,
      expectedSize: task.expectedSize,
      onInstall: task.onInstall,
      onReveal: task.onReveal,
      collapsed: task.collapsed,
    );
  }

  /// 调用应用原有安装流程安装已校验的更新包。
  Future<void> installCurrent() async {
    final task = _task;
    if (task == null ||
        task.status != UpdateTaskStatus.completed ||
        task.installing) {
      return;
    }
    final callback = task.onInstall;
    if (callback == null || task.filePath.isEmpty) return;
    task.installing = true;
    _notify();
    try {
      await callback(task.filePath);
    } catch (e) {
      KazumiLogger().e('Update: install callback failed', error: e);
    } finally {
      if (identical(_task, task)) {
        task.installing = false;
        _notify();
      }
    }
  }

  Future<void> revealCurrent() async {
    final task = _task;
    if (task == null ||
        task.status != UpdateTaskStatus.completed ||
        task.filePath.isEmpty) {
      return;
    }
    final callback = task.onReveal;
    if (callback == null) return;
    await callback(task.filePath);
  }

  void toggleCollapsed() {
    final task = _task;
    if (task == null) return;
    task.collapsed = !task.collapsed;
    _notify();
  }

  /// 收起或关闭进度条。下载进行中只收起；结束状态可清除任务条。
  void dismissUpdate() {
    final task = _task;
    if (task == null) return;
    if (task.status == UpdateTaskStatus.downloading && !task.cancelRequested) {
      task.collapsed = true;
      _notify();
      return;
    }
    if (task.status == UpdateTaskStatus.downloading) {
      // 正在取消：保留到引擎真正结束，避免旧任务与新任务同时写文件。
      return;
    }
    _task = null;
    _notify();
  }

  void _notify() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _task?.cancelToken?.cancel('控制器已释放');
    super.dispose();
  }
}

typedef UpdateTransferRunner = Future<String> Function({
  required String url,
  required String filePath,
  required String expectedHash,
  required int expectedSize,
  required CancelToken cancelToken,
  required void Function(int received, int total) onProgress,
});

typedef UpdateStoragePathResolver = Future<String> Function(
  String url,
  String version,
);

Future<String> _defaultTransferRunner({
  required String url,
  required String filePath,
  required String expectedHash,
  required int expectedSize,
  required CancelToken cancelToken,
  required void Function(int received, int total) onProgress,
}) {
  return transferUpdate(
    url: url,
    filePath: filePath,
    expectedHash: expectedHash,
    expectedSize: expectedSize,
    cancelToken: cancelToken,
    onProgress: onProgress,
  );
}

class UpdateTask {
  UpdateTask({
    required this.url,
    required this.version,
    required this.expectedHash,
    required this.expectedSize,
    this.onInstall,
    this.onReveal,
    this.collapsed = false,
  }) : total = expectedSize < 0 ? 0 : expectedSize;

  final String url;
  final String version;
  final String expectedHash;
  final int expectedSize;
  final Future<void> Function(String filePath)? onInstall;
  final Future<void> Function(String filePath)? onReveal;

  String filePath = '';
  int received = 0;
  int total;
  UpdateTaskStatus status = UpdateTaskStatus.downloading;
  bool collapsed;
  bool cancelRequested = false;
  bool installing = false;
  Object? error;
  String? errorMessage;
  String? errorDetail;
  CancelToken? cancelToken;

  double? get progress {
    if (total <= 0) return null;
    final value = received / total;
    if (value < 0) return 0;
    if (value > 1) return 1;
    return value;
  }

  double get percent => (progress ?? 0) * 100;
}

/// 挂在应用根部、跨路由持续显示的轻量更新进度条宿主。
///
/// 不创建模态遮罩、不抢焦点，只占用底部一小块区域；其余界面仍可正常操作。
class UpdateProgressHost extends StatelessWidget {
  const UpdateProgressHost({
    super.key,
    required this.child,
    this.controller,
  });

  final Widget child;
  final UpdateProgressController? controller;

  @override
  Widget build(BuildContext context) {
    final progressController = controller ?? UpdateProgressController.instance;
    return Stack(
      fit: StackFit.expand,
      children: [
        child,
        AnimatedBuilder(
          animation: progressController,
          builder: (context, _) {
            final task = progressController.task;
            if (task == null) {
              return const Positioned(
                left: 0,
                top: 0,
                child: SizedBox.shrink(),
              );
            }
            final mediaQuery = MediaQuery.of(context);
            final keyboardInset = mediaQuery.viewInsets.bottom;
            // 宿主位于根 Navigator 之外，无法读取页面底栏高度，这里始终为
            // 底部导航预留标准高度；键盘弹出时改按键盘高度整体上移。
            final bottomInset = keyboardInset > 0
                ? keyboardInset + 12
                : mediaQuery.padding.bottom +
                    kBottomNavigationBarHeight +
                    12;
            final maxPanelHeight = (mediaQuery.size.height -
                    mediaQuery.padding.top -
                    bottomInset -
                    8)
                .clamp(96.0, double.infinity)
                .toDouble();
            final maxPanelWidth = task.collapsed ? 300.0 : 340.0;
            return Positioned(
              right: 12,
              bottom: bottomInset,
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: maxPanelWidth,
                  maxHeight: maxPanelHeight,
                ),
                child: UpdateProgressBar(
                  controller: progressController,
                  task: task,
                ),
              ),
            );
          },
        ),
      ],
    );
  }
}

class UpdateProgressBar extends StatelessWidget {
  const UpdateProgressBar({
    super.key,
    required this.controller,
    required this.task,
  });

  final UpdateProgressController controller;
  final UpdateTask task;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final content =
        task.collapsed ? _buildCollapsed(context) : _buildExpanded(context);
    return Focus(
      key: const ValueKey('update-progress-focus'),
      canRequestFocus: false,
      skipTraversal: true,
      child: Material(
        key: const ValueKey('update-progress-panel'),
        elevation: 6,
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(14),
        clipBehavior: Clip.antiAlias,
        child: SingleChildScrollView(
          key: ValueKey(task.collapsed
              ? 'update-progress-collapsed-scroll'
              : 'update-progress-details-scroll'),
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: content,
        ),
      ),
    );
  }

  Widget _statusIcon(BuildContext context, {double size = 20}) {
    final scheme = Theme.of(context).colorScheme;
    switch (task.status) {
      case UpdateTaskStatus.downloading:
        return SizedBox(
          width: size,
          height: size,
          child: CircularProgressIndicator(
            strokeWidth: 2,
            color: scheme.primary,
          ),
        );
      case UpdateTaskStatus.completed:
        return Icon(Icons.check_circle, size: size, color: scheme.primary);
      case UpdateTaskStatus.failed:
        return Icon(Icons.error_outline, size: size, color: scheme.error);
      case UpdateTaskStatus.canceled:
        return Icon(Icons.cancel_outlined, size: size, color: scheme.outline);
    }
  }

  String _title() {
    switch (task.status) {
      case UpdateTaskStatus.downloading:
        return '正在下载更新';
      case UpdateTaskStatus.completed:
        return '下载完成';
      case UpdateTaskStatus.failed:
        return '下载失败';
      case UpdateTaskStatus.canceled:
        return '已取消';
    }
  }

  String _collapsedSummary() {
    switch (task.status) {
      case UpdateTaskStatus.downloading:
        if (task.cancelRequested) return '正在取消...';
        final progress = task.progress;
        if (progress == null) {
          return '正在下载更新 ${formatUpdateBytes(task.received)}';
        }
        return '正在下载更新 ${(progress * 100).toStringAsFixed(1)}%';
      case UpdateTaskStatus.completed:
        return '下载完成';
      case UpdateTaskStatus.failed:
        return '下载失败';
      case UpdateTaskStatus.canceled:
        return '已取消';
    }
  }

  Widget _collapseButton() {
    final collapsed = task.collapsed;
    // 宿主挂在根 Navigator/Overlay 之外，Tooltip 依赖 Overlay 会直接崩溃，
    // 使用无 Overlay 依赖的 Semantics 提供无障碍标签。
    return Semantics(
      label: collapsed ? '展开' : '收起',
      button: true,
      child: IconButton(
        key: const ValueKey('update-collapse'),
        visualDensity: VisualDensity.compact,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints(minWidth: 36, minHeight: 36),
        iconSize: 20,
        onPressed: controller.toggleCollapsed,
        icon: Icon(collapsed ? Icons.expand_less : Icons.expand_more),
      ),
    );
  }

  Widget _buildCollapsed(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final canRetry = task.status == UpdateTaskStatus.failed ||
        task.status == UpdateTaskStatus.canceled;
    final canInstall = task.status == UpdateTaskStatus.completed &&
        task.onInstall != null &&
        !task.installing;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          children: [
            _statusIcon(context, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _collapsedSummary(),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            if (canRetry)
              TextButton(
                key: const ValueKey('update-retry-compact'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: controller.retryUpdate,
                child: const Text('重试'),
              ),
            if (canInstall)
              TextButton(
                key: const ValueKey('update-install-compact'),
                style: TextButton.styleFrom(
                  visualDensity: VisualDensity.compact,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  minimumSize: const Size(0, 34),
                ),
                onPressed: controller.installCurrent,
                child: const Text('立即安装'),
              ),
            _collapseButton(),
          ],
        ),
        if (task.status == UpdateTaskStatus.downloading) ...[
          const SizedBox(height: 4),
          ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: task.progress,
              minHeight: 3,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildExpanded(BuildContext context) {
    final theme = Theme.of(context);
    final scheme = theme.colorScheme;
    final status = task.status;
    return Column(
      key: const ValueKey('update-progress-details'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Padding(
              padding: const EdgeInsets.only(top: 2),
              child: _statusIcon(context),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    _title(),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  if (task.version.isNotEmpty) ...[
                    const SizedBox(height: 1),
                    Text(
                      '版本 ${task.version}',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: theme.textTheme.labelSmall?.copyWith(
                        color: scheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ],
              ),
            ),
            _collapseButton(),
          ],
        ),
        if (status == UpdateTaskStatus.downloading) ...[
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: task.progress,
              minHeight: 6,
              backgroundColor: scheme.surfaceContainerHighest,
            ),
          ),
          const SizedBox(height: 6),
          Row(
            children: [
              Expanded(
                child: Text(
                  task.total > 0
                      ? '${formatUpdateBytes(task.received)} / ${formatUpdateBytes(task.total)}'
                      : '已接收 ${formatUpdateBytes(task.received)}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: theme.textTheme.labelSmall?.copyWith(
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ),
              const SizedBox(width: 8),
              Text(
                task.cancelRequested
                    ? '正在取消...'
                    : task.progress == null
                        ? '下载中'
                        : '${task.percent.toStringAsFixed(1)}%',
                style: theme.textTheme.labelMedium?.copyWith(
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ],
        if (status == UpdateTaskStatus.completed) ...[
          const SizedBox(height: 4),
          Text(
            task.version.isNotEmpty
                ? '新版本 ${task.version} 已下载完成'
                : '安装包已下载完成',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        if (status == UpdateTaskStatus.failed) ...[
          const SizedBox(height: 4),
          Text(
            task.errorMessage ?? '下载失败，请重试',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(color: scheme.error),
          ),
          if (task.errorDetail != null &&
              task.errorDetail!.trim().isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              task.errorDetail!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.labelSmall?.copyWith(
                color: scheme.onSurfaceVariant,
              ),
            ),
          ],
        ],
        if (status == UpdateTaskStatus.canceled) ...[
          const SizedBox(height: 4),
          Text(
            '下载已取消，可重试继续下载',
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: theme.textTheme.bodySmall?.copyWith(
              color: scheme.onSurfaceVariant,
            ),
          ),
        ],
        const SizedBox(height: 6),
        Align(
          alignment: Alignment.centerRight,
          child: Wrap(
            spacing: 4,
            runSpacing: 2,
            crossAxisAlignment: WrapCrossAlignment.center,
            alignment: WrapAlignment.end,
            children: _buildActions(context),
          ),
        ),
      ],
    );
  }

  List<Widget> _buildActions(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    switch (task.status) {
      case UpdateTaskStatus.downloading:
        return [
          TextButton(
            key: const ValueKey('update-cancel'),
            onPressed:
                task.cancelRequested ? null : controller.cancelUpdate,
            child: Text(
              task.cancelRequested ? '取消中...' : '取消',
              style: task.cancelRequested
                  ? null
                  : TextStyle(color: scheme.outline),
            ),
          ),
        ];
      case UpdateTaskStatus.failed:
      case UpdateTaskStatus.canceled:
        return [
          TextButton(
            key: const ValueKey('update-close'),
            onPressed: controller.dismissUpdate,
            child: Text(
              '关闭',
              style: TextStyle(color: scheme.outline),
            ),
          ),
          TextButton(
            key: const ValueKey('update-retry'),
            onPressed: controller.retryUpdate,
            child: const Text('重试'),
          ),
        ];
      case UpdateTaskStatus.completed:
        return [
          if (task.onReveal != null)
            TextButton(
              key: const ValueKey('update-reveal'),
              onPressed: controller.revealCurrent,
              child: const Text('打开文件夹'),
            ),
          TextButton(
            key: const ValueKey('update-later'),
            onPressed: controller.dismissUpdate,
            child: Text(
              '稍后安装',
              style: TextStyle(color: scheme.outline),
            ),
          ),
          TextButton(
            key: const ValueKey('update-install'),
            onPressed: task.installing || task.onInstall == null
                ? null
                : controller.installCurrent,
            child: Text(task.installing ? '正在安装...' : '立即安装'),
          ),
        ];
    }
  }
}
