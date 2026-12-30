# Subtitle Bahasa Indonesia dari audio siaran (beta)

Fitur ini mengubah audio siaran TV luar negeri menjadi subtitle Bahasa Indonesia langsung di dalam aplikasi, tanpa mengunggah audio ke server. Output hanya teks overlay; tidak ada suara terjemahan.

## Alur kerja

1. Android `MediaProjection` meminta izin capture audio dari pengguna.
2. `TranslationCaptureService` membuka `AudioRecord` dengan `AudioPlaybackCaptureConfiguration` pada 48 kHz mono 16-bit, lalu mengirim PCM ke Flutter; native Whisper meresampling ke 16 kHz f32.
3. Whisper `base` multibahasa di perangkat mentranskripsi segmen audio dalam bahasa aslinya (`language: ''` = deteksi otomatis, `translate: false`); hasilnya menyertakan kode bahasa terdeteksi (mis. `en`, `el`, `ar`, `he`, `ru`, `zh`).
4. ML Kit On-Device Translation menerjemahkan teks bahasa sumber yang didukung langsung ke Bahasa Indonesia. Bahasa Indonesia (`id`) ditampilkan tanpa tahap terjemahan.
5. Overlay di layar pemutar menampilkan subtitle Bahasa Indonesia. Untuk bahasa tanpa model ML Kit offline, transkripsi asli ditampilkan sebagai gantinya (dengan hint `voiceUnsupportedLanguage`), pipeline tidak berhenti.

Semua inferensi utama berjalan setelah model diundang ke perangkat. Jaringan hanya diperlukan saat pertama kali mengunduh model.

## Model dan ukuran

- Whisper `base`: sekitar 141 MB saat pertama dijalankan; varian default `ggml-base.bin` multibahasa dan dipilih untuk kecepatan di CPU HP. `small` (~465 MB) lebih akurat tetapi lebih lambat bila pengguna menginginkan kualitas maksimal.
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

### Mode mikrofon (sudah dihapus)

Toggle mode mikrofon dan fallback rekam suara luar sudah dihapus sesuai permintaan:
aplikasi hanya memakai capture audio internal untuk subtitle teks. Kode native
rekaman lama tidak lagi dapat diaktifkan dari UI dan tidak ada keluaran suara.
