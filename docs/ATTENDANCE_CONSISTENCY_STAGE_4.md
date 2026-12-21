# Penerapan konsistensi absensi tahap 4

Lingkup C04, C05, C06, dan D02. Perubahan kode serta migrasi 004 tersedia di repository. Penerapan pada layanan sekolah masih mengikuti jadwal admin.

## Penerapan

Ikuti [panduan tahap 2](SECURITY_STAGE_2.md) dan [panduan tahap 3](DATA_INTEGRITY_STAGE_3.md). Setelah backup dan uji staging, jalankan migrasi berurutan **001 → 002 → 003 → 004**. Gunakan APK yang sesuai dengan schema terbaru.

Migrasi tahap ini adalah [202612210004_preserve_attendance_lateness.sql](../supabase/migrations/202612210004_preserve_attendance_lateness.sql). Migrasi menambah kolom `is_late`, `late_minutes`, dan `late_estimated` pada `absensi`, memperbarui ringkasan guru serta daftar kelas, dan memasang trigger pencatatan keterlambatan. Aplikasi tahap 4 membutuhkan kolom dan bentuk agregasi tersebut.

- Jalankan preflight tahap 2/3 terlebih dahulu. Pastikan kolom baru tidak berbenturan dengan kolom/trigger lama dan tipe jam kelas/absensi adalah `time`.
- Penambahan informasi keterlambatan pada record lama dilakukan dalam satu transaksi. Trigger antrean push dari tahap 2 dihentikan sementara dalam transaksi untuk mencegah notifikasi historis dari backfill. Tinjau trigger/webhook lain sebelumnya. Perubahan bentuk baris dapat membuat fingerprint kejadian push lama tidak cocok, sehingga periksa antrean yang tertunda saat jendela penerapan.
- Catatan checkout lama yang memiliki waktu masuk dan jadwal kelas dibandingkan dengan jadwal yang tersedia saat migrasi. Nilainya ditandai sebagai **perkiraan**. Jadwal historis yang berlaku saat scan mungkin berbeda. Record checkout dengan informasi yang tidak cukup tetap memiliki klasifikasi keterlambatan tidak diketahui dan dihitung hadir dalam total kehadiran.
- Untuk pencatatan baru, server menyimpan klasifikasi keterlambatan ketika masuk. Checkout mempertahankan klasifikasi dan menit tersebut, termasuk jika jadwal kelas kemudian berubah. Hadir atau terlambat yang divalidasi manual tidak mengarang jam scan atau menit keterlambatan.
- Agregasi `pulang` menunjukkan semua checkout. `pulang_terlambat` adalah jumlah yang sekaligus terlambat. Dashboard mengurangi irisan tersebut saat menghitung jumlah hadir agar satu siswa dihitung sekali.

## Perubahan aplikasi orangtua

Cache terenkripsi harian memakai ID anak dan tanggal WIB, sedangkan cache bulanan divalidasi menurut anak, bulan, dan tahun. Waktu pembaruan terakhir ikut disimpan. Tanggal untuk pembacaan UI menggunakan instant perangkat yang dikonversi ke WIB. Waktu kejadian absensi tetap ditentukan RPC server tahap 3.

Penggantian anak atau bulan segera mengganti scope layar. Hasil permintaan sebelumnya tidak dapat mengganti kartu atau cache untuk pilihan aktif. Refresh berulang dengan scope yang sama berbagi proses yang sedang berjalan. Respons yang gagal tidak menggantikan cache yang berhasil dengan hasil kosong. Kartu menampilkan data terakhir serta waktu pembaruannya, atau pesan gagal dan tombol coba lagi jika belum ada data.

Kartu harian menampilkan Hadir yang divalidasi guru walaupun kolom jam scan kosong. Pengajuan surat yang ditolak tetap memiliki status sendiri pada riwayat surat. Catatan alfa tidak digunakan untuk menyimpulkan keputusan surat.

## Pemeriksaan setelah penerapan

| Skenario | Hasil yang diharapkan |
| --- | --- |
| Check-in terlambat 15 menit lalu checkout | Rekap orangtua/guru tetap mencatat satu keterlambatan dan satu kehadiran |
| Jadwal masuk kelas berubah sebelum checkout | Menit terlambat tetap menggunakan klasifikasi yang tersimpan ketika masuk |
| Hadir manual tanpa waktu masuk | Kartu menunjukkan validasi guru tanpa waktu scan buatan |
| Buka aplikasi ketika tanggal WIB telah berganti | Cache kemarin tidak tampil sebagai presensi hari ini |
| Ganti anak atau bulan saat request sebelumnya lambat | Kartu dan cache tetap sesuai pilihan terbaru |
| Putuskan jaringan setelah data berhasil tampil | Nilai yang berhasil terakhir tetap tampil dengan waktu pembaruan dan opsi coba lagi |
| Buka tanpa cache saat jaringan gagal | Pesan gagal dimuat, bukan data kosong yang dianggap berhasil |

Jalankan `flutter test --no-pub`, `flutter analyze --no-pub`, dan suite database lokal berikut.

```powershell
npx --yes deno test --config supabase/deno.json --allow-read --allow-write --allow-env supabase/tests/
```

Fixture pengujian menggunakan data sintetis. Untuk pengujian nyata, gunakan akun dan siswa aktif yang disetujui sekolah setelah migrasi dan OTP tersedia.

Penerapan worker, retry pengiriman dan inbox orangtua dilanjutkan pada [tahap 5](NOTIFICATION_DELIVERY_STAGE_5.md) setelah migrasi 004.
