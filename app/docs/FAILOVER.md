# Failover API dan database

Flutter memakai `http://103.93.132.214:3013` sebagai API utama dan
`http://192.168.18.70:3000` sebagai cadangan LAN. Pemeriksaan memakai
`/api/health/ready`. Endpoint utama diperiksa kembali secara berkala.
GET dan HEAD dapat dicoba ulang jika jaringan gagal atau gateway menjawab
502, 503, atau 504. Permintaan perubahan data dikirim sekali. Jika respons
hilang, periksa hasil di riwayat sebelum mengirim ulang.

Kedua server API harus memakai database yang sama atau database dengan
failover terkoordinasi, konfigurasi sesi yang sama, serta penyimpanan berkas
yang dapat diakses keduanya. HTTP publik tidak mengenkripsi kredensial atau
data. Gunakan HTTPS dengan sertifikat valid sebelum penggunaan produksi.

## Database

Gunakan `103.93.132.214` sebagai primary dan `100.110.185.63` sebagai
standby jika keduanya memang server MariaDB yang direplikasi. Pastikan port,
nama database, akun, dan konektivitas VPN sesuai instalasi. Jangan membuka
port database ke internet umum.

Siapkan replikasi, promosi standby, dan fencing primary melalui pengelola
database eksternal. Aplikasi tidak menyalin data atau mempromosikan server.
Failover aplikasi hanya memilih standby yang dapat dihubungi dan memiliki
`@@global.read_only = 0`. Primary lama harus dipagari sebelum standby
dipromosikan. Tanpa koordinasi ini dua server dapat menerima penulisan
berbeda.

Setelah replikasi dan fencing teruji, isi konfigurasi lingkungan web dan
worker yang sama. Ganti kredensial dan nama database dengan nilai sebenarnya.

```dotenv
DATABASE_URL="mysql://absensi:URL_ENCODED_PASSWORD@103.93.132.214:3306/absensi"
DATABASE_FAILOVER_ENABLED="true"
DATABASE_FAILOVER_URL="mysql://absensi:URL_ENCODED_PASSWORD@100.110.185.63:3306/absensi"
```

Jika memakai `APP_DATABASE_URL`, isi juga `APP_DATABASE_FAILOVER_URL`
dengan akun runtime yang sesuai. Gunakan koneksi privat atau TLS yang
diamankan untuk kedua server.

Proses memeriksa database tiap 10 detik. Setelah beralih, proses tetap
menggunakan standby sampai di-restart. Transaksi yang terputus tidak
diulang otomatis. Sebelum kembali ke primary, sinkronkan data dan pastikan
hanya satu server writable, lalu restart web dan worker secara terkoordinasi.
