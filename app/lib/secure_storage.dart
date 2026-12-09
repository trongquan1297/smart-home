import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// Bộ nhớ an toàn dùng chung (token đăng nhập, địa chỉ máy chủ, cài đặt nhỏ).
///
/// iOS: mức Keychain "sau lần mở khoá đầu tiên" (kSecAttrAccessibleAfterFirstUnlock) thay cho mặc định "khi đang mở khoá",
/// để Siri / Phím tắt (ios/Runner/MSmartAPI.swift) và callback geofence chạy nền đọc được token cả khi màn hình khoá.
/// Vẫn không đọc được sau khi iPhone khởi động lại mà chưa mở khoá lần nào; dữ liệu không đồng bộ iCloud, không chuyển sang máy khác.
const secureStorage = FlutterSecureStorage(iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock));

/// Khoá ghi lại đã chuyển token cũ (lưu với mức "khi đang mở khoá") sang mức mới.
const _migratedKey = 'keychain_first_unlock_v1';

/// Ghi lại token và địa chỉ máy chủ một lần với mức truy cập mới. Plugin đọc được mục ở mọi mức; khi ghi, mục ở mức
/// khác bị xoá rồi thêm lại ở mức mới. Gọi lúc app mở (máy đang mở khoá).
Future<void> migrateKeychainAccessibility() async {
  if (await secureStorage.read(key: _migratedKey) != null) return;
  for (final k in const ['token', 'refresh_token', 'api_url']) {
    final v = await secureStorage.read(key: k);
    if (v != null) await secureStorage.write(key: k, value: v);
  }
  await secureStorage.write(key: _migratedKey, value: '1');
}
