# Subtitle Bahasa Indonesia dari audio siaran (beta)

Fitur ini mengubah audio siaran TV luar negeri menjadi subtitle Bahasa Indonesia langsung di dalam aplikasi, tanpa mengunggah audio ke server (mode internal; mikrofon sebagai fallback bila ROM memblokir capture internal).

## Alur kerja

1. Android `MediaProjection` meminta izin capture audio dari pengguna.
2. `TranslationCaptureService` membuka `AudioRecord` dengan `AudioPlaybackCaptureConfiguration`, lalu mengirim PCM 16 kHz mono ke Flutter.
3. Whisper `small` multibahasa di perangkat mentranskripsi segmen audio dalam bahasa aslinya (`language: ''` = deteksi otomatis, `translate: false`); hasilnya menyertakan kode bahasa terdeteksi (mis. `en`, `ar`, `he`, `ru`, `zh`).
4. ML Kit On-Device Translation menerjemahkan teks bahasa sumber yang didukung langsung ke Bahasa Indonesia. Bahasa Indonesia (`id`) ditampilkan tanpa tahap terjemahan.
5. Overlay di layar pemutar menampilkan subtitle Bahasa Indonesia. Untuk bahasa tanpa model ML Kit offline, transkripsi asli ditampilkan sebagai gantinya (dengan hint `voiceUnsupportedLanguage`), pipeline tidak berhenti.

Semua inferensi utama berjalan setelah model diundang ke perangkat. Jaringan hanya diperlukan saat pertama kali mengunduh model.

## Model dan ukuran

- Whisper `small`: sekitar 461 MB saat pertama dijalankan; model ini multibahasa dan lebih cocok untuk TV asing dibanding `tiny`/`base` yang khusus Inggris. Tanpa model multibahasa, bahasa non-Inggris (Arab, Ibrani, Rusia, Mandarin) gagal ditranskripsi.
- ML Kit model **Indonesia** (`id`) wajib diunduh saat fitur pertama dijalankan; model **Inggris** (`en`) diunduh best-effort sebagai sumber paling umum. Model bahasa sumber lain (mis. `ar`, `he`, `ru`, `zh`, `fa`, `tr`, `th`, `vi`, `hi`, `ur`) diunduh secara lazy saat bahasa tersebut pertama kali terdeteksi.
- Bahasa yang tidak ada di daftar model ML Kit (mis. Burma/Khmer/Jawa) tidak diterjemahkan offline; teks transkripsi aslinya yang ditampilkan.
- Model tidak dimasukkan ke dalam APK agar ukuran APK tidak melonjak drastis.

## Izin dan privasi

`AndroidManifest.xml` menambahkan:

- `RECORD_AUDIO` — syarat Android untuk jalur playback capture.
- `FOREGROUND_SERVICE_MEDIA_PROJECTION` — layanan proyeksi audio di Android 14+.
- `FOREGROUND_SERVICE` — layanan tetap berjalan selama pemutaran.

Izin kamera, lokasi, kontak, SMS, dan penyimpanan media tidak ditambahkan. Pengguna tetap melihat sistem dialog izin `MediaProjection`; fitur berhenti bila izin dicabut. Audio tidak dikirim ke layanan cloud dari pipeline ini.

## Batasan penting

- Butuh Android 10 (API 29) atau lebih baru untuk `AudioPlaybackCapture`.
- Android memungkinkan capture audio aplikasi lain dalam profil pengguna yang sama; capture audio milik aplikasi itu sendiri dapat berbeda antar produsen ROM dan kebijakan `AudioAttributes`. Jika capture internal menghasilkan PCM kosong/error, pengguna harus melihat pesan status dan tidak boleh mengira mikrofon sudah aktif.
- Akurasi menurun untuk musik keras, iklan, dubbing dengan banyak suara, dan TV dengan bitrate rendah.
- Latency beberapa detik wajar karena Whisper memproses segmen pendek di CPU ponsel.
- Plugin Whisper yang dipinjam hanya menyertakan native library untuk `arm64-v8a` dan `armeabi-v7a`; build `x86_64` terutama untuk emulator dan tidak dioptimalkan untuk fitur ini.
- Belum diuji di perangkat fisik pada VM yang tidak punya emulator/handphone; verifikasi berikutnya harus mengukur akurasi, waktu proses, pemakaian RAM, dan isi PCM pada ROM sungguhan.

## Catatan build

`flutter_whisper` versi pub 0.3.1 kehilangan header `miniaudio.h` yang dibutuhkan CMake Android, sehingga plugin dijualkan ke `third_party/flutter_whisper` bersama header yang dibutuhkan. Pubspec memakai dependency path, bukan dependency versi langsung dari pub.dev.

Perintah build debug yang dipakai untuk verifikasi lokal:

```bash
cd flutter_app
flutter pub get
flutter test
flutter build apk --debug --target-platform android-arm64 --no-tree-shake-icons
```

Pada VM RAM terbatas, Gradle mungkin perlu `org.gradle.jvmargs` yang lebih kecil dan satu worker; pengaturan itu tidak disimpan sebagai komit jika hanya tuning lingkungan lokal.

## Cakupan: teks/subtitle, bukan dubbing suara

Fitur ini **tidak mengubah audio siaran**. Outputnya adalah subtitle Bahasa Indonesia di overlay pemutar (transkripsi asli ditampilkan bila bahasa sumber belum didukung model offline); stream audio tetap berbahasa asing.

### Mode mikrofon (fallback)

Android `AudioPlaybackCapture` umumnya tidak dapat merekam audio milik aplikasi itu sendiri, sehingga pada sebagian ROM aliran internal bisa kosong (PCM 0 byte) dan subtitle tidak pernah muncul. Toggle **Mode mikrofon** di overlay mengalihkan `AudioRecord` ke `MediaRecorder.AudioSource.MIC`: mikrofon mendengar suara speaker HP, lebih berisik, tetapi jalurnya berfungsi di ROM yang memblokir capture internal. Model Whisper dan ML Kit yang sudah diunduh tetap dipakai; hanya sumber PCM yang berhenti/ulang.

Indikator yang dipakai: jika mode internal aktif dan `pcmBytes == 0`, overlay menampilkan saran mengaktifkan mode mikrofon. Ambang transkripsi diturunkan ke sekitar 1 detik PCM (32 000 byte) agar segmen pendek segera diterjemahkan; VAD dan `suppressBlank` membuang segmen hening.
