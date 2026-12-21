import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart' as archive;
import 'package:flutter/foundation.dart' show debugPrint;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pica_comic/foundation/data_migration.dart';

import 'support/slim_fixtures_io.dart';

List<int> _appdataBytes() =>
    utf8.encode(jsonEncode({'settings': List<String>.filled(112, '0')}));

List<int> _encodeZipWithComment(Map<String, List<int>> files, String comment) {
  final arc = archive.Archive()..comment = comment;
  files.forEach((name, bytes) {
    arc.addFile(archive.ArchiveFile(name, bytes.length, bytes));
  });
  return archive.ZipEncoder().encode(arc)!;
}

List<int> _toZip64(List<int> classic) {
  final eocdOffset = classic.length - 22;
  int u16(int offset) => classic[offset] | (classic[offset + 1] << 8);
  int u32(int offset) =>
      classic[offset] |
      (classic[offset + 1] << 8) |
      (classic[offset + 2] << 16) |
      (classic[offset + 3] << 24);
  expect(u32(eocdOffset), 0x06054b50);
  expect(u16(eocdOffset + 20), 0);
  final entriesOnDisk = u16(eocdOffset + 8);
  final totalEntries = u16(eocdOffset + 10);
  final centralDirectorySize = u32(eocdOffset + 12);
  final centralDirectoryOffset = u32(eocdOffset + 16);

  final output = <int>[...classic.sublist(0, eocdOffset)];
  void addU16(int value) {
    output.add(value & 0xFF);
    output.add((value >> 8) & 0xFF);
  }

  void addU32(int value) {
    addU16(value & 0xFFFF);
    addU16((value >> 16) & 0xFFFF);
  }

  void addU64(int value) {
    addU32(value & 0xFFFFFFFF);
    addU32((value >> 32) & 0xFFFFFFFF);
  }

  final zip64EocdOffset = output.length;
  addU32(0x06064b50);
  addU64(44);
  addU16(45);
  addU16(45);
  addU32(0);
  addU32(0);
  addU64(entriesOnDisk);
  addU64(totalEntries);
  addU64(centralDirectorySize);
  addU64(centralDirectoryOffset);
  addU32(0x07064b50);
  addU32(0);
  addU64(zip64EocdOffset);
  addU32(1);
  addU32(0x06054b50);
  addU16(0);
  addU16(0xFFFF);
  addU16(0xFFFF);
  addU16(0xFFFF);
  addU32(0xFFFFFFFF);
  addU32(0xFFFFFFFF);
  addU16(0);
  return output;
}

void main() {
  late Directory workDir;

  setUp(() {
    workDir = Directory.systemTemp.createTempSync('recovery11_truncated_');
  });

  tearDown(() {
    if (workDir.existsSync()) {
      workDir.deleteSync(recursive: true);
    }
  });

  test('截断备份快速拒绝并返回损坏或截断提示', () async {
    var seed = 0x12345678;
    final payload = List<int>.generate(2 * 1024 * 1024, (_) {
      seed = (seed * 1664525 + 1013904223) & 0xFFFFFFFF;
      return (seed >> 24) & 0xFF;
    });
    final full = writeTestZip(workDir, 'full.picadata', {
      'appdata': _appdataBytes(),
      'download/synthetic.bin': payload,
    });
    final fullBytes = full.readAsBytesSync();
    final truncated = writeTestFile(
      p.join(workDir.path, 'truncated.picadata'),
      fullBytes.sublist(0, fullBytes.length ~/ 2),
    );
    expect(truncated.lengthSync(), greaterThan(64 * 1024));
    expect(truncated.lengthSync(), lessThan(40 * 1024 * 1024));

    final watch = Stopwatch()..start();
    final result = await inspectBackupFile(truncated.path);
    watch.stop();
    final message = result.errorMessage ?? '';
    expect(result.isValid, isFalse);
    expect(message, anyOf(contains('损坏'), contains('截断')));
    expect(watch.elapsedMilliseconds, lessThan(5000));
    debugPrint(
      '[recovery11][truncated] bytes=${truncated.lengthSync()} '
      'inspectMs=${watch.elapsedMilliseconds} error=$message',
    );
  });

  test('合法 ZIP 注释（最大 65535 字节）可正常体检', () async {
    const prefix = '合法注释-';
    final comment = prefix + 'x' * (0xFFFF - utf8.encode(prefix).length);
    expect(utf8.encode(comment).length, 0xFFFF);
    final bytes = _encodeZipWithComment({
      'appdata': _appdataBytes(),
      'download/note.txt': utf8.encode('synthetic-comment'),
    }, comment);
    final file = writeTestFile(p.join(workDir.path, 'comment.picadata'), bytes);

    final watch = Stopwatch()..start();
    final info = await inspectBackupFile(file.path);
    watch.stop();
    expect(info.isValid, isTrue, reason: info.errorMessage);
    expect(info.hasDownloadData, isTrue);
    expect(info.downloadFileCount, 1);
    expect(info.downloadBytes, utf8.encode('synthetic-comment').length);
    debugPrint(
      '[recovery11][comment] bytes=${file.lengthSync()} '
      'inspectMs=${watch.elapsedMilliseconds}',
    );
  });

  test('ZIP64 结束记录可正常体检', () async {
    final classic = encodeTestZip({
      'appdata': _appdataBytes(),
      'download/zip64.txt': utf8.encode('synthetic-zip64'),
    });
    final file = writeTestFile(
      p.join(workDir.path, 'zip64.picadata'),
      _toZip64(classic),
    );
    final info = await inspectBackupFile(file.path);
    expect(info.isValid, isTrue, reason: info.errorMessage);
    expect(info.hasDownloadData, isTrue);
    expect(info.downloadFileCount, 1);
    debugPrint('[recovery11][zip64] bytes=${file.lengthSync()}');
  });
}
