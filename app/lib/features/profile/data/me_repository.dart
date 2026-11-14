import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image_picker/image_picker.dart';

import '../../../core/api/api_client.dart';
import '../../../core/api/api_exception.dart';
import '../../../core/auth/session.dart';

/// The fields of GET /me the profile screens use.
class Me {
  const Me(this.json);
  final Map<String, dynamic> json;

  String get name => json['name'] as String? ?? '';
  String? get gender => json['gender'] as String?;
  String? get phone => json['phone'] as String?;
  String? get email => json['email'] as String?;
  String? get dob => json['dob'] as String?;
  String? get bio => json['bio'] as String?;
  String? get photoUrl => json['photo_url'] as String?;
  num? get ratingAvg => json['rating_avg'] as num?;
  int get ratingCount => json['rating_count'] as int? ?? 0;
}

const maxPhotoBytes = 5 * 1024 * 1024;

/// JPEG, PNG or WebP by magic bytes; null for anything else.
String? imageContentType(Uint8List b) {
  if (b.length >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF) return 'image/jpeg';
  if (b.length >= 8 && b[0] == 0x89 && b[1] == 0x50 && b[2] == 0x4E && b[3] == 0x47) return 'image/png';
  if (b.length >= 12 &&
      String.fromCharCodes(b.sublist(0, 4)) == 'RIFF' &&
      String.fromCharCodes(b.sublist(8, 12)) == 'WEBP') {
    return 'image/webp';
  }
  return null;
}

/// Picks one gallery image; null when the user cancels.
final photoPickerProvider = Provider<Future<XFile?> Function()>(
  (ref) => () => ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, imageQuality: 85),
);

/// Plain dio for the presigned S3 PUT: no base URL, no auth header.
final uploadDioProvider = Provider<Dio>((ref) => Dio());

final meProvider = AsyncNotifierProvider.autoDispose<MeController, Me>(MeController.new);

class MeController extends AutoDisposeAsyncNotifier<Me> {
  ApiClient get _api => ref.read(apiClientProvider);

  @override
  Future<Me> build() async => Me((await _api.get('/me')) as Map<String, dynamic>);

  void _apply(Map<String, dynamic> me) {
    state = AsyncData(Me(me));
    ref.read(sessionProvider.notifier).updateFromMe(me);
  }

  /// PATCH /me. Throws [ApiException]; field errors are in [ApiError.fields].
  Future<void> save(Map<String, dynamic> patch) async =>
      _apply((await _api.patch('/me', data: patch)) as Map<String, dynamic>);

  /// Picks a photo, checks it, uploads it and reloads /me.
  /// Returns false when the user cancelled. Throws [PhotoRejected] or [ApiException].
  Future<bool> changePhoto() async {
    final file = await ref.read(photoPickerProvider)();
    if (file == null) return false;
    final bytes = await file.readAsBytes();
    if (bytes.length > maxPhotoBytes) throw const PhotoRejected('Photo must be 5 MB or smaller');
    final type = imageContentType(bytes);
    if (type == null) throw const PhotoRejected('Use a JPEG, PNG or WebP photo');

    final up = (await _api.post('/me/photo-url', data: {'content_type': type, 'size_bytes': bytes.length}))
        as Map<String, dynamic>;
    try {
      await ref.read(uploadDioProvider).put<void>(
            up['upload_url'] as String,
            data: bytes,
            options: Options(headers: Map<String, dynamic>.from(up['headers'] as Map)),
          );
    } on DioException catch (e) {
      throw mapDioException(e);
    }
    _apply((await _api.get('/me')) as Map<String, dynamic>);
    return true;
  }
}

class PhotoRejected implements Exception {
  const PhotoRejected(this.message);
  final String message;

  @override
  String toString() => message;
}
