import 'package:pica_comic/network/download_model.dart';

/// 通用测试已下载条目，避免各下载/书库测试重复声明 DownloadedItem 假实现。
class FakeDownloadedItem extends DownloadedItem {
  FakeDownloadedItem({
    String id = 'fake',
    String name = 'fake',
    String subTitle = '',
    List<String> tags = const [],
    DownloadType type = DownloadType.other,
    double? comicSize,
    DateTime? time,
    DateTime? timeValue,
    String? directoryValue,
    List<String>? eps,
    List<int>? downloadedEps,
    Map<String, dynamic>? json,
    bool includeIdNameJson = false,
  }) : this._(
         id,
         name,
         subTitle,
         tags,
         type,
         comicSize,
         eps,
         downloadedEps,
         json,
         includeIdNameJson,
         time,
         timeValue,
         directoryValue,
       );

  FakeDownloadedItem._(
    this.id,
    this.name,
    this.subTitle,
    this.tags,
    this.type,
    this.comicSize,
    this._eps,
    this._downloadedEps,
    this._json,
    this.includeIdNameJson,
    DateTime? time,
    DateTime? timeValue,
    String? directoryValue,
  ) {
    this.time = time ?? timeValue;
    directory = directoryValue;
  }

  @override
  final String id;

  @override
  final String name;

  @override
  final String subTitle;

  @override
  final List<String> tags;

  @override
  final DownloadType type;

  @override
  double? comicSize;

  final List<String>? _eps;
  final List<int>? _downloadedEps;
  final Map<String, dynamic>? _json;
  final bool includeIdNameJson;

  @override
  List<String> get eps => _eps ?? const [];

  @override
  List<int> get downloadedEps => _downloadedEps ?? const [];

  @override
  Map<String, dynamic> toJson() =>
      _json ??
      (includeIdNameJson
          ? {'id': id, 'name': name}
          : const <String, dynamic>{});
}
