import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/foundation/comic_source/comic_source.dart';
import 'package:pica_comic/foundation/source_health_manager.dart';
import 'package:pica_comic/network/base_comic.dart';
import 'package:pica_comic/network/res.dart';

void main() {
  final manager = SourceHealthManager.instance;
  const sample = CustomComic('sample', '', '', '1', [], '', 'demo');
  Future<SourceHealthStatus> run(
    Res<List<BaseComic>> home, {
    SearchFunction? search,
  }) async {
    ComicSource.sources.add(
      ComicSource.named(
        name: 'Example',
        key: 'demo',
        filePath: 'demo.js',
        explorePages: [
          ExplorePageData.named(
            title: 'Home',
            type: ExplorePageType.multiPageComicList,
            loadPage: (_) async => home,
          ),
        ],
        searchPageData: search == null ? null : SearchPageData(null, search),
        loadComicInfo: (_) async => const Res.error('HTTP 404'),
        loadComicPages: (_, _) async =>
            throw StateError('Unexpected pages request'),
      ),
    );
    return manager.runDeepBusinessCheck('demo');
  }

  tearDown(() => ComicSource.sources.removeWhere((s) => s.key == 'demo'));
  test('未安装的源不能判定通过', () async {
    final status = await manager.runDeepBusinessCheck('missing');
    expect(status.state, SourceHealthState.unknown);
  });
  test('空列表无法通过试读', () async {
    final status = await run(const Res([]));
    expect(
      status.checks[SourceCheckDimension.listOrSearch],
      SourceCheckItemState.fail,
    );
    expect(
      status.checks[SourceCheckDimension.image],
      SourceCheckItemState.untested,
    );
  });
  test('需要登录时停止，不重试搜索也不判定失效', () async {
    var searches = 0;
    final status = await run(
      const Res.error('未登录'),
      search: (_, _, _) async {
        searches++;
        return const Res([]);
      },
    );
    expect(searches, 0);
    expect(status.state, SourceHealthState.unknown);
    expect(status.message, contains('登录'));
  });
  test('搜索有结果但详情返回404时不能显示为通过', () async {
    final status = await run(
      const Res([]),
      search: (_, _, _) async => const Res([sample]),
    );
    expect(
      status.checks[SourceCheckDimension.listOrSearch],
      SourceCheckItemState.pass,
    );
    expect(
      status.checks[SourceCheckDimension.detail],
      SourceCheckItemState.fail,
    );
    expect(status.state, SourceHealthState.unhealthy);
    expect(status.message, contains('404'));
  });
}
