# Penerapan profil dan performa tahap 6

Lingkup C09 dan C11. Perubahan ini melanjutkan migrasi 001–005 dan perbaikan agregasi serta scope data pada tahap 3–5.

## Penerapan

1. Ikuti [panduan keamanan](SECURITY_STAGE_2.md), [integritas data](DATA_INTEGRITY_STAGE_3.md), [konsistensi absensi](ATTENDANCE_CONSISTENCY_STAGE_4.md), dan [notifikasi](NOTIFICATION_DELIVERY_STAGE_5.md).
2. Setelah backup dan pengujian staging, terapkan [202612220006_profile_performance.sql](../supabase/migrations/202612220006_profile_performance.sql) setelah migrasi 005. Migrasi membuat kolom nomor telepon dan foto yang tersedia dapat bernilai `NULL`, menambah `avatar_url` bila kedua kolom foto belum tersedia, membuat tiga indeks untuk query surat dan kelas, serta menambah RPC `siab_pending_surat_count`. Tinjau constraint atau trigger profil buatan sekolah yang mungkin mewajibkan nilai telepon atau foto. Perhatikan waktu pembuatan indeks pada tabel besar saat menetapkan jendela penerapan.
3. Pasang versi aplikasi yang sesuai dengan schema terbaru. RPC count menggunakan `SECURITY INVOKER`, memeriksa role staff dan kelas, serta tetap mengikuti RLS tahap 2. Pengguna anonim dan orangtua ditolak. Guru hanya mendapat jumlah surat menunggu milik kelas yang berhak diakses. Admin mendapat jumlah sesuai scope admin.

## Perilaku profil

Penyimpanan membedakan field yang tidak diubah dari field yang sengaja dikosongkan. Nomor telepon kosong dikirim sebagai SQL `NULL`. Saat foto dihapus, kolom `foto_url` dan `avatar_url` yang tersedia dikosongkan dalam satu update. Aplikasi menentukan kolom yang tersedia dari profil server, sehingga instalasi dengan salah satu kolom tetap didukung. Respons penyimpanan harus mengembalikan baris milik akun aktif dengan semua nilai yang diminta. Penolakan, baris kosong, atau hasil yang tidak cocok menghasilkan pesan gagal/belum dapat dipastikan.

Setelah server mengonfirmasi update, UI memakai profil hasil penyimpanan dan menghapus state pilihan foto. Jika upload sudah selesai dan penulisan profil harus dicoba kembali, layar memakai URL upload yang sama. Jika akun berubah saat operasi berlangsung, layar menghentikan langkah berikutnya. Perubahan email dan kata sandi tetap memakai jalur Auth sebelumnya. Bila pembaruan Auth gagal setelah data pribadi berhasil disimpan, pesan mencatat bahwa data pribadi telah tersimpan.

Penghapusan foto pada tahap ini menghapus referensi dari profil. File lama di bucket `avatars` tetap berada dalam Storage. Tinjau objek tak terpakai secara terpisah sebelum melakukan cleanup agar objek yang masih dirujuk tidak hilang. UI menggunakan ikon default bila foto lama tidak dapat dimuat.

## Perilaku pemuatan dan polling

| Layar | Permintaan berkala saat aktif |
| --- | --- |
| Dashboard guru | Rekap presensi setiap 10 detik setelah permintaan sebelumnya selesai. Jumlah surat setiap tiga siklus dan profil setiap enam siklus dalam kondisi berhasil. |
| Kelas | Daftar presensi satu kali per 10 detik setelah refresh selesai. Polling dashboard guru dihentikan selama kelas ditampilkan. |
| Dashboard orangtua | Presensi harian setiap 10 detik. Rekap bulanan setiap enam siklus atau lebih cepat ketika klasifikasi presensi hari ini berubah pada bulan aktif. Inbox/pengumuman setiap tiga siklus. Profil anak diperiksa setiap enam siklus. |

Pemuatan awal, perubahan anak/bulan/kelas, refresh eksplisit, dan kembali dari layar lain tetap memuat data sesuai scope. Kegagalan baca mempertahankan nilai sukses terakhir sesuai kebijakan cache tahap 4. Data bulanan yang gagal atau belum tersedia dicoba kembali melalui refresh berikutnya. Jumlah notifikasi terakhir dipertahankan ketika pembacaan inbox gagal.

Scheduler memakai timer satu kali yang dijadwalkan ulang setelah operasi selesai. Request dengan scope yang sama berbagi proses aktif. Token scope dan identitas akun mencegah respons kelas/anak lama mengubah pilihan yang baru. Layar menghentikan timer saat tertutup rute lain, ketika aplikasi tidak resumed, dan ketika disposed. Respons yang masih berjalan diperiksa sebelum state/cache diperbarui. Koneksi HTTP yang telah dimulai dapat selesai secara alami.

## Pagination surat

Layar persetujuan guru meminta daftar sesuai tab status di server. Riwayat orangtua dimuat pertama kali ketika tab riwayat dibuka, atau setelah pengajuan berhasil. Setiap halaman memuat 40 record dengan satu record tambahan untuk mengetahui apakah halaman berikutnya tersedia. Tombol **Muat Surat Lainnya** meminta halaman setelah cursor terakhir (`tanggal DESC, id DESC`). Cursor gabungan mempertahankan urutan ketika banyak surat memiliki tanggal sama. Refresh dan keputusan surat memulai halaman baru. Hasil halaman dari tab yang sudah ditinggalkan diabaikan.

Jumlah menunggu pada dashboard dan tab persetujuan berasal dari RPC scalar, sehingga jumlah tetap benar walaupun batas respons daftar lebih rendah dari jumlah surat sekolah.

## Pemeriksaan staging

| Skenario | Hasil yang diharapkan |
| --- | --- |
| Hapus nomor telepon dan foto dari profil lalu buka kembali | Nilai server `NULL` dan avatar default |
| Simpan hanya perubahan nama | Nomor dan foto sebelumnya tetap tersimpan |
| Update profil ditolak atau respons update hilang | Pesan kegagalan/belum dapat dipastikan tanpa fallback update sebagian |
| Guru mencoba mengubah profil lain atau role sendiri | Ditolak oleh batas akses tahap 2 |
| Jumlah surat menunggu melebihi 1000 | Count RPC tetap mengembalikan jumlah penuh sesuai kelas |
| Buka setiap tab surat dan muat beberapa halaman | Filter diterapkan server, urutan tanggal/ID stabil, tanpa duplikasi antarpages |
| Buka profil, izin/sakit, atau edit siswa dari dashboard | Polling layar yang tertutup berhenti. Refresh dilakukan saat kembali |
| Buka kelas lalu background/resume | Polling hanya pada kelas aktif dan kembali berjalan satu kali setelah resume |
| Tahan respons jaringan selama beberapa interval | Satu request aktif per scope, tanpa callback ke notifier disposed |
| Presensi orangtua berubah dari hadir menjadi pulang | Pembaruan harian tetap cepat dan rekap bulan terkait dimuat kembali |

Untuk pemeriksaan lokal:

```powershell
flutter test --no-pub
flutter analyze --no-pub
npx --yes deno test --config supabase/deno.json --allow-read --allow-write --allow-env supabase/tests/
```

Pengujian lokal menggunakan fixture sintetis. Ukur waktu respons, query plan dan volume jaringan pada staging sekolah sebelum mengubah interval polling dalam produksi.
