import 'package:dio/dio.dart';
import 'package:pica_comic/network/res.dart';
import 'package:pica_comic/request/core/dio_factory.dart';

import '../../utils/translations.dart';

String mapDownloadHttpError(DioException e) {
  if (e.type != DioExceptionType.unknown) {
    return e.message ?? "未知".tl;
  }
  return e.toString().split("\n").elementAtOrNull(1) ?? "Network Error";
}

class DownloadHttpClient {
  DownloadHttpClient._();

  static final DownloadHttpClient instance = DownloadHttpClient._();

  Future<Res<String>> getPlain(
    String url, {
    Map<String, dynamic> headers = const {},
    Duration? receiveTimeout,
    CancelToken? cancelToken,
    ProgressCallback? onReceiveProgress,
  }) async {
    try {
      final response = await DioFactory.downloadDio.get<String>(
        url,
        options: Options(
          headers: headers,
          responseType: ResponseType.plain,
          receiveTimeout: receiveTimeout,
        ),
        cancelToken: cancelToken,
        onReceiveProgress: onReceiveProgress,
      );
      return Res(response.data ?? '');
    } on DioException catch (e) {
      return Res(null, errorMessage: mapDownloadHttpError(e));
    }
  }
}
