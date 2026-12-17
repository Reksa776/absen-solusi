import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Direktori persisten privat aplikasi untuk foto absensi offline. Bukan
/// folder cache/temp yang dapat dibersihkan OS saat penyimpanan menipis.
/// Kegagalan plugin dilempar agar UI menolak menyimpan ke lokasi tidak aman.
Future<Directory> offlineAttendancePhotoDirectory() async {
  final base = await getApplicationSupportDirectory();
  return Directory('${base.path}/attendance_offline');
}
