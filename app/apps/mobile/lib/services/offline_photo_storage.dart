import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Direktori persisten privat aplikasi untuk foto absensi offline. Bukan
/// folder cache/temp yang dapat dibersihkan OS saat penyimpanan menipis.
/// Kegagalan plugin dilempar agar UI menolak menyimpan ke lokasi tidak aman.
Future<Directory> offlineAttendancePhotoDirectory() async {
  final base = await getApplicationSupportDirectory();
  return Directory('${base.path}/attendance_offline');
}

/// Direktori persisten privat aplikasi untuk foto kunjungan client offline.
Future<Directory> offlineClientVisitPhotoDirectory() async {
  final base = await getApplicationSupportDirectory();
  return Directory('${base.path}/client_visits_offline');
}

/// Direktori privat untuk lampiran pengajuan karyawan yang menunggu jaringan.
Future<Directory> offlineSubmissionAttachmentDirectory() async {
  final base = await getApplicationSupportDirectory();
  return Directory('${base.path}/submissions_offline');
}
