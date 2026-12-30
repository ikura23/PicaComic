/// The site assigns slices by the photo chapter and filename stem.
/// Ignore CDN query strings, fragments and the actual extension length.
({String epsId, String pictureName}) parseJmPhoto(
  String link,
  String fallback,
) {
  final parts = Uri.tryParse(link)?.pathSegments ?? const <String>[];
  final filename = parts.lastOrNull ?? '';
  final dot = filename.lastIndexOf('.');
  final chapter = parts.length >= 3 && parts[parts.length - 3] == 'photos'
      ? parts[parts.length - 2]
      : '';
  return (
    epsId: RegExp(r'^[0-9]+$').hasMatch(chapter) ? chapter : fallback,
    pictureName: dot > 0 ? filename.substring(0, dot) : filename,
  );
}

bool isJmGif(String link) =>
    Uri.tryParse(link)?.path.toLowerCase().endsWith('.gif') ?? false;

String jmPhotoCacheKey(String link, String epsId) =>
    'jm-photo-v2:$epsId:${link.split(RegExp(r'[?#]')).first}';
