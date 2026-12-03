# Asetku

Aplikasi Android untuk mencatat aset, kewajiban, dan kekayaan bersih pribadi.

## Keputusan produk
- Gratis, tanpa lisensi, aktivasi, akun, atau login.
- Offline-first; data utama disimpan di SQLite pada perangkat.
- Rupiah (IDR) sebagai mata uang utama.
- Harga pasar otomatis bersifat opsional; input manual tetap tersedia.
- Backup dan pemulihan data lokal tersedia melalui file JSON; tidak memerlukan akun atau server.

## Kategori aset
Emas, saham, reksadana, obligasi & SBN, crypto, kas & simpanan, properti, kendaraan, dan aset lainnya.

## Tahap 1
- [x] Struktur dasar Flutter dan navigasi.
- [x] Database SQLite untuk aset, utang, dan snapshot kekayaan.
- [x] Tambah/hapus aset dan kewajiban.
- [x] Ringkasan aset, utang, kekayaan bersih, dan untung/rugi terhadap modal.
- [x] GitHub Actions untuk analisis, pengujian, dan build APK.
- [x] Validasi nama dan nominal aset/utang; format input Rupiah otomatis.
- [x] Edit dan hapus data aset/utang dengan konfirmasi.
- [x] Fondasi perhitungan transaksi beli/jual dengan harga rata-rata tertimbang.
- [x] Perhitungan biaya transaksi, modal tersisa, laba/rugi terealisasi, dan validasi unit penjualan.
- [x] Form transaksi beli/jual untuk emas, saham, reksadana, obligasi/SBN, dan crypto.
- [x] Penyimpanan transaksi di SQLite dengan migrasi aman dari database versi 1.
- [x] Riwayat transaksi, jumlah unit, harga rata-rata, modal tersisa, dan laba/rugi terealisasi.
- [x] Validasi agar transaksi jual tidak melebihi unit yang dimiliki.
- [x] Backup/restore JSON lokal dengan validasi format dan konfirmasi sebelum mengganti data.
- [x] Ringkasan alokasi aset per kategori dengan proporsi nilai.
- [x] Snapshot kekayaan bersih harian dan grafik riwayat hingga 30 catatan.
- [x] Penyimpanan harga pasar terakhir per aset investasi, termasuk sumber dan waktu pembaruan.
- [x] Pembaruan harga manual dengan perhitungan nilai posisi berdasarkan jumlah unit.
- [x] Harga pasar tersimpan di backup JSON dan ikut dipulihkan.
- [x] Laporan portofolio sepanjang waktu untuk kekayaan, biaya, dan kinerja investasi.
- [x] Filter riwayat transaksi: semua, 30 hari, 90 hari, dan tahun berjalan.
- [x] Ekspor laporan CSV UTF-8 dengan BOM dan pemisah titik koma agar mudah dibuka di Excel/Google Sheets.
- [x] Catatan saldo awal, setoran, dan penarikan kas investasi.
- [x] Rekonsiliasi saldo kas dari pembelian, penjualan, dividen/kupon bersih, dan biaya investasi.
- [x] Ekspor ringkasan serta riwayat arus kas ke CSV; backup/restore menyimpan catatan kas.
- [x] Migrasi database versi 6 untuk buku kas investasi tanpa menghapus data lama.
- [ ] Integrasi otomatis harga pasar dan kurs dengan cache serta fallback manual.
- [ ] Uji perangkat Android.

## Build
Workflow berjalan pada push ke `main`, pull request, atau manual melalui tab **Actions**. APK diunggah sebagai artifact `asetku-release-apk`.

Build lokal:
```bash
flutter create --platforms=android --org com.asetku --project-name asetku .
flutter pub get
flutter analyze
flutter test
flutter build apk --release
```

APK release dari workflow belum ditandatangani dengan keystore produksi; gunakan untuk pengujian.

## Perkembangan lanjutan
- Form aset dan utang mendukung mode tambah serta edit.
- Dashboard merangkum alokasi aset per kategori dan grafik riwayat kekayaan bersih; snapshot disimpan maksimal sekali per hari saat ringkasan dibuka.
- Detail investasi dapat dibuka dari daftar aset investasi; transaksi beli/jual tersimpan lokal dan riwayatnya dapat dilihat kembali.
- Harga pasar manual disimpan per aset beserta sumber dan waktu pembaruan; untuk posisi yang memiliki unit transaksi, nilai aset dihitung dari unit × harga terakhir.
- Laporan portofolio menampilkan ringkasan sepanjang waktu. Filter periode hanya membatasi daftar dan ekspor transaksi; perhitungan modal dan laba/rugi historis tetap memakai seluruh riwayat agar harga rata-rata tertimbang tidak berubah akibat filter.
- Ekspor laporan menggunakan CSV UTF-8 dengan BOM dan delimiter titik koma, berisi ringkasan kekayaan sepanjang waktu serta seluruh transaksi sesuai filter yang dipilih.
- Harga pasar ikut masuk ke backup JSON; backup versi 1 dan 2 tetap dapat dipulihkan.
- Migrasi database versi 1 ke versi 2 menambahkan tabel transaksi, dan versi 2 ke versi 3 menambahkan penyimpanan harga pasar tanpa menghapus data lama.
- Nominal input ditampilkan dengan pemisah ribuan Indonesia.
- Data hanya dapat dihapus setelah konfirmasi.
- Pengujian unit mencakup pembacaan nominal berformat Rupiah.
- Mesin hitung portofolio memproses transaksi beli/jual secara kronologis, memasukkan biaya ke modal pembelian, dan mengurangi modal secara proporsional saat penjualan.
- Penjualan yang melebihi unit tersedia ditolak agar posisi aset tidak menjadi negatif.

- Buku kas investasi terpisah dari daftar aset kas manual. Saldo rekonsiliasi dihitung dari saldo awal/setoran dikurangi penarikan dan pembelian, ditambah hasil penjualan serta pendapatan bersih, lalu dikurangi biaya investasi. Perubahan harga pasar tidak dianggap sebagai arus kas. Catat saldo awal satu kali saat mulai menggunakan buku kas; transaksi beli/jual, pendapatan, dan biaya tidak perlu dicatat ulang sebagai setoran atau penarikan.
