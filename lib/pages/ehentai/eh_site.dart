import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:pica_comic/base.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/network/cache_network.dart';
import 'package:pica_comic/network/cookie_jar.dart';
import 'package:pica_comic/network/eh_network/eh_response.dart';

class EhSiteSelector extends StatefulWidget {
  const EhSiteSelector({super.key, required this.busy});
  final bool busy;
  @override
  State<EhSiteSelector> createState() => _EhSiteSelectorState();
}

class _EhSiteSelectorState extends State<EhSiteSelector> {
  @override
  Widget build(BuildContext context) {
    final source = ComicSource.find('ehentai');
    final script = source != null && !source.isBuiltIn;
    final ex = script
        ? (source.data['settings']?['domain'] == 'exhentai.org')
        : appdata.settings[20] == '1';
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        children: [
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, label: Text('表站')),
              ButtonSegment(value: true, label: Text('里站')),
            ],
            selected: {ex},
            onSelectionChanged: widget.busy
                ? null
                : (selection) async {
                    final useEx = selection.single;
                    if (script) {
                      final settings = source.data['settings'] ??=
                          <String, dynamic>{};
                      settings['domain'] = useEx
                          ? 'exhentai.org'
                          : 'e-hentai.org';
                      setState(() {});
                      await source.saveData();
                    } else {
                      appdata.settings[20] = useEx ? '1' : '0';
                      setState(() {});
                      appdata.updateSettings();
                    }
                  },
          ),
          const SizedBox(height: 6),
          Text(ex ? 'exhentai.org · 需里站权限' : 'e-hentai.org'),
        ],
      ),
    );
  }
}

String ehAccessResult(String body, int? status) {
  final ban = ehBanMessage(body);
  if (ban != null) return ban;
  if (status == 200 &&
      (body.contains('class="itg') ||
          body.contains('id="dms"') ||
          body.contains('id="searchbox"'))) {
    return '里站首页可访问，画廊详情可能另有限制。';
  }
  if (status == 200 && body.trim().isEmpty) return '里站未返回内容，请检查账号权限和 igneous';
  if (status == 403 || body.contains('bounce_login.php')) {
    return '里站访问受限，请检查账号权限或完成安全验证';
  }
  return '暂时无法确认里站权限，请稍后重试';
}

Future<void> showEhAccessResult(BuildContext context) async {
  String message;
  try {
    final response = await CachedNetwork().get(
      'https://exhentai.org/',
      BaseOptions(
        headers: {'user-agent': webUA},
        followRedirects: false,
        connectTimeout: const Duration(seconds: 5),
        receiveTimeout: const Duration(seconds: 6),
        validateStatus: (_) => true,
      ),
      cookieJar: SingleInstanceCookieJar.instance,
      expiredTime: CacheExpiredTime.no,
    );
    message = ehAccessResult(response.data, response.statusCode);
  } on DioException catch (e) {
    message = ehBanMessage(e.response?.data) ?? '里站连接失败，暂时无法确认权限';
  } catch (_) {
    message = '暂时无法确认里站权限';
  }
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => AlertDialog(
      title: const Text('EH 登录成功'),
      content: Text(message),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('知道了'),
        ),
      ],
    ),
  );
}
