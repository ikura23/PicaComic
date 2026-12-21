import 'dart:io';

import 'package:archive/archive_io.dart' as archive;
import 'package:collection/collection.dart';
import 'package:path/path.dart' as p;
import 'package:zip_flutter/zip_flutter.dart' as zip_flutter;

import '../foundation/platform_utils.dart';

abstract class ZipArchiveWriter {
  Future<void> addFile(String archivePath, String sourcePath);
  Future<void> close();
}

Map<String, archive.ZipFileHeader> _centralHeaders(archive.ZipDecoder decoder) {
  final headers = <String, archive.ZipFileHeader>{};
  for (final header in decoder.directory.fileHeaders) {
    headers[header.filename.replaceAll('\\', '/')] = header;
  }
  return headers;
}

List<int> _verifiedArchiveContent(
  archive.ArchiveFile file,
  archive.ZipFileHeader? header,
  String errorMessage,
) {
  // archive 3.6.1 会把 ZIP64 的 8 字节数据描述符大小按两个 32 位字段读取，
  // 导致本地描述符里的解压长度失真；中央目录才是 ZIP 规范中的权威元数据。
  final expectedSize = header?.uncompressedSize;
  final expectedCrc = header?.crc32;
  if (expectedSize == null || expectedCrc == null || expectedSize < 0) {
    throw FormatException(errorMessage);
  }
  final bytes = file.content as List<int>;
  if (bytes.length != expectedSize || archive.getCrc32(bytes) != expectedCrc) {
    throw FormatException(errorMessage);
  }
  return bytes;
}

/// Flatten a script archive into numbered pages for the existing local reader.
Future<int> extractComicArchive(List<String> paths) async {
  final input = archive.InputFileStream(paths[0]);
  try {
    final decoder = archive.ZipDecoder();
    final contents = decoder.decodeBuffer(input);
    final headers = _centralHeaders(decoder);
    var totalSize = 0;
    if (contents.length > 20000) {
      throw const FormatException('Archive contains too many entries');
    }
    for (final file in contents) {
      final name = file.name.replaceAll('\\', '/');
      if (file.isSymbolicLink ||
          name.startsWith('/') ||
          name.contains('\u0000') ||
          RegExp(r'^[A-Za-z]:').hasMatch(name) ||
          name.split('/').contains('..')) {
        throw const FormatException('Unsafe archive entry');
      }
      final size = headers[name]?.uncompressedSize;
      if (size == null || headers[name]?.crc32 == null) {
        throw const FormatException('Invalid archive entry metadata');
      }
      totalSize += size;
      if (size < 0 ||
          size > 256 * 1024 * 1024 ||
          totalSize > 8 * 1024 * 1024 * 1024) {
        throw const FormatException('Archive exceeds extraction size limits');
      }
    }
    final images = contents.where((file) {
      final name = file.name.replaceAll('\\', '/');
      return file.isFile &&
          !name.split('/').contains('__MACOSX') &&
          !name.split('/').last.startsWith('._') &&
          RegExp(r'\.(jpg|jpeg|png|gif|webp|avif|bmp)$', caseSensitive: false)
              .hasMatch(name);
    }).toList()
      ..sort((a, b) => compareNatural(a.name, b.name));
    if (images.isEmpty) {
      throw const FormatException('Archive contains no images');
    }
    final output = Directory(paths[1]);
    if (await output.exists()) await output.delete(recursive: true);
    await output.create(recursive: true);
    for (var i = 0; i < images.length; i++) {
      final file = images[i];
      final name = file.name.replaceAll('\\', '/');
      final bytes = _verifiedArchiveContent(
        file,
        headers[name],
        'Invalid archive image checksum',
      );
      final extension = name.split('.').last.toLowerCase();
      await File('${output.path}/$i.$extension').writeAsBytes(bytes);
      file.clear();
    }
    return images.length;
  } finally {
    await input.close();
  }
}

ZipArchiveWriter createPortableZipWriter(
  String outputPath, {
  bool portable = false,
}) {
  if (portable || PlatformUtils.isOhos) {
    return _ArchiveZipWriter(outputPath);
  }
  try {
    return _ZipFlutterWriter(outputPath);
  } on ArgumentError catch (e) {
    // Flutter tests and some desktop installs lack the native ZIP plugin.
    if (!_missingNativeLibrary(e)) rethrow;
    return _ArchiveZipWriter(outputPath);
  }
}

bool _missingNativeLibrary(ArgumentError error) =>
    error.toString().contains('Failed to load dynamic library');

Future<void> extractPortableZipFile(
  String zipFilePath,
  String destinationDir,
) async {
  final input = archive.InputFileStream(zipFilePath);
  try {
    final decoder = archive.ZipDecoder();
    final entries = decoder.decodeBuffer(input);
    final headers = _centralHeaders(decoder);
    final root = p.normalize(Directory(destinationDir).absolute.path);
    Directory(root).createSync(recursive: true);
    for (final file in entries) {
      final name = file.name.replaceAll('\\', '/');
      if (name.isEmpty || name == '.' || name == './') continue;
      final outPath = p.normalize(p.join(root, name));
      if (file.isSymbolicLink ||
          name.contains('\u0000') ||
          name.startsWith('/') ||
          RegExp(r'^[A-Za-z]:').hasMatch(name) ||
          name.split('/').contains('..') ||
          !p.isWithin(root, outPath)) {
        throw const FormatException('备份文件路径无效');
      }
      if (file.isFile) {
        final bytes = _verifiedArchiveContent(
          file,
          headers[name],
          '备份条目校验失败',
        );
        File(outPath)
          ..createSync(recursive: true)
          ..writeAsBytesSync(bytes);
        file.clear();
      } else {
        Directory(outPath).createSync(recursive: true);
      }
    }
  } finally {
    await input.close();
  }
}

Future<void> extractZipFile(String zipFilePath, String destinationDir) async {
  if (PlatformUtils.isOhos) {
    await extractPortableZipFile(zipFilePath, destinationDir);
    return;
  }
  Directory(destinationDir).createSync(recursive: true);
  final zip_flutter.ZipFile zip;
  try {
    zip = zip_flutter.ZipFile.openRead(zipFilePath);
  } on ArgumentError catch (e) {
    if (!_missingNativeLibrary(e)) rethrow;
    return extractPortableZipFile(zipFilePath, destinationDir);
  }
  try {
    final root = p.normalize(Directory(destinationDir).absolute.path);
    for (var i = 0; i < zip.entriesCount; i++) {
      final entry = zip.getEntryByIndex(i);
      if (entry.name.isEmpty) continue;
      final target = p.normalize(p.join(root, entry.name));
      if (!p.isWithin(root, target)) {
        throw const FormatException('Archive entry escapes target directory');
      }
      if (entry.isDir) {
        Directory(target).createSync(recursive: true);
      } else {
        File(target).parent.createSync(recursive: true);
        entry.writeToFile(target);
      }
    }
  } finally {
    zip.close();
  }
}

class _ZipFlutterWriter implements ZipArchiveWriter {
  final zip_flutter.ZipFile _zipFile;

  _ZipFlutterWriter(String outputPath)
      : _zipFile = zip_flutter.ZipFile.open(outputPath);

  @override
  Future<void> addFile(String archivePath, String sourcePath) async {
    final needsAsciiPath = Platform.isWindows &&
        sourcePath.codeUnits.any((codeUnit) => codeUnit > 0x7f);
    if (!needsAsciiPath) {
      _zipFile.addFile(archivePath, sourcePath);
      return;
    }

    // zip_flutter stats source files through a narrow-character path on
    // Windows. Let it read an ASCII temporary copy while retaining archivePath.
    final tempDir = Directory.systemTemp.createTempSync('pica_comic_zip_');
    try {
      final tempPath = p.join(tempDir.path, 'input${p.extension(sourcePath)}');
      File(sourcePath).copySync(tempPath);
      _zipFile.addFile(archivePath, tempPath);
    } finally {
      tempDir.deleteSync(recursive: true);
    }
  }

  @override
  Future<void> close() async {
    _zipFile.close();
  }
}

class _ArchiveZipWriter implements ZipArchiveWriter {
  final archive.ZipFileEncoder _encoder = archive.ZipFileEncoder();

  _ArchiveZipWriter(String outputPath) {
    _encoder.create(outputPath);
  }

  @override
  Future<void> addFile(String archivePath, String sourcePath) async {
    final file = File(sourcePath);
    if (!file.existsSync()) {
      throw FileSystemException("File not found", sourcePath);
    }
    // archive 3.6.1 的 GZIP 会将整个文件读入内存，STORE 始终分块写入。
    await _encoder.addFile(file, archivePath, archive.ZipFileEncoder.STORE);
  }

  @override
  Future<void> close() => _encoder.close();
}
