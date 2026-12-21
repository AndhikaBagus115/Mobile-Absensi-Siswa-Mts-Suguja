# Penerapan integritas data tahap 3

Lingkup: **S06, C01, C02, C03, D01, D03, D04**. Kode dan migrasi disiapkan di repository; backend sekolah **belum diubah**. Panduan ini melanjutkan [penerapan keamanan tahap 2](SECURITY_STAGE_2.md). Direktori `audit/` berisi laporan dan bukti lokal, bukan bahan deployment.

Jika memakai kode tahap 4, lanjutkan [panduan konsistensi absensi](ATTENDANCE_CONSISTENCY_STAGE_4.md) setelah migrasi 003.

## Urutan penerapan

1. Tinjau dan terapkan prasyarat tahap 2: RLS, akun/relasi orangtua, kontak OTP, storage privat, serta fungsi dan secret push.
2. Jalankan [02_stage3_preflight.sql](../supabase/ops/02_stage3_preflight.sql). Script hanya membaca metadata dan hitungan agregat. Tinjau seluruh trigger/job/webhook yang masih menulis `absensi` atau `surat` secara langsung.
3. Uji migrasi pada salinan schema/staging. Cocokkan tipe kolom, status siswa, default ID, dan data historis. Backup sebelum penerapan produksi.
4. Terapkan [202611270003_atomic_attendance_and_letters.sql](../supabase/migrations/202611270003_atomic_attendance_and_letters.sql) **setelah migrasi 001 dan 002**, dalam jendela pemeliharaan bersama pembaruan aplikasi.
5. Jalankan [03_stage3_verify.sql](../supabase/ops/03_stage3_verify.sql) dan skenario API di bawah. Gunakan sesi pengguna sebenarnya saat memeriksa hak akses; SQL Editor admin tidak mewakili izin klien.

Ketiga migrasi dapat dijadwalkan dalam satu penerapan nanti, tetapi urutannya tetap **001 → 002 → 003**. Jangan menjalankan kembali 001 setelah 003 tanpa meninjau efek grant/policy yang didefinisikan ulang. Migrasi 003 mencabut izin tulis langsung klien pada absensi/surat; mobile atau admin web versi lama perlu diperbarui agar memakai RPC baru.

Schema `siab_private` tetap harus berada di luar daftar **Exposed schemas**. RPC publik memanggil fungsi privat yang memeriksa sesi, role, kelas, dan siswa. Pengetatan grant fungsi dan `search_path` mengikuti [panduan Database Functions Supabase](https://supabase.com/docs/guides/database/functions).

## Kebijakan yang diterapkan

- **Siswa aktif:** pembuatan/perubahan presensi dan pengajuan/keputusan surat hanya untuk status `aktif` atau `active`. Nilai lain tidak mendapat pengecualian otomatis untuk admin. Migrasi tidak mengubah status siswa agar lolos pemeriksaan. Riwayat siswa nonaktif tetap dapat dibaca oleh akun yang memiliki relasi/hak kelas.
- **Scope daftar:** dashboard dan daftar kelas memakai siswa aktif yang sama. Orangtua tetap dapat membuka riwayat anak yang ditautkan; status nonaktif atau belum tersedia tidak membuka formulir pengajuan baru.
- **Waktu scanner:** tanggal sekolah dan jam masuk/pulang dihitung server pada `Asia/Jakarta`. Instant audit disimpan sebagai `timestamptz`. Klien tidak mengirim waktu scan, aktor, kelas, atau keputusan terlambat.
- **Pengajuan orangtua:** tanggal awal mengikuti batas form yang sudah ada, yaitu 7 hari ke belakang sampai 30 hari ke depan dari tanggal sekolah; akhir tidak melebihi 30 hari ke depan. Rentang maksimum 31 hari kalender. Alasan wajib terisi dan surat sakit memerlukan lampiran yang telah diunggah.
- **Keputusan surat:** transisi hanya dari `menunggu` ke `disetujui` atau `ditolak`, dengan versi yang sesuai. Reviewer dan waktu berasal dari server. Status tidak lagi disimpulkan dari tabel absensi.
- **Persetujuan:** seluruh perubahan hari selain Minggu pada rentang surat tersimpan dalam satu transaksi. Konflik dengan presensi yang dilindungi menggagalkan seluruh keputusan, bukan menyisakan sebagian hari.
- **Penolakan:** hanya mengubah keputusan surat. Penolakan tidak otomatis mencatat siswa alfa.
- **Pencatatan manual:** tanggal tidak boleh mendatang dan tidak membuat jam scan palsu. Record yang memiliki jam scan atau status pulang tidak diubah lewat form manual, termasuk edit keterangannya; koreksi resmi atas scan memerlukan alur terpisah. Record tanpa jam scan masih dapat dikoreksi secara eksplisit dan diaudit. Lampiran baru dan perubahan absensi ditautkan dalam transaksi yang sama; surat historis tidak dihapus ketika guru mengganti status.

Kunci baris siswa menyerialkan mutasi yang melewati RPC, dan constraint unik membatasi satu absensi per siswa/tanggal. Perilaku penguncian didasarkan pada [row locks PostgreSQL](https://www.postgresql.org/docs/15/explicit-locking.html). Job dengan service role atau pemilik database tetap harus ditinjau; jangan menganggap kredensial backend yang dapat melewati RLS dibatasi sama seperti klien.

## Kontrak RPC untuk klien

| RPC | Input utama | Hasil |
| --- | --- | --- |
| `siab_scan_attendance` | `p_siswa_id`, `p_request_id` UUID | Keputusan, status, jenis masuk/pulang, keterlambatan, ID absensi, waktu server dan tanggal/jam sekolah |
| `siab_record_attendance` | Siswa, tanggal, status, keterangan, path lampiran opsional, UUID | Hasil absensi yang benar-benar tersimpan |
| `siab_submit_letter` | Siswa, jenis, rentang tanggal, keterangan, path lampiran opsional, UUID | Surat tersimpan, ID dan versi; bukan gabungan nilai form yang belum tersimpan |
| `siab_decide_letter` | ID surat, keputusan, catatan, versi yang diharapkan, UUID | Surat tersimpan dengan keputusan, reviewer, timestamp, dan versi baru |

`p_request_id` mengidentifikasi satu niat mutasi. Retry dengan payload identik harus memakai UUID yang sama. UUID yang sudah dipakai dengan payload berbeda ditolak. Server memeriksa kembali otorisasi sebelum memberikan hasil replay.

Jika jaringan putus setelah request dikirim, hasilnya belum tentu gagal: database mungkin sudah commit. Aplikasi mempertahankan UUID dan path upload untuk mencoba ulang permintaan yang sama. Respons yang tidak lengkap juga tidak dianggap sukses. Tidak ada fallback ke insert/update tabel langsung atau payload minimal.

## Lampiran dan penanganan kegagalan

Upload Storage terjadi sebelum transaksi database. Jika upload gagal, mutasi tidak dikirim. Jika SQL menolak transaksi secara pasti, aplikasi mencoba membersihkan objek baru melalui **Storage API**. Policy hanya mengizinkan cleanup objek milik akun tersebut yang belum direferensikan rekaman tersimpan. Penghapusan ditolak bila transaksi sebenarnya sudah berhasil atau file masih dirujuk.

Pada timeout/kegagalan proxy yang hasilnya belum pasti, aplikasi tidak langsung menghapus file. Retry tetap memakai UUID dan path yang sama selama niat tersebut masih disimpan pada layar/repository. Bila aplikasi ditutup sebelum hasil dapat dipastikan, tinjau rekaman tersimpan sebelum mengirim pengajuan baru. Rekonsiliasi otomatis lintas instalasi/perangkat belum disediakan.

Pembersihan adalah best effort: bila Storage API juga gagal, file dapat tertinggal tanpa referensi. Admin perlu meninjau objek tidak terpakai melalui API/dashboard setelah memastikan tidak ada transaksi berjalan. Jangan menghapus baris `storage.objects` lewat SQL karena itu tidak merupakan penghapusan berkas melalui Storage API.

## Verifikasi pada staging setelah penerapan

| Skenario | Hasil yang diharapkan |
| --- | --- |
| Anonim/orangtua/guru kelas lain mencoba scan/manual/keputusan | Ditolak tanpa perubahan |
| Ganti jam atau timezone HP | Tanggal/jam/status scan tetap berasal dari server |
| Dua scanner memindai siswa sama hampir bersamaan | Tidak ada absensi ganda; transisi diperiksa pada data terkunci |
| Kirim ulang UUID dan payload yang sama | Hasil mutasi yang sama; tidak menambah baris/keputusan baru |
| Pakai UUID sama dengan payload berbeda | Ditolak |
| Siswa berstatus lulus/nonaktif mencoba scan/manual/surat | Ditolak; riwayat masih dapat dibaca oleh pihak berhak |
| Guru A memutuskan versi surat lama setelah keputusan guru B | Konflik; keputusan terbaru tidak tertimpa |
| Persetujuan rentang memiliki konflik pada salah satu hari | Seluruh perubahan batal, termasuk keputusan surat dan antrean push |
| Penolakan surat untuk tanggal mendatang | Surat ditolak tanpa membuat alfa mendatang |
| Surat menunggu + absensi alfa/izin/sakit | Tetap menunggu sampai ada keputusan eksplisit |
| Upload gagal atau RPC tidak tersedia | Tidak ada pesan sukses dan tidak ada fallback tulis tabel |
| SQL menolak setelah upload | Cleanup hanya objek milik sendiri yang belum dirujuk |
| Respons hilang setelah commit | Retry UUID yang sama mengembalikan hasil awal; lampiran tetap tersedia |
| Perubahan absensi/keputusan baru | Audit aktor/waktu server tersedia untuk admin; klien tidak dapat memalsukannya |

Uji dua koneksi/perangkat pada staging tetap diperlukan. Test PGlite lokal menguji transaksi, constraint, izin, dan replay pada satu mesin PostgreSQL tertanam; itu belum membuktikan perilaku beban produksi atau race dua perangkat nyata.

## Menjalankan pemeriksaan lokal

```powershell
flutter test --no-pub
flutter analyze --no-pub
npx --yes deno test --config supabase/deno.json --allow-read --allow-write --allow-env supabase/tests/
flutter build apk --debug --no-pub --dart-define-from-file=config/public.json
```

Fixture test menggunakan data sintetis. **Jangan menjalankan file fixture/test SQL pada database sekolah.** Semua perubahan layanan tetap dilakukan admin sesuai panduan ini.

Pengantaran push nyata, ketepatan cache/statistik orangtua, tampilan Hadir manual, dan penanganan race pergantian anak/bulan mengikuti tahap terkait. Antrean kejadian yang tersimpan atomik belum membuktikan notifikasi telah diterima perangkat.
