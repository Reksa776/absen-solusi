-- Waktu kejadian asli dari perangkat (offline queue) yang sudah tervalidasi.
-- timestamp_server tetap menjadi waktu penerimaan server untuk audit trail.
ALTER TABLE `attendance_logs`
  ADD COLUMN `client_captured_at` DATETIME(3) NULL AFTER `timestamp_server`;
