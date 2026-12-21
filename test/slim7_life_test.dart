// 第七批生命周期回归：非阅读器页面控制器释放、全局 StateController 注销与
// 弹窗输入控制器清理的隔离行为验证。
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/foundation/state_controller.dart';
import 'package:pica_comic/pages/settings/pikacg_leavemsg_page.dart';
import 'package:pica_comic/pages/settings/settings_page.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;
  late List<String> originalSettings;

  setUp(() {
    originalSettings = List<String>.from(appdata.settings);
    originalLanguage = appdata.settings[50];
    appdata.settings[50] = 'cn';
  });

  tearDown(() {
    appdata.settings = originalSettings;
    appdata.settings[50] = originalLanguage;
  });

  test('留言板逻辑释放其输入控制器', () {
    final logic = PicacgLeaveMsgPageLogic();
    logic.dispose();
    expect(
      () => logic.controller.addListener(() {}),
      throwsFlutterError,
      reason: 'dispose 后输入控制器应已释放，避免页面退出后保留监听/资源',
    );
  });

  test('代理设置控制器释放其输入控制器', () {
    final logic = ProxyController();
    logic.dispose();
    expect(
      () => logic.controller.addListener(() {}),
      throwsFlutterError,
      reason: 'StateBuilder 持有 ProxyController 时应连同输入控制器一起释放',
    );
  });

  testWidgets('屏蔽关键词页退出时注销并释放页面级 StateController', (tester) async {
    addTearDown(() {
      StateController.findOrNull<BlockingKeywordPageLogic>()?.dispose();
    });

    await tester.pumpWidget(
      const MaterialApp(home: BlockingKeywordPage()),
    );
    await tester.pump();

    final logic = StateController.findOrNull<BlockingKeywordPageLogic>();
    expect(logic, isNotNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(
      StateController.findOrNull<BlockingKeywordPageLogic>(),
      isNull,
      reason: '页面销毁后不应在全局 StateController 注册表残留实例',
    );
    expect(
      () => logic!.controller.addListener(() {}),
      throwsFlutterError,
      reason: '注销的页面逻辑应同时释放输入控制器',
    );
  });

  testWidgets('多页面过滤器退出时释放内部滚动控制器', (tester) async {
    appdata.settings[67] = 'a,b';

    await tester.pumpWidget(
      const MaterialApp(
        home: MultiPagesFilter(
          '分类页面',
          67,
          {'a': '分类 A', 'b': '分类 B'},
        ),
      ),
    );
    await tester.pump();

    final gridView = tester.widget<GridView>(find.byType(GridView));
    final scrollController = gridView.controller!;

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();

    expect(
      () => scrollController.addListener(() {}),
      throwsFlutterError,
      reason: '弹窗关闭后内部 ScrollController 应被释放',
    );
  });
}
