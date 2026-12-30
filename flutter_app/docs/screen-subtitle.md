# Subtitle Bahasa Indonesia dari teks di layar (OCR)

Fitur ini **tidak merekam audio dan tidak memakai mikrofon**. Sumber teksnya
adalah apa pun yang tampil di layar — misalnya subtitle siaran, atau teks hasil
terjemahan mesin yang sudah menempel di video — lalu teks itu diterjemahkan ke
Bahasa Indonesia dan ditampilkan sebagai subtitle overlay di pemutar.

## Alur kerja

1. Pengguna menekan tombol subtitle di pemutar. Aplikasi meminta izin
   `MediaProjection` (rekam layar) satu kali; tidak ada izin `RECORD_AUDIO`.
2. `ScreenTextCaptureService` membuat `VirtualDisplay` + `ImageReader`, lalu
   mengambil satu frame setiap ±1,2 detik (sisi terpanjang diperkecil ke 1280 px
   supaya ringan di CPU HP).
3. Bagian layar dipotong: status bar atas dan area overlay subtitle aplikasi
   sendiri di bawah dibuang, sehingga OCR tidak membaca hasil terjemahan kita
   sendiri (mencegah terjemahan berputar-putar).
4. ML Kit Text Recognition (model Latin bawaan APK, tanpa Play Services)
   membaca blok teks. Blok dipilih dengan skor: jumlah kata, posisi tengah,
   kecenderungan bawah, dan tanda akhir kalimat. Elemen UI seperti jam, nama
   aplikasi, atau URL diabaikan.
5. ML Kit Language Identification menentukan bahasa teks. Bila teks sudah
   Bahasa Indonesia, teks ditampilkan apa adanya.
6. ML Kit On-Device Translation menerjemahkan teks ke Bahasa Indonesia.
7. Overlay pemutar menampilkan hasilnya; subtitle hilang otomatis setelah ±9
   detik tanpa teks baru.

Semua OCR, deteksi bahasa, dan terjemahan berjalan on-device. Jaringan hanya
dibutuhkan saat pertama kali mengunduh model terjemahan.

## Model dan ukuran

- OCR Latin: model bawaan APK (`com.google.mlkit:text-recognition`), tidak perlu
  unduhan, jalan tanpa Google Play Services.
- Language ID: `com.google.mlkit:language-id`, juga on-device.
- Terjemahan: model **Indonesia** (`id`) wajib diunduh saat fitur pertama kali
  dijalankan; model bahasa sumber (mis. `en`, `es`, `it`, `pt`, `ar`, `ru`,
  `zh`) diunduh lazy saat bahasa tersebut pertama terdeteksi.
- Model tidak dibundel ke APK agar ukuran unduhan tetap wajar.

## Izin

`AndroidManifest.xml` hanya menambahkan:

- `FOREGROUND_SERVICE` + `FOREGROUND_SERVICE_MEDIA_PROJECTION` — layanan
  pembaca layar tetap hidup selama pemutaran (Android 14+).

Tidak ada `RECORD_AUDIO`, `FOREGROUND_SERVICE_MICROPHONE`, kamera, maupun
penyimpanan. Izin rekam layar bisa dicabut kapan saja lewat dialog sistem;
fitur langsung berhenti.

## Batasan

- Butuh Android 8.0 (API 26) atau lebih baru.
- OCR hanya akurat untuk teks yang cukup besar dan kontras. Teks kecil,
  bergerak cepat, atau berlatar ramai bisa salah baca.
- Bahasa yang tidak punya model ML Kit offline (mis. Burma/Khmer) ditampilkan
  sebagai teks asli, pipeline tetap jalan.
- Teks di area paling bawah layar (±10%) tidak dibaca karena area itu dipakai
  overlay subtitle aplikasi sendiri.
- Latensi ±1–2 detik antara teks muncul di layar dan subtitle terjemahan tampil.

## Build

```bash
cd flutter_app
flutter pub get
flutter analyze
flutter build apk --release
```

Workflow CI `.github/workflows/build-apk.yml` hanya menghasilkan satu APK
universal (`app-release.apk`) untuk dipasang di HP.
