import 'package:flutter/material.dart';
import 'package:pica_comic/network/jm_network/jm_network.dart';
import 'package:pica_comic/network/jm_network/jm_models.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/utils/translations.dart';
import 'package:pica_comic/components/components.dart';

class JWRPLogic extends StateController {
  bool loading = true;
  bool _fetching = false;
  Map<String, String>? rec;
  String? message;
  String currentName = "";
  String currentId = "";

  void retry() {
    loading = true;
    message = null;
    update();
    get();
  }

  Future<void> get() async {
    if (_fetching) return;
    _fetching = true;
    rec = null;
    message = null;
    try {
      var res = await JmNetwork().getWeekRecommendation();
      if (res.error) {
        message = res.errorMessage;
      } else if (res.data.isEmpty) {
        message = "未知错误".tl;
      } else {
        rec = res.data;
        currentName = rec!.values.first;
        currentId = rec!.keys.first;
      }
    } finally {
      _fetching = false;
      loading = false;
      update();
    }
  }
}

class JmWeekRecommendationPage extends StatefulWidget {
  const JmWeekRecommendationPage({super.key});

  @override
  State<JmWeekRecommendationPage> createState() =>
      _JmWeekRecommendationPageState();
}

class _JmWeekRecommendationPageState extends State<JmWeekRecommendationPage> {
  final GlobalKey _selectorKey = GlobalKey();
  late final JWRPLogic _logic;

  @override
  void initState() {
    super.initState();
    _logic = StateController.put(JWRPLogic());
    _logic.get();
  }

  @override
  void dispose() {
    StateController.remove<JWRPLogic>();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    const titleLength = 190;
    return Scaffold(
      appBar: Appbar(
        title: Text("每周必看".tl),
        actions: [
          StateBuilder<JWRPLogic>(
            builder: (logic) => Container(
              key: _selectorKey,
              margin: const EdgeInsets.all(5),
              padding: const EdgeInsets.all(5),
              width: MediaQuery.of(context).size.width > 250 + titleLength
                  ? 250
                  : MediaQuery.of(context).size.width - titleLength,
              height: 40,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: const BorderRadius.all(Radius.circular(16)),
              ),
              child: Row(
                children: [
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      logic.currentName,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.arrow_drop_down_sharp),
                    iconSize: 16,
                    onPressed: () {
                      if (logic.rec == null) return;
                      final renderObject = _selectorKey.currentContext
                          ?.findRenderObject() as RenderBox?;
                      if (renderObject == null) return;
                      var offset = renderObject.localToGlobal(Offset.zero);
                      offset = Offset(offset.dx + 246, offset.dy + 53);
                      showMenu(
                        constraints: BoxConstraints(
                          maxHeight: 300,
                          minWidth: (MediaQuery.of(context).size.width > 250
                                  ? 250
                                  : MediaQuery.of(context).size.width) -
                              16,
                        ),
                        context: context,
                        position: RelativeRect.fromLTRB(
                          offset.dx,
                          offset.dy,
                          MediaQuery.of(context).size.width - offset.dx,
                          MediaQuery.of(context).size.height - offset.dy,
                        ),
                        items: [
                          for (var item in logic.rec!.entries)
                            PopupMenuItem(
                              child: Text(item.value),
                              onTap: () {
                                logic.currentId = item.key;
                                logic.currentName = item.value;
                                logic.update();
                              },
                            ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          )
        ],
      ),
      body: StateBuilder<JWRPLogic>(
        builder: (logic) {
          if (logic.loading) {
            return const Center(
              child: CircularProgressIndicator(),
            );
          } else if (logic.message != null) {
            return NetworkError(
              message: logic.message!,
              retry: logic.retry,
            );
          } else {
            return WeekRecommendationList(
              logic.currentId,
              key: ValueKey(logic.currentId),
            );
          }
        },
      ),
    );
  }
}

class WeekRecommendationList extends StatelessWidget {
  const WeekRecommendationList(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Column(
        children: [
          TabBar(
            tabs: [
              Tab(text: "韩漫".tl),
              Tab(text: "日漫".tl),
              Tab(text: "其它".tl),
            ],
          ),
          Expanded(
            child: TabBarView(
              children: [
                for (int i = 0; i <= 2; i++)
                  _WeekRecommendationTabPage(
                    key: ValueKey('${id}_$i'),
                    id: id,
                    index: i,
                  ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 独立保活的每周必看分类标签页，避免任一分类刷新时重建整个 TabBarView 导致白屏闪烁。
class _WeekRecommendationTabPage extends StatefulWidget {
  const _WeekRecommendationTabPage({
    super.key,
    required this.id,
    required this.index,
  });

  final String id;
  final int index;

  @override
  State<_WeekRecommendationTabPage> createState() =>
      _WeekRecommendationTabPageState();
}

class _WeekRecommendationTabPageState extends State<_WeekRecommendationTabPage>
    with AutomaticKeepAliveClientMixin {
  bool _loading = true;
  String? _message;
  List<JmComicBrief> _comics = const [];

  @override
  bool get wantKeepAlive => true;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    if (!mounted) return;
    setState(() {
      _loading = true;
      _message = null;
    });
    final res = await JmNetwork().getWeekRecommendationComics(
      widget.id,
      WeekRecommendationType.values[widget.index],
    );
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (res.error) {
        _message = res.errorMessage;
      } else {
        _comics = res.data;
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    super.build(context);
    if (_loading) {
      return const Center(
        child: CircularProgressIndicator(),
      );
    }
    if (_comics.isEmpty) {
      return NetworkError(
        message: _message ?? "未知错误".tl,
        retry: _load,
      );
    }
    return CustomScrollView(
      key: PageStorageKey('jm_week_${widget.id}_${widget.index}'),
      slivers: [
        SliverGridComics(comics: _comics, sourceKey: "jm"),
      ],
    );
  }
}
