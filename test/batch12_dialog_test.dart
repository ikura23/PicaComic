// 第12-14批合并回归：公共弹窗、按钮、标签/页面控制器生命周期、侧边栏与加载错误页。
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pica_comic/base.dart' show appdata;
import 'package:pica_comic/components/components.dart';
import 'package:pica_comic/components/page_number_dialog.dart';
import 'package:pica_comic/network/res.dart';

class _TestVSync implements TickerProvider {
  const _TestVSync();

  @override
  Ticker createTicker(TickerCallback onTick) => Ticker(onTick);
}

class _ErrorLoadingHost extends StatefulWidget {
  const _ErrorLoadingHost();

  @override
  State<_ErrorLoadingHost> createState() => _ErrorLoadingHostState();
}

class _ErrorLoadingHostState
    extends LoadingState<_ErrorLoadingHost, String> {
  int loadCalls = 0;

  @override
  Future<Res<String>> loadData() async {
    loadCalls++;
    return Future.value(
      const Res<String>.error('合成错误：连接超时，请检查网络或代理设置后重试。'),
    );
  }

  @override
  Widget buildContent(BuildContext context, String data) => Text(data);
}

Widget _app(Widget home, {double textScale = 1.0}) {
  return MaterialApp(
    theme: ThemeData(useMaterial3: true),
    builder: (context, child) => MediaQuery(
      data: MediaQuery.of(context).copyWith(
        textScaler: TextScaler.linear(textScale),
      ),
      child: OverlayWidget(child!),
    ),
    home: home,
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late String originalLanguage;
  late String originalGlass;
  late String originalFluent;

  setUp(() {
    originalLanguage = appdata.settings[50];
    originalGlass = appdata.settings[103];
    originalFluent = appdata.settings[91];
    appdata.settings[50] = 'cn';
    appdata.settings[103] = '0';
    appdata.settings[91] = '0';
  });

  tearDown(() {
    appdata.settings[50] = originalLanguage;
    appdata.settings[103] = originalGlass;
    appdata.settings[91] = originalFluent;
  });

  testWidgets('页码弹窗连续点击确认只关闭一次且不误退下层页面', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (_) => const Scaffold(body: Text('第二页')),
                    ),
                  );
                },
                child: const Text('打开第二页'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开第二页'));
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsOneWidget);

    final pageContext = tester.element(find.text('第二页'));
    final future = showPageNumberDialog(pageContext, 5, initialPage: 3);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), '4');
    await tester.pump();

    await tester.tap(find.text('确认'));
    await tester.tap(find.text('确认'), warnIfMissed: false);
    await tester.pumpAndSettle();

    expect(await future, 4);
    expect(find.text('第二页'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('页码弹窗在窄屏大字号下可输入确认且正常释放', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(240, 320);
    addTearDown(tester.view.reset);

    late BuildContext hostContext;
    await tester.pumpWidget(
      _app(
        Builder(
          builder: (context) {
            hostContext = context;
            return const Scaffold(body: SizedBox());
          },
        ),
        textScale: 2.0,
      ),
    );
    final future = showPageNumberDialog(hostContext, 9, initialPage: 2);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await tester.enterText(find.byType(TextField), '9');
    await tester.tap(find.text('确认'));
    await tester.pumpAndSettle();
    expect(await future, 9);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('Button 初始加载态立即阻止点击并在取消加载后恢复', (tester) async {
    var taps = 0;
    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: Button.filled(
              isLoading: true,
              onPressed: () => taps++,
              child: const Text('加载中'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    await tester.tap(find.byType(Button), warnIfMissed: false);
    expect(taps, 0);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Center(
            child: Button.filled(
              isLoading: false,
              onPressed: () => taps++,
              child: const Text('加载中'),
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('加载中'), findsOneWidget);
    await tester.tap(find.byType(Button));
    expect(taps, 1);
    expect(tester.takeException(), isNull);
  });

  testWidgets('AppTabBar 卸载后移除控制器监听并释放滚动控制器', (tester) async {
    final controller = TabController(length: 3, vsync: const _TestVSync());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: AppTabBar(
            controller: controller,
            tabs: const [
              Tab(text: '一'),
              Tab(text: '二'),
              Tab(text: '三'),
            ],
          ),
        ),
      ),
    );
    await tester.pump();
    controller.animateTo(2);
    await tester.pumpAndSettle();
    expect(controller.index, 2);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    controller.animateTo(0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('TabViewBody 卸载后控制器动画不再触发已释放状态', (tester) async {
    final controller = TabController(length: 2, vsync: const _TestVSync());
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: TabViewBody(
            controller: controller,
            children: const [Text('页一'), Text('页二')],
          ),
        ),
      ),
    );
    await tester.pump();
    expect(find.text('页一'), findsOneWidget);
    controller.animateTo(1);
    await tester.pumpAndSettle();
    expect(find.text('页二'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    controller.animateTo(0);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧边栏窄屏大字号长标题不溢出且返回只关闭一次', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(240, 420);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  Navigator.of(context).push(
                    MaterialPageRoute(
                      builder: (pageContext) => Scaffold(
                        body: Center(
                          child: TextButton(
                            onPressed: () {
                              showSideBar(
                                pageContext,
                                const Text('侧边栏正文'),
                                title: '一个非常非常非常长的侧边栏标题用于验证窄屏与大字号显示',
                              );
                            },
                            child: const Text('第二页'),
                          ),
                        ),
                      ),
                    ),
                  );
                },
                child: const Text('进入第二页'),
              ),
            ),
          ),
        ),
        textScale: 2.0,
      ),
    );
    await tester.tap(find.text('进入第二页'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('第二页'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(milliseconds: 600));
    expect(find.text('侧边栏正文'), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.tap(find.byIcon(Icons.arrow_back), warnIfMissed: false);
    await tester.pumpAndSettle();
    expect(find.text('第二页'), findsOneWidget);
    expect(find.text('侧边栏正文'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('侧边栏提前关闭后延时屏障计时器安全取消', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(320, 640);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: Builder(
            builder: (context) => Center(
              child: ElevatedButton(
                onPressed: () {
                  showSideBar(
                    context,
                    const Text('临时侧栏'),
                    title: '临时标题',
                  );
                },
                child: const Text('打开侧栏'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开侧栏'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byIcon(Icons.arrow_back));
    await tester.pump(const Duration(milliseconds: 700));
    await tester.pumpAndSettle();
    expect(find.text('临时侧栏'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('NetworkError 在小屏大字号下可滚动且不溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(240, 280);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        Scaffold(
          body: NetworkError(
            message: '合成网络错误：连接超时，请检查网络或代理设置后重试。'
                '合成网络错误：连接超时，请检查网络或代理设置后重试。',
            retry: () {},
            withAppbar: false,
          ),
        ),
        textScale: 2.0,
      ),
    );
    await tester.pump();
    expect(find.byType(NetworkError), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('LoadingState 错误页在小屏大字号下不溢出', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(240, 140);
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      _app(
        const Scaffold(body: _ErrorLoadingHost()),
        textScale: 2.2,
      ),
    );
    await tester.pump();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 50));
    expect(find.textContaining('合成错误'), findsOneWidget);
    final state = tester.state<_ErrorLoadingHostState>(
      find.byType(_ErrorLoadingHost),
    );
    expect(state.loadCalls, 1);
    expect(tester.takeException(), isNull);
  });
}
