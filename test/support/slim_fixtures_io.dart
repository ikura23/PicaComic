import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:path/path.dart' as p;

/// 在 build 下创建隔离临时目录，保持原有测试临时目录位置与清理约定。
Directory createBuildTemp(String prefix) {
  final build = Directory('build');
  if (!build.existsSync()) build.createSync(recursive: true);
  return build.createTempSync(prefix);
}

/// 生成真实 ZIP 字节，供备份与压缩包测试夹具复用。
List<int> encodeTestZip(Map<String, List<int>> files) {
  final arch = archive.Archive();
  for (final entry in files.entries) {
    arch.addFile(
      archive.ArchiveFile(entry.key, entry.value.length, entry.value),
    );
  }
  return archive.ZipEncoder().encode(arch)!;
}

/// 将 [files] 打包写入 [dir] 下 [relativePath]，按需创建父目录并立即落盘。
File writeTestZip(
  Directory dir,
  String relativePath,
  Map<String, List<int>> files,
) {
  final out = File(p.join(dir.path, relativePath));
  out.parent.createSync(recursive: true);
  out.writeAsBytesSync(encodeTestZip(files), flush: true);
  return out;
}

/// 写入测试页/图片字节，自动创建父目录并立即落盘。
File writeTestFile(String path, List<int> bytes) {
  final file = File(path);
  file.parent.createSync(recursive: true);
  file.writeAsBytesSync(bytes, flush: true);
  return file;
}
