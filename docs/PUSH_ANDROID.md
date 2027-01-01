# Notifikasi perangkat Android

Kandidat 26.0.2.2 menggunakan Firebase Cloud Messaging untuk **Seller Center**.
Notifikasi dalam aplikasi dan polling yang lama tetap bekerja jika push tidak
tersedia, ditolak, dimatikan, atau pengiriman Android tertunda.

## Konfigurasi native (sebelum membangun APK)

1. Pada proyek Firebase **nalarostore**, daftarkan aplikasi **Android** yang
   memiliki package ID `digital.nalaro.nalaro_seller_center`. Gunakan aplikasi
   atau konfigurasi Android yang sudah ada jika cocok. ID aplikasi web tidak
   bisa digunakan untuk Android.
2. Konfigurasi SDK publik dari aplikasi Android yang terdaftar disimpan di `config/firebase-android.public.json` (tanpa kredensial server). Untuk override yang disengaja, isi kedua GitHub repository variables:
   `FIREBASE_ANDROID_APP_ID` (berformat `1:195576574363:android:…`) dan
   `FIREBASE_ANDROID_API_KEY` (API key publik client Android yang berkaitan
   dengan proyek tersebut). Service account, credential server, dan private key
   **tidak boleh** dimasukkan ke aplikasi.
3. Setelah `flutter create --no-pub --platforms=android --org digital.nalaro --project-name nalaro_seller_center .`,
   jalankan `python3 tool/configure_push_android.py`. Script ini menyiapkan
   resource Firebase untuk FirebaseInitProvider (termasuk proses latar) serta
   core-library desugaring untuk plugin notifikasi lokal. Kedua workflow Android
   menjalankannya secara otomatis. Jika file konfigurasi publik dan kedua override tidak tersedia, aplikasi tetap bisa dibangun dan push tidak tersedia. Nilai parsial atau
   ID web ditolak saat build.
4. Backend harus menyediakan `GET /api/public/capabilities` dengan
   `pushNotifications: true`, `POST /api/push/devices` dan
   `DELETE /api/push/devices`. Registrasi menggunakan JWT Firebase akun
   seller terverifikasi dan format `{installationId, token, platform:"android"}`.
   Penghapusan menggunakan `{installationId}` dan JWT sesi lama.
5. Buat APK **baseline baru** versi 26.0.2.2, code 11, dengan signing tetap.
   Plugin FCM dan local notifications adalah perubahan native, bukan patch OTA
   Dart ke baseline 26.0.1.1/26.0.1.2.

## Format pesan

Backend mengirim **data-only** pada Android (priority high, TTL sewajarnya).
Jangan mengirim field FCM `notification` untuk Android; sistem Android akan
menampilkan payload itu otomatis dan melewati pemeriksaan instalasi lokal.

Data minimal:
- `audience: "seller"`
- `eventId` ID unik
- `installationId` UUID instalasi pendaftaran perangkat
- `storeId` ID toko
- `route`: salah satu `orders`, `chat`, `inventory`, `billing`, `notifications`

Backend dapat mengirim `resourceId` untuk kepentingan pelacakan; aplikasi
sengaja tidak memasukkannya ke URL navigasi. Judul notifikasi lokal mengikuti kategori tetap (pesanan, pesan, stok, tagihan atau notifikasi toko), dan isi tetap generik; tidak memakai teks mentah dari backend. Rincian pelanggan, pesanan, pembayaran, dan data toko diambil kembali
setelah membuka aplikasi melalui API yang terautentikasi.

## Privasi dan lifecycle

- Tidak ada token FCM yang diminta sebelum seller memilih Aktifkan di halaman
  Notifikasi dan memberikan izin Android. FCM auto-init dinonaktifkan pada
  manifest sampai opt-in.
- Marker lokal menyimpan ID akun, instalasi UUID, dan daftar keanggotaan toko,
  tanpa JWT atau token FCM. Marker hanya ditulis setelah backend menerima
  registrasi. Isolate latar menggunakan SharedPreferencesAsync tanpa cache lokal.
- Token berubah didaftarkan ulang dengan ID instalasi yang sama. Logout atau
  opt-out menghapus marker, membersihkan notification shade, mencoba menghapus
  instalasi di backend (sebelum sesi JWT dibuang), dan mematikan auto-init serta
  menghapus token FCM. Jika jaringan putus, penghapusan server adalah best
  effort; pesan instalasi lama tetap tidak ditampilkan dengan marker kosong
  atau UUID baru. Backend perlu menjaga expiry dan validasi membership.
- Tap notifikasi harus lolos pengecekan audience, ID instalasi dan toko,
  akun aktif terverifikasi dan membership saat ini. Route hanya kategori tetap;
  editor dengan draft belum tersimpan tidak dipaksa berpindah.

## Gate pengujian perangkat nyata

Pengujian mock membuktikan aturan client, bukan pengiriman FCM aktual. Uji di
perangkat Android dengan konfigurasi native dan backend preview yang disetujui:

- Android 13+ pertama buka: notifikasi tidak meminta izin sampai tombol Aktifkan.
- Tolak izin, aktifkan kemudian, periksa channel notification shade dan
  perubahan izin melalui pengaturan Android. Matikan dari aplikasi.
- Terima satu notifikasi dummy operasional saat foreground, background, dan
  proses app ditutup biasa; tap membuka kategori yang sesuai. Uji toko lain
  yang masih dimiliki; draft editor tidak dibuang.
- Logout, pindah akun, matikan jaringan saat logout, reconnect: event instalasi
  lama tidak tampil/tidak membuka data akun sebelumnya.
- Token refresh/reinstall, sesi kedaluwarsa, backend capability false, serta
  koneksi lambat: registrasi tidak mengganggu login, notifikasi dalam aplikasi,
  atau proses pesanan.
- FCM data-only high priority masih tunduk pada kebijakan penghematan baterai,
  Play Services, Doze, jaringan dan pembatasan vendor. Android force-stop
  mencegah pengiriman sampai aplikasi dibuka kembali. Tidak ada jaminan real-time.
