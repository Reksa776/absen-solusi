-- Kunjungan client offline: waktu kejadian asli perangkat dan idempotensi
-- berdasarkan Idempotency-Key per member agar retry tidak membuat log ganda.
ALTER TABLE `client_visit_logs`
  ADD COLUMN `client_captured_at` DATETIME(3) NULL AFTER `timestamp_server`,
  ADD COLUMN `idempotency_key` VARCHAR(128) NULL AFTER `client_captured_at`;

CREATE UNIQUE INDEX `client_visit_logs_tenant_member_idempotency_key`
  ON `client_visit_logs` (`tenant_id`, `member_id`, `idempotency_key`);
