// The purpose of this file is to translate tags

// Thanks:
// https://github.com/scooderic/exhentai-tags-chinese-translation
// https://www.wikipedia.org/
// https://ehwiki.org/
// https://hitomi.la/alltags-a.html
// https://translate.google.com/
// https://poe.com/
// https://nhentai.net/tags/
// https://github.com/EhTagTranslation/Database/tree/master/database

import 'dart:convert';
import 'package:pica_comic/foundation/pair.dart';
import 'package:flutter/services.dart';
import 'package:pica_comic/foundation/app.dart';
import 'package:pica_comic/utils/extensions.dart';

extension TagsTranslation on String {
  static final Map<String, Map<String, String>> _data = {};

  static Future<void> readData() async {
    var data = await _loadTagData("assets/tags.json");
    if (App.locale.countryCode == 'TW') {
      data = mergeTagData(
        data,
        await _loadTagData("assets/tags_tw.json"),
      );
    }
    _data
      ..clear()
      ..addAll(data);
  }

  static Future<Map<String, Map<String, String>>> _loadTagData(
      String fileName) async {
    var data = await rootBundle.load(fileName);
    List<int> bytes =
        data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    return parseTagData(const Utf8Decoder().convert(bytes));
  }

  /// Parses a full tag table or a sparse override table in file order.
  static Map<String, Map<String, String>> parseTagData(String source) {
    final result = <String, Map<String, String>>{};
    const JsonDecoder().convert(source).forEach((key, value) {
      final tags = <String, String>{};
      value.forEach((key1, value1) {
        tags[key1] = value1;
      });
      result[key] = tags;
    });
    return result;
  }

  /// Applies [overlay] on top of [base]. A legacy full table works too;
  /// namespace and key order from [base] are preserved.
  static Map<String, Map<String, String>> mergeTagData(
      Map<String, Map<String, String>> base,
      Map<String, Map<String, String>> overlay) {
    final result = <String, Map<String, String>>{
      for (final entry in base.entries)
        entry.key: Map<String, String>.from(entry.value)
    };
    for (final entry in overlay.entries) {
      result
          .putIfAbsent(entry.key, () => <String, String>{})
          .addAll(entry.value);
    }
    return result;
  }

  static bool _haveNamespace(String key) {
    return _data.containsKey(key);
  }

  /// 对tag进行处理后进行翻译: 代表'或'的分割符'|', namespace.
  static String _translateTags(String tag) {
    if (tag.contains('|')) {
      var splits = tag.split(' | ');
      if (splits.length == 1) {
        // tag 含 '|' 但不含完整分隔符 ' | ', 按单个 '|' 兜底分割
        splits = tag.split('|');
      }
      return enTagsTranslations[splits[0].trim()] ??
          (splits.length > 1 ? enTagsTranslations[splits[1].trim()] : null) ??
          tag;
    } else if (tag.contains(':')) {
      var splits = tag.split(':');
      if (splits.length > 1 && _haveNamespace(splits[0])) {
        return translationTagWithNamespace(splits[1], splits[0]);
      } else {
        return tag;
      }
    } else {
      return enTagsTranslations[tag] ?? tag;
    }
  }

  /// translate tag's text to chinese
  /// *hitomi: exclude gender symbol
  String get translateTagsToCN {
    if (endsWith(" ♀")) {
      return "${_translateTags(replaceLast(" ♀", ''))} ♀";
    } else if (contains(" ♂")) {
      return "${_translateTags(replaceLast(" ♂", ''))} ♂";
    }
    return _translateTags(this);
  }

  static String translationTagWithNamespace(String text, String namespace) {
    text = text.toLowerCase();
    if (text != "reclass" && text.endsWith('s')) {
      text.replaceLast('s', '');
    }
    return switch (namespace) {
      "male" => maleTags[text] ?? text,
      "female" => femaleTags[text] ?? text,
      "mixed" => mixedTags[text] ?? text,
      "other" => otherTags[text] ?? text,
      "parody" => parodyTags[text] ?? text,
      "character" => characterTranslations[text] ?? text,
      "group" => groupTags[text] ?? text,
      "cosplayer" => cosplayerTags[text] ?? text,
      "reclass" => reclassTags[text] ?? text,
      "language" => languageTranslations[text] ?? text,
      "artist" => artistTags[text] ?? text,
      _ => text.translateTagsToCN
    };
  }

  String _categoryTextDynamic(String c) {
    if (App.locale.languageCode == "zh") {
      return translateTagsCategoryToCN;
    } else {
      return this;
    }
  }

  String get categoryTextDynamic => _categoryTextDynamic(this);

  String get translateTagsCategoryToCN =>
      tagsCategoryTranslations[this] ?? this;

  get tagsCategoryTranslations => switch (App.locale.countryCode) {
        "CN" => tagsCategoryTranslationsCN,
        "TW" => tagsCategoryTranslationsTW,
        _ => tagsCategoryTranslationsCN
      };

  static const tagsCategoryTranslationsCN = {
    "language": "语言",
    "artist": "画师",
    "male": "男性",
    "female": "女性",
    "mixed": "混合",
    "other": "其它",
    "parody": "原作",
    "Series": "原作",
    "character": "角色",
    "group": "团队",
    "cosplayer": "Coser",
    "reclass": "重新分类",
    "Languages": "语言",
    "Artists": "画师",
    "Characters": "角色",
    "Groups": "团队",
    "Tags": "标签",
    "Parodies": "原作",
    "Categories": "分类",
    "Category": "分类",
    "Time": "时间",
    "uploader": "上传者",
    "Uploader": "上传者"
  };

  static const tagsCategoryTranslationsTW = {
    "language": "語言",
    "artist": "畫師",
    "male": "男性",
    "female": "女性",
    "mixed": "混合",
    "other": "其他",
    "parody": "原作",
    "Series": "原作",
    "character": "角色",
    "group": "團隊",
    "cosplayer": "Coser",
    "reclass": "重新分類",
    "Languages": "語言",
    "Artists": "畫師",
    "Characters": "角色",
    "Groups": "團隊",
    "Tags": "標籤",
    "Parodies": "原作",
    "Categories": "分類",
    "Category": "分類",
    "Time": "時間",
    "uploader": "上傳者",
    "Uploader": "上傳者"
  };

  static Map<String, String> get maleTags => _data["male"] ?? const {};

  static Map<String, String> get femaleTags => _data["female"] ?? const {};

  static Map<String, String> get languageTranslations =>
      _data["language"] ?? const {};

  static Map<String, String> get parodyTags => _data["parody"] ?? const {};

  static Map<String, String> get characterTranslations =>
      _data["character"] ?? const {};

  static Map<String, String> get otherTags => _data["other"] ?? const {};

  static Map<String, String> get mixedTags => _data["mixed"] ?? const {};

  static Map<String, String> get characterTags =>
      _data["character"] ?? const {};

  static Map<String, String> get artistTags => _data["artist"] ?? const {};

  static Map<String, String> get groupTags => _data["group"] ?? const {};

  static Map<String, String> get cosplayerTags =>
      _data["cosplayer"] ?? const {};

  static Map<String, String> get reclassTags => _data["reclass"] ?? const {};

  /// English to chinese translations
  ///
  /// Not include artists and group
  static MultipleMap<String, String> get enTagsTranslations => MultipleMap([
        maleTags,
        femaleTags,
        languageTranslations,
        parodyTags,
        characterTranslations,
        otherTags,
        mixedTags
      ]);
}

extension MapExtensions<S, T> on Map<S, T> {}

/// Match the start of a tag, the last word, or part of its translation.
bool matchesTag(String text, String key, String translation) {
  if (text.isEmpty) return false;
  if (key.startsWith(text) || translation.contains(text)) return true;
  final space = key.lastIndexOf(' ');
  return space >= 0 && key.startsWith(text, space + 1);
}

void appendTagSuggestions(String text, List<Pair<String, TranslationType>> result,
    {int limit = 200}) {
  if (text.trim().isEmpty || result.length >= limit) return;
  for (final (tags, type) in [
    (TagsTranslation.femaleTags, TranslationType.female),
    (TagsTranslation.maleTags, TranslationType.male),
    (TagsTranslation.parodyTags, TranslationType.parody),
    (TagsTranslation.characterTranslations, TranslationType.character),
    (TagsTranslation.otherTags, TranslationType.other),
    (TagsTranslation.mixedTags, TranslationType.mixed),
    (TagsTranslation.languageTranslations, TranslationType.language),
    (TagsTranslation.artistTags, TranslationType.artist),
    (TagsTranslation.groupTags, TranslationType.group),
    (TagsTranslation.cosplayerTags, TranslationType.cosplayer),
  ]) {
    for (final entry in tags.entries) {
      if (!matchesTag(text, entry.key, entry.value)) continue;
      result.add(Pair(entry.key, type));
      if (result.length >= limit) return;
    }
  }
}

enum TranslationType {
  female,
  male,
  mixed,
  language,
  other,
  group,
  artist,
  cosplayer,
  parody,
  character,
  reclass
}

class MultipleMap<S, T> {
  final List<Map<S, T>> maps;

  MultipleMap(this.maps);

  T? operator [](S key) {
    for (var map in maps) {
      var value = map[key];
      if (value != null) {
        return value;
      }
    }
    return null;
  }
}
