import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../config.dart';
import 'api_exception.dart';
import 'token_store.dart';

final tokenStoreProvider = Provider<TokenStore>((ref) => TokenStore());

final apiClientProvider = Provider<ApiClient>(
  (ref) => ApiClient(baseUrl: apiBaseUrl, tokens: ref.watch(tokenStoreProvider)),
);

/// JSON client for /v1. Attaches the access token, refreshes it once on 401
/// (one refresh in flight at a time) and retries. Throws [ApiException] only.
class ApiClient {
  ApiClient({required String baseUrl, required this.tokens, HttpClientAdapter? adapter}) {
    final opts = BaseOptions(
      baseUrl: baseUrl,
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 20),
      contentType: Headers.jsonContentType,
    );
    dio = Dio(opts);
    _bare = Dio(opts);
    if (adapter != null) {
      dio.httpClientAdapter = adapter;
      _bare.httpClientAdapter = adapter;
    }
    dio.interceptors.add(InterceptorsWrapper(onRequest: _attachToken, onError: _onError));
  }

  final TokenStore tokens;
  late final Dio dio;
  late final Dio _bare; // no interceptors: used for /auth/refresh

  /// Called when the refresh token is rejected and the tokens have been wiped.
  void Function()? onSessionExpired;

  Future<Tokens?>? _refreshing;

  Future<dynamic> get(String path, {Map<String, dynamic>? query}) =>
      _send(() => dio.get(path, queryParameters: query));

  /// `auth: false` for endpoints that take no access token (sign-in). Their 401s never trigger a refresh.
  Future<dynamic> post(String path, {Object? data, bool auth = true}) =>
      _send(() => dio.post(path, data: data, options: Options(extra: {'auth': auth})));

  Future<dynamic> patch(String path, {Object? data}) => _send(() => dio.patch(path, data: data));

  Future<dynamic> put(String path, {Object? data}) => _send(() => dio.put(path, data: data));

  Future<dynamic> delete(String path) => _send(() => dio.delete(path));

  Future<dynamic> _send(Future<Response<dynamic>> Function() call) async {
    try {
      return (await call()).data;
    } on DioException catch (e) {
      throw mapDioException(e);
    }
  }

  /// Single-flight: concurrent callers share one refresh request.
  /// Returns null when there is no session or the server rejected the refresh token.
  Future<Tokens?> refresh() => _refreshing ??= _doRefresh().whenComplete(() => _refreshing = null);

  Future<Tokens?> _doRefresh() async {
    final current = await tokens.read();
    if (current == null) return null;
    final epoch = tokens.epoch;
    try {
      final r = await _bare.post('/auth/refresh', data: {'refresh_token': current.refresh});
      if (tokens.epoch != epoch) return null; // signed out or switched account meanwhile
      final next = Tokens.fromJson(r.data as Map<String, dynamic>);
      await tokens.save(next, rotation: true);
      return next;
    } on DioException catch (e) {
      if (tokens.epoch != epoch) return null;
      final status = e.response?.statusCode;
      if (status == 401 || status == 403) {
        await tokens.clear();
        onSessionExpired?.call();
        return null;
      }
      throw mapDioException(e); // offline or server error: keep the session, let the caller retry later
    }
  }

  Future<void> _attachToken(RequestOptions o, RequestInterceptorHandler h) async {
    if (o.extra['auth'] != false) {
      final t = await tokens.read();
      o.extra['epoch'] = tokens.epoch;
      if (t != null) o.headers['Authorization'] = 'Bearer ${t.access}';
    }
    h.next(o);
  }

  Future<void> _onError(DioException e, ErrorInterceptorHandler h) async {
    final req = e.requestOptions;
    if (e.response?.statusCode != 401 || req.extra['auth'] == false || req.extra['retried'] == true) {
      return h.next(e);
    }
    // Never replay a request from an earlier login under the current one.
    if (req.extra['epoch'] != tokens.epoch) return h.next(e);
    Tokens? fresh;
    try {
      final current = await tokens.read();
      // Another request already refreshed while this one was in flight: just retry with the new token.
      fresh = current != null && req.headers['Authorization'] != 'Bearer ${current.access}' ? current : await refresh();
    } on ApiException catch (err) {
      return h.next(DioException(requestOptions: req, error: err));
    }
    if (fresh == null || req.extra['epoch'] != tokens.epoch) return h.next(e);
    req.extra['retried'] = true;
    try {
      h.resolve(await dio.fetch(req));
    } on DioException catch (retryErr) {
      h.next(retryErr);
    }
  }
}
