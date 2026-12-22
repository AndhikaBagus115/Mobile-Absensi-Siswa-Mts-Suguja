# Penerapan notifikasi tahap 5

Lingkup C07, C08 dan D05. Migrasi 005 melanjutkan migrasi keamanan dan integritas 001–004. Kode worker, penjadwalan, serta pengujian tersedia di repository. Penerapan pada backend sekolah tetap dilakukan admin.

## Cara kerja

1. Transaksi scan, presensi manual dan keputusan surat menciptakan kejadian melalui trigger tahap 2. Transaksi yang gagal tidak meninggalkan kejadian.
2. Permintaan dari guru yang berhak dapat mencoba pengiriman langsung melalui `send-push`. Worker `process-push` secara terjadwal mengambil antrean yang jatuh tempo, termasuk scan yang tidak memanggil fungsi pengiriman dari aplikasi. Dua jalur memakai lease yang sama.
3. Server membaca relasi anak dengan seluruh akun orangtua aktif setiap kali job diklaim. Satu identitas acak milik akun orangtua berlaku untuk semua anak dan perangkat dengan akun tersebut. Aplikasi tidak menggunakan NIS sebagai alias, tidak menetapkan target berdasarkan pilihan anak, dan tidak memiliki REST key. Push pada layar terkunci bersifat umum tanpa nama, NIS, kelas, ID siswa, atau isi surat.
4. Antarmuka pemrosesan surat dan presensi manual menyatakan hasil penyimpanan serta status pengiriman secara terpisah. Inbox orangtua membaca kejadian yang sudah tersimpan melalui RPC `siab_child_push_inbox`, memeriksa relasi anak, menggunakan ID kejadian untuk tanda baca, dan tetap tersedia jika izin push ditolak atau provider gagal. Inbox membatasi hasil pada 50 kejadian terbaru dalam 30 hari per anak. Pengumuman sekolah tetap dimuat melalui jalur sebelumnya.

SDK Flutter yang terpasang menggunakan identitas acak 64 karakter dari RPC terautentikasi. Login dan logout SDK diserialkan, termasuk logout yang terjadi ketika login SDK belum selesai. OneSignal mendokumentasikan bahwa Token Identity Verification belum didukung Flutter, dan metode `loginWithJWT` pada paket yang dikunci ditandai tidak diimplementasikan. Jaga identitas acak tetap privat. Aktifkan toggle Identity Verification setelah semua platform mampu menggunakannya. Perlindungan klaim identitas dengan JWT provider tetap memerlukan dukungan SDK yang sesuai. [Identity verification](https://documentation.onesignal.com/docs/en/identity-verification).

## Hasil pengiriman dan retry

| Status database | Arti |
| --- | --- |
| `pending` | Kejadian tersimpan dan menunggu claim |
| `sending` | Worker atau fungsi staff memegang lease 2 menit |
| `accepted` | Provider membuat pesan dengan ID yang valid, tanpa error yang dilaporkan |
| `partial` | Provider memberi ID pesan tetapi melaporkan kekeliruan target atau jumlah penerima tidak valid |
| `no_recipients` | Tidak ada identitas penerima aktif, atau provider menyatakan tidak ada penerima |
| `failed` dengan `next_attempt_at` | Gangguan sementara, dijadwalkan ulang |
| `failed` tanpa `next_attempt_at` | Kegagalan terminal, termasuk key/konfigurasi ditolak atau batas percobaan habis |
| `superseded`, `expired` | Kejadian tidak lagi berlaku atau sudah berumur satu hari |

OneSignal mungkin mengembalikan ID pesan tanpa angka penerima. ID yang valid menandakan penerimaan oleh provider. Bukti perangkat menerima notifikasi harus diperiksa pada perangkat atau laporan delivery provider. Status `partial` menyimpan ID pesan agar admin dapat meninjau hasilnya sebelum mencoba pengiriman lagi dan menghindari duplikasi. [API pesan](https://documentation.onesignal.com/reference/create-message).

Timeout, HTTP 408/429/5xx dan respons provider yang tidak dapat dipastikan memakai UUID kejadian yang sama saat retry. Maksimal enam percobaan selama satu hari, backoff mulai satu menit dan menghormati `Retry-After`. Lease token berubah saat claim berikutnya sehingga respons lama tidak dapat menimpa hasil baru. Pesan superseded tidak dikirim ulang. Kunci idempotensi provider memiliki jendela 30 hari, lebih panjang dari batas retry SIAB. [Idempotensi](https://documentation.onesignal.com/reference/idempotent-notification-requests), [rate limits](https://documentation.onesignal.com/reference/rate-limits).

## Urutan penerapan

1. Ikuti [tahap 2](SECURITY_STAGE_2.md), [tahap 3](DATA_INTEGRITY_STAGE_3.md) dan [tahap 4](ATTENDANCE_CONSISTENCY_STAGE_4.md). Backup dan uji pada staging. Terapkan SQL 001 → 002 → 003 → 004 → [005](../supabase/migrations/202612210005_push_delivery_worker.sql). Migrasi 005 mencabut RPC penyelesaian `siab_finish_push_event` lama, sehingga fungsi `send-push` wajib diperbarui pada jendela penerapan yang sama. Migrasi tidak menjalankan pengiriman atau menjadwalkan Cron.
2. Pada OneSignal, pastikan App ID benar, konfigurasi FCM Android tersedia, dan REST key lama sudah dirotasi sesuai tahap 2. Simpan `ONESIGNAL_APP_ID` dan `ONESIGNAL_REST_API_KEY` sebagai Edge Function Secrets. Gunakan project URL, anon key, dan service-role key yang disediakan runtime Supabase. Kunci rahasia hanya untuk backend.
3. Buat nilai acak minimal 32 karakter khusus untuk worker (disarankan 32 byte acak dalam format hex). Simpan sebagai `SIAB_PUSH_WORKER_SECRET` di Edge Function Secrets. Gunakan nilai yang sama untuk Vault secret `siab_push_worker_secret`. Simpan URL project hosted Supabase, tanpa path, dalam Vault secret `siab_push_project_url`. Gunakan dashboard atau secret manager agar nilai tetap tersimpan secara privat.
4. Deploy kedua Edge Function dengan folder bersama `supabase/functions/_shared/` tersedia pada paket deploy. Dari root repository yang sudah ditautkan ke project staging/produksi yang benar, jalankan:

   ```powershell
   supabase functions deploy send-push
   supabase functions deploy process-push --no-verify-jwt
   ```

   `send-push` memverifikasi sesi melalui Auth dan otorisasi kelas melalui RPC. `process-push` memverifikasi HMAC-SHA256 pada timestamp dengan toleransi lima menit. Worker mengambil target dan isi pesan dari server. Header penjadwalan hanya memuat timestamp dan signature, sehingga secret dedicated tetap privat di Vault.
5. Aktifkan Supabase Cron (`pg_cron`), `pg_net`, dan `pgcrypto` (fungsi `hmac` pada schema `extensions`) melalui dashboard. Vault harus tersedia. Tinjau dan jalankan [05_stage5_schedule.sql](../supabase/ops/05_stage5_schedule.sql) di SQL Editor admin. Job `siab-process-push-stage5` berjalan satu kali per menit dan mengambil hingga 50 kejadian, dengan maksimal 10 request provider simultan. Pantau antrean saat jam masuk/pulang. Sesuaikan interval dengan kapasitas sekolah serta batas provider dan platform. [Scheduling Edge Functions](https://supabase.com/docs/guides/functions/schedule-functions).
6. Pasang APK terbaru, login melalui OTP, dan izinkan push pada perangkat uji. Pastikan pengguna dan anak tautan benar. Gunakan data staging atau siswa aktif khusus uji yang disetujui sekolah. Jalankan [skrip verifikasi](../supabase/ops/05_stage5_verify.sql) untuk melihat status antrean dan hak eksekusi RPC tanpa membaca alias atau secret.

Untuk menghentikan worker sebelum perubahan konfigurasi atau saat menyalin database, jalankan `select cron.unschedule('siab-process-push-stage5');` pada project yang tepat. Rotasi secret worker saat memindahkan staging/produksi agar scheduler dari salinan lama tidak dapat memicu worker produksi. Kegagalan 401/403/404 yang terminal memerlukan pemeriksaan konfigurasi dan deployment sebelum mencoba event baru. Audit event lama secara individual berdasarkan ID, umur, dan status. Pertahankan UUID dari percobaan yang hasilnya belum pasti.

## Pemeriksaan setelah penerapan

| Skenario | Kriteria |
| --- | --- |
| Orangtua terhubung ke dua anak | Dua transaksi anak yang berbeda menghasilkan pesan yang ditargetkan ke identitas orangtua yang sama, dengan UUID kejadian yang berbeda. Inbox setiap anak menampilkan kejadian miliknya |
| Anak ditautkan ke dua orangtua | Identitas kedua orangtua aktif dipilih jika telah terdaftar. Ayah/ibu yang hubungan atau akun telah dicabut tidak dipilih pada claim berikutnya |
| Scan masuk dan pulang tanpa panggilan `send-push` dari klien | Kejadian yang berlaku diklaim worker dan hasil provider tercatat |
| Guru memutuskan surat | Keputusan dan event disimpan atomik. Status pengiriman ditampilkan terpisah dari hasil keputusan |
| Provider timeout atau 429 | Retry tercatat dengan delay dan UUID sama, lease lama tidak dapat menyelesaikan job baru |
| Provider 200 tanpa target atau ID kosong | Status `no_recipients` tercatat. UI menunjukkan penerima belum tersedia |
| Provider memberi ID plus error target | Status `partial` dan ID provider tercatat untuk peninjauan |
| Worker tanpa signature atau user biasa mengakses RPC klaim/finish | Ditolak sebelum call provider |
| Push dimatikan, aplikasi dibuka | Inbox server tetap menampilkan kejadian anak berhak. Relasi dicabut menyebabkan penolakan read |
| Logout saat registrasi push masih berjalan | SDK melepaskan identitas dan membersihkan notifikasi Android sebelum identitas lain dapat diregistrasikan |

Pengujian lokal menggunakan HTTP sintetis dan PostgreSQL PGlite. Verifikasi delivery nyata memerlukan konfigurasi provider dan worker yang sudah aktif. Claim target memeriksa relasi terbaru. Pesan yang sudah diterima provider sebelum pencabutan relasi masih dapat sampai ke perangkat, sehingga isi pesan dibuat umum untuk meminimalkan data yang terlihat.

Perbaikan pengelolaan profil, jumlah surat, pagination dan lifecycle polling dilanjutkan pada [tahap 6](PROFILE_PERFORMANCE_STAGE_6.md) setelah migrasi 005.

```powershell
flutter test --no-pub
flutter analyze --no-pub
npx --yes deno test --config supabase/deno.json --allow-read --allow-write --allow-env supabase/tests/
```
