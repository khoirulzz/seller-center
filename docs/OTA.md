# Pembaruan otomatis Seller Center

## Status integrasi

Kode aplikasi sudah mendukung Shorebird: pemeriksaan setelah frame pertama dan
saat kembali ke aplikasi, unduhan di latar belakang, pemeriksaan manual dari
**Toko → Pembaruan aplikasi**, serta pemberitahuan saat pembaruan siap.
Pemeriksaan otomatis dibatasi setiap 15 menit; permintaan bersamaan memakai satu
operasi. Gangguan layanan pembaruan tidak menghalangi login atau aktivitas toko.
Aplikasi tidak melakukan restart paksa, tidak menghapus sesi, dan tidak mereset
form untuk menerapkan patch.

**Integrasi kode tidak sama dengan aktivasi layanan.** OTA baru berfungsi setelah
akun Shorebird dikonfigurasi, baseline dibuat dengan `shorebird release`, dan APK
baseline itu dipasang pada perangkat. Workflow **Android CI** menghasilkan APK release per arsitektur yang belum ditandatangani. APK ini ditandatangani secara terpisah memakai kunci rilis permanen. Build Flutter biasa tetap tidak menerima OTA; hanya baseline dari `shorebird release` yang menerima patch.

## Aktivasi satu kali

1. Masuk atau buat akun di https://console.shorebird.dev. Instal CLI sesuai
   https://docs.shorebird.dev lalu jalankan `shorebird login` dan
   `shorebird init --display-name "Nalaro Seller Center"` di repository ini.
   Jika memiliki beberapa organisasi, pilih organisasi Nalaro yang benar.
2. Ambil `app_id` yang terdaftar dari `shorebird.yaml`. Simpan sebagai repository
   variable **SHOREBIRD_APP_ID** pada
   https://github.com/khoirulzz/seller-center/settings/variables/actions.
   App ID bersifat publik. Jangan membuat UUID sendiri dan jangan menjalankan
   `init --force` setiap rilis karena itu akan membuat identitas aplikasi baru.
3. Buat API key pada akun Shorebird dengan izin untuk membuat release dan patch.
   Simpan sebagai repository secret **SHOREBIRD_TOKEN** di
   https://github.com/khoirulzz/seller-center/settings/secrets/actions.
   Gunakan API key saat ini, bukan token lama dari `shorebird login:ci`.
   Jangan kirim token melalui chat atau commit ke git.
4. Siapkan satu keystore Android yang disimpan aman dan dipakai terus untuk setiap
   rilis. Tambahkan secrets berikut pada halaman yang sama:

   | Secret | Nilai |
   | --- | --- |
   | ANDROID_KEYSTORE_BASE64 | Isi keystore dalam base64 satu baris |
   | ANDROID_KEYSTORE_PASSWORD | Password keystore |
   | ANDROID_KEY_ALIAS | Alias kunci penandatanganan |
   | ANDROID_KEY_PASSWORD | Password kunci |

   Jika belum memiliki keystore, buat secara lokal dengan `keytool -genkeypair
   -v -keystore nalaro-seller-release.jks -alias nalaro-seller -keyalg RSA
   -keysize 2048 -validity 10000`. Ikuti prompt password lalu backup keystore dan
   password di tempat privat. Untuk menyalin base64 ke secret pada Linux dengan
   GitHub CLI, jalankan `base64 -w0 nalaro-seller-release.jks | gh secret set
   ANDROID_KEYSTORE_BASE64 --repo khoirulzz/seller-center`.
5. Buka Actions → **Android OTA** → Run workflow → branch **main**, operation
   **release**. Untuk kandidat rilis FCM 26.0.2.2, setelah disetujui, baseline akan bernama `26.0.2.2+11` dan artifact
   **nalaro-seller-center-ota-release-apk**. Unduh dan pasang APK tersebut sekali.
   Nomor versi publik mengikuti `AppConfig.appVersion`, sedangkan build number
   mengikuti `pubspec.yaml`. Workflow memverifikasi keduanya pada APK yang dibangun.

Workflow berhenti sebelum build jika app ID, API key, atau konfigurasi signing
belum tersedia. Ia tidak diam-diam mengganti build OTA dengan APK Flutter biasa.
Keystore hanya ditulis ke direktori sementara runner dengan izin 0600, tidak
di-upload sebagai artifact, dan dibersihkan sesudah job.

Android CI membangun satu target ABI setiap kali, sehingga setiap APK memakai
versionCode yang sama dengan build number pubspec. Jangan mengganti proses ini
dengan `--split-per-abi` tanpa mengelola versionCode: Flutter menambahkan offset
ABI (misalnya ARM64 menjadi 2004 untuk build 4), yang dapat membuat baseline OTA
dengan build number berikutnya dianggap downgrade oleh Android.

APK debug lama dapat memiliki sertifikat berbeda dari keystore rilis. Android
dapat menolak instalasi di atas APK lama. Simpan pekerjaan/draft lokal sebelum
mengganti instalasi; penghapusan aplikasi menghapus data lokal. Data toko yang
sudah tersimpan di server tidak bergantung pada instalasi APK.

## Menerbitkan perbaikan berikutnya

1. Ubah kode Dart dan jalankan pemeriksaan biasa lewat PR. Merge perubahan yang
   lulus pemeriksaan ke `main`.
2. Jalankan **Android OTA**, operation **patch**, `release_version` diisi **versi
   baseline yang benar-benar terpasang**, misalnya `26.0.1.1+9`. Awali dengan
   **dry_run = true**. Workflow tidak memakai target ambigu `latest`.
3. Setelah validasi berhasil, ulangi dengan **dry_run = false** untuk menerbitkan
   patch ke track `stable`. Ini adalah tindakan publikasi; merge saja tidak
   menerbitkan patch otomatis.
4. Di APK OTA pada perangkat, buka **Pembaruan aplikasi → Periksa pembaruan**.
   Setelah tertulis siap, simpan pekerjaan, tutup aplikasi sepenuhnya, dan buka
   kembali. Periksa nomor pembaruan yang aktif dan uji alur yang berubah.

Pertahankan nomor versi publik dan build number baseline saat menerbitkan patch.
Nomor patch Shorebird terpisah dari versi APK. Ubah `AppConfig.appVersion` dan
build number pubspec hanya ketika membuat APK baseline baru; lihat skema versi di README. Jangan mematikan
validasi native/asset memakai `--allow-native-diffs` atau `--allow-asset-diffs`.

Jika perlu rollback, gunakan console Shorebird untuk menonaktifkan patch pada
release/track yang benar. Pada pemeriksaan berikutnya runtime menjadwalkan kode
pengganti; pengguna tetap perlu membuka ulang aplikasi. Uji rollback pada
perangkat sebelum mengandalkannya untuk insiden produksi.

## Cakupan OTA

| Perubahan | Cara distribusi |
| --- | --- |
| Layout Flutter, label, routing, validasi, logika Dart | Patch OTA |
| Data paket dan aturan backend | Deploy backend, tidak membutuhkan patch APK |
| Permission Android, Kotlin/Java, native plugin, signing | APK baseline baru |
| Gambar/font/aset terbundel, konfigurasi native, upgrade engine | APK baseline baru |

Jangan mengganti aset atau versi toolchain di antara baseline dan patch. Workflow
menyiapkan native project dan ikon dengan versi Flutter yang dipin; Shorebird
memakai versi engine baseline saat menyusun patch. Saat mengubah versi Flutter di
workflow, buat baseline baru dan audit template signing yang dihasilkan.
`pubspec.lock` disimpan sebelum `flutter create` dan dipulihkan setelahnya karena
perintah tersebut menulis ulang lockfile meski memakai `--no-pub`. Resolusi paket
berikutnya wajib lulus `--enforce-lockfile`.

## Build lokal

Setelah login, isi environment `SHOREBIRD_APP_ID` dengan app ID terdaftar lalu
jalankan `python3 tool/prepare_ota.py`. Perintah ini membuat `shorebird.yaml` dan
mendaftarkannya sebagai aset Flutter; file lokal tersebut diabaikan git karena
konfigurasi deploy berasal dari repository variable. `auto_update: false`
memastikan controller aplikasi menjadi satu pengendali unduhan.

Build OTA harus memakai `shorebird release android --flutter-version=3.47.7
--artifact=apk --build-name 26.0.1.1 --build-number 9` (sesuaikan dengan
`python3 tool/release_version.py` untuk commit yang dirilis) dengan signing rilis yang benar. `flutter build apk` biasa tidak
menanam engine OTA. Jangan commit perubahan aset `shorebird.yaml` hasil persiapan
lokal karena workflow menyiapkannya kembali dengan app ID yang sama.

## Validasi dan batas yang belum teruji

Unit/widget test mencakup unduhan sukses, kegagalan dan retry, pembatasan check,
request ganda, pembuangan controller ketika operasi masih berjalan, status pada
APK biasa, serta layout 320dp dengan skala teks besar. Test tersebut memakai
service palsu dan bukan bukti patch sudah terkirim ke perangkat.

Aktivasi akun, build baseline Shorebird, distribusi patch sungguhan, restart
proses Android, dan rollback harus diverifikasi setelah konfigurasi akun dan
signing tersedia. Tidak ada token, app ID terdaftar, atau keystore rilis yang
disertakan dalam perubahan ini.

Referensi resmi:
- https://docs.shorebird.dev/code-push/initialize/
- https://docs.shorebird.dev/code-push/ci/github/
- https://docs.shorebird.dev/code-push/release/
- https://docs.shorebird.dev/code-push/patch/
- https://pub.dev/packages/shorebird_code_push

## Hasil verifikasi aktivasi 17 Oktober 2026

Token repository berhasil melakukan autentikasi dan menampilkan daftar aplikasi kosong.
`shorebird init` sudah dijalankan pada runner dengan proyek Android/Gradle siap,
tetapi server menolak pembuatan aplikasi: `This credential does not have permission for this operation.`
Untuk inisialisasi otomatis, ganti secret sementara dengan API key **Full access**; key **Release and patch only** tidak dapat membuat aplikasi (https://docs.shorebird.dev/account/api-keys/). Setelah init selesai, key dapat dibatasi kembali untuk release/patch. Alternatifnya, buat aplikasi Nalaro Seller Center dengan akun yang memiliki izin, lalu commit
`shorebird.yaml` atau isi variable SHOREBIRD_APP_ID. Token berikutnya harus
memiliki akses release/patch untuk aplikasi tersebut. App ID tidak perlu dirahasiakan.
`prepare_ota.py` menerima app ID dari variable atau konfigurasi terdaftar.

APK release 1.2.0+4 memakai kunci permanen baru. Backup privat terpisah berisi
keystore dan informasi signing; kunci ini tidak masuk source maupun artifact Actions.
Gunakan kunci yang sama sebagai secrets signing untuk build OTA berikutnya.
Setelah aktivasi, pasang APK baseline Shorebird satu kali; patch tidak dapat
menambahkan runtime Shorebird ke APK Flutter yang sudah terpasang.


**FCM 26.0.2.2:** plugin native Firebase Messaging dan local notifications membutuhkan APK baseline baru. Jangan mengirim patch Dart ke baseline yang lebih lama. Jalankan konfigurasi Android sebagaimana [PUSH_ANDROID.md](PUSH_ANDROID.md), lalu buat dan uji rilis penuh dengan signing yang sama.
