import 'package:flutter_secure_storage/flutter_secure_storage.dart';

class Tokens {
  const Tokens(this.access, this.refresh);

  /// From a TokenPair or AuthResponse body.
  factory Tokens.fromJson(Map<String, dynamic> j) => Tokens(j['access_token'] as String, j['refresh_token'] as String);
  final String access;
  final String refresh;
}

/// Tokens live only in Keychain / Keystore. Cached in memory after the first read.
class TokenStore {
  TokenStore([FlutterSecureStorage? storage]) : _storage = storage ?? const FlutterSecureStorage();

  static const _accessKey = 'access_token';
  static const _refreshKey = 'refresh_token';

  final FlutterSecureStorage _storage;
  Tokens? _cache;
  bool _loaded = false;

  /// Changes when the login is replaced or ended, not when a refresh rotates the tokens.
  /// Lets the API client tell "same session, newer token" from "different session".
  int get epoch => _epoch;
  int _epoch = 0;

  Future<Tokens?> read() async {
    if (_loaded) return _cache;
    final access = await _storage.read(key: _accessKey);
    final refresh = await _storage.read(key: _refreshKey);
    _cache = access != null && refresh != null ? Tokens(access, refresh) : null;
    _loaded = true;
    return _cache;
  }

  /// [rotation]: true when /auth/refresh rotated the pair of the same session.
  Future<void> save(Tokens t, {bool rotation = false}) async {
    if (!rotation) _epoch++;
    _cache = t;
    _loaded = true;
    await _storage.write(key: _accessKey, value: t.access);
    await _storage.write(key: _refreshKey, value: t.refresh);
  }

  Future<void> clear() async {
    _epoch++;
    _cache = null;
    _loaded = true;
    await _storage.delete(key: _accessKey);
    await _storage.delete(key: _refreshKey);
  }
}
