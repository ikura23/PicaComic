import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  final manager = SourceHealthManager.instance;
  const sample = CustomComic('sample', '', '', '1', [], '', 'diag');

  Future<SourceHealthStatus> run({
    Object? homeError,
    Object? detailError,
  }) async {
    ComicSource.sources.removeWhere((s) => s.key == 'diag');
    ComicSource.sources.add(
      ComicSource.named(
        name: 'Diag',
        key: 'diag',
        filePath: 'diag.js',
        explorePages: [
          ExplorePageData.named(
            title: 'Home',
            type: ExplorePageType.multiPageComicList,
            loadPage: (_) async {
              if (homeError != null) throw homeError;
              return const Res([sample]);
            },
          ),
        ],
        searchPageData: null,
        loadComicInfo: (_) async {
          if (detailError != null) throw detailError;
          throw StateError('Unexpected detail request');
        },
        loadComicPages: (_, _) async =>
            throw StateError('Unexpected pages request'),
      ),
    );
    return manager.runDeepBusinessCheck('diag');
  }

  tearDown(() => ComicSource.sources.removeWhere((s) => s.key == 'diag'));

  group('列表阶段网络与上游错误分类', () {
    final cases = <String, ({Object error, String expected})>{
      'TLS握手失败': (
        error: const HandshakeException('Connection terminated during handshake'),
        expected: 'TLS',
      ),
      '连接被拒绝': (
        error: const SocketException(
          '远程计算机拒绝网络连接。 (OS Error: 远程计算机拒绝网络连接。, errno = 1225)',
        ),
        expected: '拒绝',
      ),
      'DNS解析失败': (
        error: const SocketException('Failed host lookup: secret-host.example'),
        expected: '解析',
      ),
      '超时': (error: TimeoutException('timed out'), expected: '超时'),
      '5xx上游异常': (
        error: Exception('HTTP 502 https://secret.example/api?token=abc'),
        expected: '上游服务异常（502）',
      ),
      '结构化的Dio 5xx': (
        error: DioException(
          requestOptions: RequestOptions(path: '/api'),
          response: Response(
            requestOptions: RequestOptions(path: '/api'),
            statusCode: 503,
          ),
        ),
        expected: '上游服务异常（503）',
      ),
    };

    cases.forEach((name, data) {
      test(name, () async {
        final status = await run(homeError: data.error);
        expect(status.state, SourceHealthState.unhealthy);
        expect(
          status.checks[SourceCheckDimension.connectivity],
          SourceCheckItemState.untested,
        );
        expect(
          status.checks[SourceCheckDimension.listOrSearch],
          SourceCheckItemState.fail,
        );
        expect(status.message, contains(data.expected));
        expect(status.message, startsWith('加载列表'));
        expect(status.message, isNot(contains('secret')));
        expect(status.message, isNot(contains('token')));
        expect(status.message, isNot(contains('http')));
      });
    });
  });

  group('权限与限频保持 unknown + warnChallenge', () {
    final cases = <String, ({String error, String expected})>{
      '401需登录': (error: 'HTTP 401', expected: '请先登录'),
      '403访问受限': (error: 'HTTP 403', expected: '403'),
      '429限频': (error: 'HTTP 429', expected: '429'),
      'Cloudflare验证不泄露地址': (
        error: 'Cloudflare challenge https://secret.example/cdn?token=abc',
        expected: '访问受限',
      ),
    };

    cases.forEach((name, data) {
      test(name, () async {
        final status = await run(homeError: Exception(data.error));
        expect(status.state, SourceHealthState.unknown);
        expect(
          status.checks[SourceCheckDimension.listOrSearch],
          SourceCheckItemState.warnChallenge,
        );
        expect(status.message, contains(data.expected));
        expect(status.message, isNot(contains('secret')));
        expect(status.message, isNot(contains('token')));
        expect(status.message, isNot(contains('http')));
      });
    });
  });

  test('详情阶段HTTP状态仍按阶段报错并保留404提示', () async {
    final status = await run(detailError: Exception('HTTP 404'));
    expect(status.state, SourceHealthState.unhealthy);
    expect(
      status.checks[SourceCheckDimension.listOrSearch],
      SourceCheckItemState.pass,
    );
    expect(
      status.checks[SourceCheckDimension.detail],
      SourceCheckItemState.fail,
    );
    expect(status.message, startsWith('本次加载详情'));
    expect(status.message, contains('404'));
  });

  test('漫画编号等普通数字不会被误判成HTTP状态码', () async {
    final status = await run(detailError: Exception('漫画编号 404 读取失败'));
    expect(status.state, SourceHealthState.unhealthy);
    expect(
      status.checks[SourceCheckDimension.detail],
      SourceCheckItemState.fail,
    );
    expect(status.message, startsWith('本次加载详情'));
    expect(status.message, isNot(contains('404')));
    expect(status.message, contains('失败'));
  });

  test('详情阶段TLS与拒绝连接会给出不同原因', () async {
    final tls = await run(
      detailError: const HandshakeException('Connection terminated during handshake'),
    );
    final refused = await run(
      detailError: const SocketException('远程计算机拒绝网络连接。 errno = 1225'),
    );
    expect(tls.message, contains('TLS'));
    expect(refused.message, contains('拒绝'));
    expect(tls.message, isNot(equals(refused.message)));
  });
}
