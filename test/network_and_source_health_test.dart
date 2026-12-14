import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/http_client.dart';

void main() {
  test('规则更新失败保留原文件，成功后替换并清理暂存目录', () async {
    final dir = await Directory.systemTemp.createTemp('source-update-test');
    addTearDown(() => dir.delete(recursive: true));
    final source = File('${dir.path}/source.js');
    await source.writeAsString('previous');
    await expectLater(replaceSourceScript(source, 'broken', (_) async {
      throw const FormatException();
    }), throwsFormatException);
    expect(await source.readAsString(), 'previous');
    await replaceSourceScript(source, 'updated', (text) async {
      expect(text, 'updated');
      expect(await source.readAsString(), 'previous');
    });
    expect(await source.readAsString(), 'updated');
    expect(await dir.list().length, 1);
  });

  group('手动代理配置解析 (parseManualProxyConfig)', () {
    test('解析常规 host:port 与自动剥离 http:// 前缀', () {
      final p1 = parseManualProxyConfig('127.0.0.1:7897');
      expect(p1, isNotNull);
      expect(p1!.host, '127.0.0.1');
      expect(p1.port, 7897);
      expect(p1.hasCredentials, isFalse);
      expect(p1.findProxyDirective, 'PROXY 127.0.0.1:7897;');

      final p2 = parseManualProxyConfig('http://192.168.1.10:10809/');
      expect(p2, isNotNull);
      expect(p2!.host, '192.168.1.10');
      expect(p2.port, 10809);
    });

    test('正确分离带账号密码的代理认证信息', () {
      final p3 = parseManualProxyConfig('alice:p@ss123@proxy.example.com:8080');
      expect(p3, isNotNull);
      expect(p3!.username, 'alice');
      expect(p3.password, 'p@ss123');
      expect(p3.host, 'proxy.example.com');
      expect(p3.port, 8080);
      expect(p3.hasCredentials, isTrue);
      // findProxy 指令绝不能夹带明文 user:pass@
      expect(p3.findProxyDirective, 'PROXY proxy.example.com:8080;');
    });

    test('直连、系统代理或非法格式返回 null', () {
      expect(parseManualProxyConfig(''), isNull);
      expect(parseManualProxyConfig('0'), isNull);
      expect(parseManualProxyConfig('direct'), isNull);
      expect(parseManualProxyConfig('system'), isNull);
      expect(parseManualProxyConfig('invalid_no_port'), isNull);
    });
  });

  group('漫画源脚本语义化版本号比较 (isNewerSourceVersion)', () {
    test('准确识别主/次/修订版本升级', () {
      expect(isNewerSourceVersion('2.0.1', '2.0.0'), isTrue);
      expect(isNewerSourceVersion('v2.1.0', '2.0.9'), isTrue);
      expect(isNewerSourceVersion('3.0.0', '2.9.9'), isTrue);
      expect(isNewerSourceVersion('2.0.0', '2.0.0'), isFalse);
      expect(isNewerSourceVersion('1.9.9', '2.0.0'), isFalse);
    });
  });

  group('大白话网络报错翻译与禁漫域名识别', () {
    test('将 503/404/500/超时/DNS 报错翻译为简短易懂的中文提示', () {
      expect(
        formatFriendlyNetworkError('Invalid Status Code: 503', sourceName: '禁漫'),
        contains('安全验证（503）'),
      );
      expect(
        formatFriendlyNetworkError('HTTP 404 Not Found', statusCode: 404, sourceName: '禁漫'),
        contains('404'),
      );
      expect(
        formatFriendlyNetworkError('SocketException: Failed host lookup', sourceName: '禁漫'),
        contains('连不上服务器'),
      );
      expect(
        formatFriendlyNetworkError('TimeoutException after 0:00:05', sourceName: '禁漫'),
        contains('连接超时'),
      );
    });

    test('识别禁漫 API 域名并在设定优选域名后自动透明改写', () {
      final mgr = SourceHealthManager.instance;
      expect(mgr.isJmApiUrl('https://www.cdntwice.org/promote?page=0'), isTrue);
      expect(mgr.isJmApiUrl('https://www.cdnutc.club/setting'), isTrue);
      expect(
        mgr.isJmApiUrl('https://rup4a04-c02.tos-cn-hongkong.bytepluses.com/newsvr-2025.txt'),
        isFalse,
      );

      mgr.preferredJmApiDomain = 'www.cdnntr.cc';
      expect(
        mgr.rewriteJmUrlIfNeeded('https://www.cdntwice.org/promote?page=0'),
        'https://www.cdnntr.cc/promote?page=0',
      );

      mgr.preferredJmImageHost = 'cdn-msp.jmapinodeudzn.net';
      expect(
        mgr.isJmApiUrl('https://cdn-msp2.jmapinodeudzn.net/media/photos/1/00001.webp'),
        isFalse,
      );
      expect(
        mgr.isJmImageUrl('https://cdn-msp2.jmapinodeudzn.net/media/photos/1/00001.webp'),
        isTrue,
      );
      expect(
        mgr.rewriteJmUrlIfNeeded(
            'https://cdn-msp2.jmapinodeudzn.net/media/photos/1/00001.webp'),
        'https://cdn-msp.jmapinodeudzn.net/media/photos/1/00001.webp',
      );
      mgr.preferredJmApiDomain = null;
      mgr.preferredJmImageHost = null;
    });

    test('双通道代理绕过判断与 jmUseDirect 严格同步', () {
      final mgr = SourceHealthManager.instance;
      final jmApiUri = Uri.parse('https://www.cdnutc.cc/setting');
      final jmImgUri = Uri.parse('https://cdn-msp.jmapinodeudzn.net/media/1.webp');
      final ehUri = Uri.parse('https://e-hentai.org/');

      // 直连模式：禁漫 API 和图床自动绕过梯子，EH 等外站不受影响
      mgr.jmUseDirect = true;
      expect(mgr.shouldBypassProxyForUri(jmApiUri), isTrue);
      expect(mgr.shouldBypassProxyForUri(jmImgUri), isTrue);
      expect(mgr.shouldBypassProxyForUri(ehUri), isFalse);
      expect(proxyBypassPredicate, isNotNull);
      expect(proxyBypassPredicate!(jmApiUri), isTrue);
      expect(proxyBypassPredicate!(ehUri), isFalse);

      // 代理兜底模式：禁漫 API 和图床同步切回走代理，不绕过
      mgr.jmUseDirect = false;
      expect(mgr.shouldBypassProxyForUri(jmApiUri), isFalse);
      expect(mgr.shouldBypassProxyForUri(jmImgUri), isFalse);

      // 恢复默认状态
      mgr.jmUseDirect = true;
    });

    test('禁漫动态域名 AES 解密遇到非法密文时安全返回空列表而不崩溃', () {
      expect(decryptJmServerList(''), isEmpty);
      expect(decryptJmServerList('not-valid-base64!!!'), isEmpty);
    });

    test('错误页翻译只转换技术英文报错，原样保留可读中文提示', () {
      expect(
        formatDisplayErrorMessage('Invalid Status Code: 500'),
        contains('服务器临时开小差（500）'),
      );
      expect(
        formatDisplayErrorMessage('没有探索页面\n请添加一些源'),
        '没有探索页面\n请添加一些源',
      );
    });

    test('禁漫分流异常时自动轮换到下一条真活域名', () {
      final mgr = SourceHealthManager.instance;
      mgr.healthyJmApiDomains = ['www.cdngwc.club', 'www.cdnutc.cc'];
      mgr.preferredJmApiDomain = 'www.cdngwc.club';
      final next = mgr.rotateJmApiDomainOnFailure('www.cdngwc.club');
      expect(next, 'www.cdnutc.cc');
      expect(mgr.preferredJmApiDomain, 'www.cdnutc.cc');
      mgr.healthyJmApiDomains = const [];
      mgr.preferredJmApiDomain = null;
    });
  });
}
