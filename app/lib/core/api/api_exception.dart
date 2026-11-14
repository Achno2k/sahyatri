import 'package:dio/dio.dart';

/// Every failure the API client throws.
sealed class ApiException implements Exception {
  const ApiException(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Server answered with an error, normally the `{"error":{code,message,fields}}` envelope.
class ApiError extends ApiException {
  const ApiError({required this.status, required this.code, required String message, this.fields = const {}})
      : super(message);

  final int status;
  final String code;

  /// Field name -> problem, for validation errors.
  final Map<String, String> fields;

  bool get isUnauthorized => status == 401;

  factory ApiError.fromResponse(Response<dynamic> r) {
    final status = r.statusCode ?? 0;
    final data = r.data;
    final err = data is Map ? data['error'] : null;
    if (err is Map) {
      final f = err['fields'];
      return ApiError(
        status: status,
        code: '${err['code'] ?? 'unknown'}',
        message: '${err['message'] ?? 'Something went wrong'}',
        fields: f is Map ? f.map((k, v) => MapEntry('$k', _sentence('$v'))) : const {},
      );
    }
    return ApiError(status: status, code: 'http_$status', message: 'Something went wrong ($status)');
  }
}

/// No usable response: offline, timeout, DNS, TLS.
class NetworkError extends ApiException {
  const NetworkError([super.message = 'Check your internet connection and try again']);
}

ApiException mapDioException(DioException e) {
  if (e.error is ApiException) return e.error as ApiException;
  final r = e.response;
  return r != null ? ApiError.fromResponse(r) : const NetworkError();
}

/// Server field messages are lower case ("must be a valid email"); show them as sentences.
String _sentence(String s) => s.isEmpty ? s : s[0].toUpperCase() + s.substring(1);
