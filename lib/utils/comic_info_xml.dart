/// 标准 `ComicInfo.xml` 元数据模型（兼容 Komga / Kavita / LANraragi / EhViewer）。
class ComicInfoMetadata {
  const ComicInfoMetadata({
    this.title = '',
    this.alternateTitle = '',
    this.author = '',
    this.summary = '',
    this.tags = const [],
    this.web = '',
    this.pageCount = 0,
    this.languageIso = '',
  });

  final String title;
  final String alternateTitle;
  final String author;
  final String summary;
  final List<String> tags;
  final String web;
  final int pageCount;
  final String languageIso;

  bool get isEmpty =>
      title.isEmpty &&
      author.isEmpty &&
      summary.isEmpty &&
      tags.isEmpty &&
      web.isEmpty;

  /// 生成规范的 `ComicInfo.xml` 文本内容。
  String toXmlString() {
    final buf = StringBuffer()
      ..writeln('<?xml version="1.0" encoding="utf-8"?>')
      ..writeln(
          '<ComicInfo xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance" xmlns:xsd="http://www.w3.org/2001/XMLSchema">');
    if (title.trim().isNotEmpty) {
      buf.writeln('  <Title>${_escapeXml(title.trim())}</Title>');
      buf.writeln('  <Series>${_escapeXml(title.trim())}</Series>');
    }
    if (alternateTitle.trim().isNotEmpty) {
      buf.writeln(
          '  <AlternateSeries>${_escapeXml(alternateTitle.trim())}</AlternateSeries>');
    }
    if (author.trim().isNotEmpty) {
      buf.writeln('  <Writer>${_escapeXml(author.trim())}</Writer>');
    }
    if (summary.trim().isNotEmpty) {
      buf.writeln('  <Summary>${_escapeXml(summary.trim())}</Summary>');
    }
    final cleanTags = tags
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();
    if (cleanTags.isNotEmpty) {
      buf.writeln('  <Tags>${_escapeXml(cleanTags.join(', '))}</Tags>');
      buf.writeln('  <Genre>${_escapeXml(cleanTags.join(', '))}</Genre>');
    }
    if (web.trim().isNotEmpty) {
      buf.writeln('  <Web>${_escapeXml(web.trim())}</Web>');
    }
    if (pageCount > 0) {
      buf.writeln('  <PageCount>$pageCount</PageCount>');
    }
    if (languageIso.trim().isNotEmpty) {
      buf.writeln(
          '  <LanguageISO>${_escapeXml(languageIso.trim())}</LanguageISO>');
    }
    buf.writeln('</ComicInfo>');
    return buf.toString();
  }

  /// 从 `ComicInfo.xml` 文本轻量解析元数据（零第三方 XML 依赖）。
  static ComicInfoMetadata? parseXmlString(String xmlText) {
    if (!xmlText.contains('<ComicInfo')) return null;
    String readTag(String tagName) {
      final reg = RegExp(
        '<$tagName[^>]*>([\\s\\S]*?)</$tagName>',
        caseSensitive: false,
      );
      final match = reg.firstMatch(xmlText);
      if (match == null) return '';
      return _unescapeXml(match.group(1) ?? '').trim();
    }

    final series = readTag('Series');
    final title = readTag('Title').isNotEmpty ? readTag('Title') : series;
    final alt = readTag('AlternateSeries');
    final writer = readTag('Writer');
    final penciller = readTag('Penciller');
    final author = writer.isNotEmpty ? writer : penciller;
    final summary = readTag('Summary');
    final web = readTag('Web');
    final pageCount = int.tryParse(readTag('PageCount')) ?? 0;
    final lang = readTag('LanguageISO');

    final tagSet = <String>{};
    for (final rawField in [
      readTag('Tags'),
      readTag('Genre'),
      readTag('Characters'),
      readTag('Teams'),
    ]) {
      if (rawField.isEmpty) continue;
      for (final part in rawField.split(RegExp(r'[,，;；]'))) {
        final t = part.trim();
        if (t.isNotEmpty) tagSet.add(t);
      }
    }

    final meta = ComicInfoMetadata(
      title: title,
      alternateTitle: alt,
      author: author,
      summary: summary,
      tags: tagSet.toList(),
      web: web,
      pageCount: pageCount,
      languageIso: lang,
    );
    return meta.isEmpty ? null : meta;
  }
}

String _escapeXml(String input) {
  return input
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;')
      .replaceAll("'", '&apos;');
}

String _unescapeXml(String input) {
  return input
      .replaceAll('&quot;', '"')
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&amp;', '&');
}
