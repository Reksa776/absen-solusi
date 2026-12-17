-- Grant DB untuk seluruh tabel skema saat ini.
-- Jalankan sebagai akun migrator setelah `prisma migrate deploy`.
-- Runtime mendapat DML penuh pada schema, lalu UPDATE/DELETE pada audit_logs
-- dicabut agar audit tetap append-only (SELECT + INSERT saja).

REVOKE ALL PRIVILEGES ON `absensi_dev`.* FROM 'absensi_app'@'127.0.0.1';
GRANT SELECT, INSERT, UPDATE, DELETE ON `absensi_dev`.* TO 'absensi_app'@'127.0.0.1';
REVOKE UPDATE, DELETE ON `absensi_dev`.`audit_logs` FROM 'absensi_app'@'127.0.0.1';

REVOKE ALL PRIVILEGES ON `absensi_dev`.* FROM 'absensi_app'@'localhost';
GRANT SELECT, INSERT, UPDATE, DELETE ON `absensi_dev`.* TO 'absensi_app'@'localhost';
REVOKE UPDATE, DELETE ON `absensi_dev`.`audit_logs` FROM 'absensi_app'@'localhost';

FLUSH PRIVILEGES;
