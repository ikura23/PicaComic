import 'dart:io';
import 'package:pica_comic/pages/ehentai/eh_site.dart';
import 'dart:isolate';
import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/utils/io_tools.dart';
import 'package:pica_comic/utils/zip_utils.dart';
import 'package:pica_comic/foundation/backup_manifest.dart';
import 'package:pica_comic/foundation/backup_cleanup.dart';
import 'package:pica_comic/network/eh_network/eh_response.dart';
import 'package:pica_comic/pages/ehentai/eh_cookie_input.dart';

void main() {
  test('EH site response before script, gallery, login probe', () {
    const raw =
        'This IP address has been temporarily banned due to excessive pageloads. The ban expires in 2 hours and 07 minutes.';
    expect(ehResponseError(raw), contains('2 小时 07 分钟'));
    expect(ehAccessResult(raw, 403), contains('2 小时 07 分钟'));
    expect(
      ehResponseError(
        '<html>Your IP address (192.0.2.1) has been temporarily banned. <br>Ban expires in 01:05:33</html>',
      ),
      contains('01 小时 05 分钟 33 秒'),
    );
    expect(
      ehResponseError('This IP is temporarily banned. Ban expires in 42 mins'),
      contains('42 分钟'),
    );
    expect(ehResponseError('IP address changed'), contains('未确认封禁'));
    expect(ehResponseError('<html>IP address changed</html>'), isNull);
    expect(ehAccessResult('<table class="itg gltc">', 200), contains('里站首页可访问'));
    expect(ehAccessResult('', 200), contains('权限'));
  });
  late Directory root;
  late String data, cache;
  File seed(String name) => File(name)
    ..createSync(recursive: true)
    ..writeAsStringSync('original');
  setUp(() {
    root = Directory.systemTemp.createTempSync('pica-dec27-');
    data = Directory('${root.path}/files').createSyncPath();
    cache = Directory('${root.path}/cache').createSyncPath();
  });
  tearDown(() => root.delete(recursive: true));
  for (final downloads in [true, false]) {
    test(
      'Exclude local payload and restore marker, downloads=$downloads',
      () async {
        final original = seed('$data/local_add_comic/archives/1.zip');
        seed('$data/download/1.jpg');
        seed('$data/cookies.db');
        seed('$data/local_comic_folders.json');
        final file = '$cache/test.picadata';
        expect(
          await writeBackupArchive(
            data,
            '{"backupFormat":1,"settings":[]}',
            downloads ? '$data/download' : null,
            file,
            portable: true,
          ),
          isNull,
        );
        final dest = '${root.path}/out';
        await extractPortableZipFile(file, dest);
        await verifyBackupDirectory(Directory(dest));
        expect(Directory('$dest/local_add_comic').existsSync(), isFalse);
        expect(File('$dest/local_add_comic.marker').existsSync(), isFalse);
        expect(File('$dest/download/1.jpg').existsSync(), downloads);
        expect(File('$dest/local_comic_folders.json').existsSync(), isTrue);
        expect(File('$dest/cookies.db').existsSync(), isTrue);
        expect(original.readAsStringSync(), 'original');
        expect(File('$data/history.db').existsSync(), isFalse);
      },
    );
  }
  test('Cancel after snapshot starts without truncating output', () async {
    final output = seed('$cache/old.picadata');
    final signal = File('$cache/cancel');
    File('$data/history.db').writeAsBytesSync(List.filled(3 * 1024 * 1024, 1));
    final port = ReceivePort();
    final events = <String>[];
    port.listen((msg) {
      events.add(msg as String);
      if (msg.startsWith('校验')) signal.createSync();
    });
    try {
      final result = await writeBackupArchive(
        data,
        '{}',
        null,
        output.path,
        portable: true,
        progress: port.sendPort,
        cancelPath: signal.path,
      );
      expect(result, contains('取消'));
      expect(events.first, contains('准备备份'));
      expect(output.readAsStringSync(), 'original');
      expect(Directory(cache).listSync(), hasLength(2));
    } finally {
      port.close();
    }
  });
  test('Cancellation and low space leave previous zip intact', () async {
    final output = seed('$cache/old.picadata');
    final cancel = seed('$data/cancel');
    expect(
      await writeBackupArchive(
        data,
        '{}',
        null,
        output.path,
        portable: true,
        cancelPath: cancel.path,
      ),
      contains('取消'),
    );
    expect(
      await writeBackupArchive(
        data,
        '{}',
        null,
        output.path,
        portable: true,
        availableBytes: 5,
      ),
      contains('空间'),
    );
    expect(output.readAsStringSync(), 'original');
    expect(Directory(cache).listSync(), hasLength(1));
  });
  test(
    'Cleanup only interrupted snapshots, never library or finished files',
    () async {
      final keep = seed('$data/local_add_comic/archives/1.zip');
      final other = seed('$data/backup_export_abc123/note.txt');
      final good = seed('$cache/picadata-abc123/backup.picadata');
      final legacy = '$data/backup_export_A123bc';
      for (final f in [
        'appdata',
        'payload/appdata',
        'payload/history.db',
        'payload/local_favorite.db',
      ]) {
        seed('$legacy/$f');
      }
      seed('$cache/picadata-D123bc/backup.picadata.part-1234-111-aaa');
      expect(await cleanInterruptedExports(data, cache), 2);
      expect(await cleanInterruptedExports(data, cache), 0);
      for (final f in [keep, other, good]) {
        expect(f.readAsStringSync(), 'original');
      }
    },
  );
  test('Only known EH fields, including header, lines and JSON', () {
    expect(
      parseEhCookies(
        'Cookie: ipb_member_id=42; ipb_pass_hash=abc==; foo=x; igneous=mystery',
      ),
      {'ipb_member_id': '42', 'ipb_pass_hash': 'abc=='},
    );
    expect(
      parseEhCookies('ipb_member_id: 42\nipb_pass_hash: foo')['ipb_pass_hash'],
      'foo',
    );
    expect(parseEhCookies('[{"name":"star","value":"yes"}]')['star'], 'yes');
  });
  test('Ban duration survives reason, markup, byte and text responses', () {
    const text =
        'Your IP address has been temporarily banned for excessive pageloads. <br>The ban expires in 1 hour and 12 minutes.';
    expect(ehBanMessage(utf8.encode(text)), contains('1 小时 12 分钟'));
    expect(ehBanMessage('Your IP address has been banned'), contains('未提供'));
    expect(ehBanMessage('Your settings have been saved'), isNull);
    expect(ehBanMessage('No'), isNull);
    expect(isEhHost('e-hentai.org.fake'), isFalse);
  });
}

extension on Directory {
  String createSyncPath() {
    createSync();
    return path;
  }
}
