import 'dart:async';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/network/source_catalog.dart';
import 'package:pica_comic/network/update.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';

const catalogJson =
    '[{"name":"花咔漫画","key":"huaka","version":"1.0.0","fileName":"huaka.js"}]';
const js = 'class Huaka extends ComicSource {}';

void main() {
  final seen = <RequestOptions>[];
  late SourceCatalog catalog;
  late String body;
  late List<DioExceptionType> faults;
  int? status;
  setUp(() {
    seen.clear();
    body = catalogJson;
    faults = [];
    status = null;
    final client = Dio();
    client.interceptors.add(
      InterceptorsWrapper(
        onRequest: (request, handler) {
          seen.add(request);
          final res = Response<String>(
            requestOptions: request,
            data: body,
            statusCode: status ?? 200,
          );
          if (faults.isNotEmpty) {
            handler.reject(
              DioException(
                requestOptions: request,
                type: faults.removeAt(0),
                response: status == null ? null : res,
                message: 'long internal error',
              ),
            );
          } else {
            handler.resolve(res);
          }
        },
      ),
    );
    catalog = SourceCatalog(client: client);
  });

  test('default list and file resolve on the same branch', () async {
    final entry = await catalog.find('huaka');
    expect(entry.url, '${kComicSourceRepositoryUrl}huaka.js');
    body = js;
    final script = await catalog.script(' ${entry.url}?ref=abc#part ');
    expect(script.text, js);
    expect(script.fileName, 'huaka.js');
  });
  test('custom list uses its own directory or an explicit URL', () async {
    const index = 'https://example.org/dir/index.json?v=1';
    expect(
      (await catalog.entries(index)).single.url,
      'https://example.org/dir/huaka.js',
    );
    body = '[{"name":"X","key":"x","url":"https://example.org/x.js"}]';
    expect(
      (await catalog.entries(index)).single.url,
      'https://example.org/x.js',
    );
  });
  test('timeout retries via the same repo and requests raw content', () async {
    faults.add(DioExceptionType.connectionTimeout);
    final entry = await catalog.find('huaka');
    expect(seen.length, 2);
    expect(
      seen.last.uri.toString(),
      'https://api.github.com/repos/ikura23/pica_configs/contents/index.json?ref=master',
    );
    expect(seen.every((r) => r.extra['sourceCatalogRequest'] == true), isTrue);
    expect(seen.last.headers['Accept'], 'application/vnd.github.raw+json');
    expect(entry.url, '${kComicSourceRepositoryUrl}huaka.js');
  });
  test('503 script retries only once', () async {
    status = 503;
    faults.addAll(List.filled(3, DioExceptionType.badResponse));
    await expectLater(
      catalog.script('${kComicSourceRepositoryUrl}huaka.js'),
      throwsA(isA<DioException>()),
    );
    expect(seen.length, 2);
    expect(seen.last.uri.path, endsWith('/contents/huaka.js'));
  });
  test('404 gives a useful message without a second request', () async {
    status = 404;
    faults.add(DioExceptionType.badResponse);
    try {
      await catalog.find('huaka');
      fail('expected error');
    } on DioException catch (e) {
      expect(sourceFailure(e), contains('找不到文件（404）'));
      expect(sourceFailure(e), isNot(contains('internal')));
      expect(seen.length, 1);
    }
  });
  test('custom repo is never substituted', () async {
    faults.add(DioExceptionType.connectionError);
    await expectLater(
      catalog.entries('https://example.org/dir/index.json'),
      throwsA(isA<DioException>()),
    );
    expect(seen.length, 1);
  });
  test('cancellation does not retry', () async {
    faults.add(DioExceptionType.cancel);
    await expectLater(catalog.entries(), throwsA(isA<DioException>()));
    expect(seen.length, 1);
    final cancel = CancelToken()..cancel();
    await expectLater(
      catalog.script('${kComicSourceRepositoryUrl}huaka.js', cancel: cancel),
      throwsA(isA<DioException>()),
    );
    expect(seen.length, 1);
  });
  test('list and GitHub webpage links are rejected before download', () async {
    for (final link in [
      SourceCatalog.indexUrl,
      'https://github.com/user/repo/blob/master/x.js',
      'bad input',
    ]) {
      await expectLater(catalog.script(link), throwsA(isA<SourceIssue>()));
    }
    expect(seen, isEmpty);
  });
  test('empty, HTML and non-script responses never reach the parser', () async {
    for (final input in ['', ' <html>error', catalogJson]) {
      body = input;
      await expectLater(
        catalog.script('https://example.org/x.js'),
        throwsA(isA<SourceIssue>()),
      );
    }
  });
  test('broken index and unknown key fail clearly', () async {
    await expectLater(catalog.find('absent'), throwsA(isA<SourceIssue>()));
    for (final input in ['{', '{}', '[null]', '[{"name":"a","key":"b"}]']) {
      body = input;
      await expectLater(catalog.entries(), throwsA(isA<SourceIssue>()));
    }
  });
  test(
    'legacy update URL forms map to owner while unrelated URLs stay unchanged',
    () {
      for (final prefix in [
        'view-source:https://raw.githubusercontent.com/ccbkv/pica_configs/master/',
        'https://raw.githubusercontent.com/ccbkv/pica_configs/refs/heads/master//',
        'https://raw.githubusercontent.com/ccbkv/pica_configs/master/',
      ]) {
        expect(
          resolveComicSourceUrl('${prefix}x.js'),
          '${kComicSourceRepositoryUrl}x.js',
        );
      }
      expect(
        resolveComicSourceUrl('https://example.org/x.js'),
        'https://example.org/x.js',
      );
    },
  );
  test('粘贴脚本或把单源填成列表时给出操作建议，不发出请求', () async {
    await expectLater(
      catalog.script(js),
      throwsA(
        isA<SourceIssue>().having(
          (e) => e.message,
          'message',
          contains('本地文件导入'),
        ),
      ),
    );
    await expectLater(
      catalog.entries('https://example.org/a.js?v=1'),
      throwsA(
        isA<SourceIssue>().having(
          (e) => e.message,
          'message',
          contains('添加漫画源'),
        ),
      ),
    );
    expect(seen, isEmpty);
  });
  test('忽略空项目与重复项，只保留首个有效链接', () async {
    body = """[
      {"key":" a ","name":" ", "fileName":"empty.js"},
      {"key":" ","name":"A","fileName":"empty.js"},
      {"key":" a ", "name":" A ", "fileName":"first.js"},
      {"key":"a","name":"B","fileName":"second.js"}
    ]""";
    final result = (await catalog.entries()).single;
    expect(result.key, 'a');
    expect(result.name, 'A');
    expect(result.url, endsWith('/first.js'));
  });
  test('服务器故障和等待超时给出中文原因和下一步', () async {
    status = 502;
    faults.addAll(List.filled(2, DioExceptionType.badResponse));
    await expectLater(
      catalog.entries(),
      throwsA(
        isA<DioException>().having(
          (e) => sourceFailure(e, stage: '加载列表'),
          'message',
          '加载列表：仓库暂时无法响应（502），请稍后重试',
        ),
      ),
    );
    expect(sourceFailure(TimeoutException('internal')), '添加漫画源：连接超时，请检查网络后重试');
  });
  test('parser errors stay readable', () {
    expect(
      sourceFailure(ComicSourceParseException('JSException: TypeError')),
      contains('脚本解析失败'),
    );
    expect(
      sourceFailure(ComicSourceParseException('漫画源 a 需要最低应用版本 5.5.0')),
      contains('5.5.0'),
    );
  });
}
