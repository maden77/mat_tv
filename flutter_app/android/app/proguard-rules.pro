# Flutter wrapper
-keep class io.flutter.app.** { *; }
-keep class io.flutter.plugin.**  { *; }
-keep class io.flutter.util.** { *; }
-keep class io.flutter.view.** { *; }
-keep class io.flutter.plugins.** { *; }

# Video Player - ExoPlayer
-keep class com.google.android.exoplayer2.** { *; }
-keep interface com.google.android.exoplayer2.** { *; }
-dontwarn com.google.android.exoplayer2.**

# HTTP Client (OkHttp - used by video_player and http package)
-dontwarn okhttp3.**
-dontwarn okio.**
-keepnames class okhttp3.internal.publicsuffix.PublicSuffixDatabase
-keep class okhttp3.** { *; }
-keep interface okhttp3.** { *; }

# URL Launcher
-keep class io.flutter.plugins.urllauncher.** { *; }

# Shared Preferences
-keep class io.flutter.plugins.sharedpreferences.** { *; }

# Path Provider
-keep class io.flutter.plugins.pathprovider.** { *; }

# Prevent stripping of native methods
-keepclasseswithmembernames class * {
    native <methods>;
}

# Keep Kotlin metadata
-keep class kotlin.Metadata { *; }
-keepclassmembers class ** {
    @kotlin.Metadata *;
}

# Keep Google Fonts (if used)
-keep class com.google.fonts.** { *; }

# Wakelock Plus
-keep class com.ryanheise.wakelock_plus.** { *; }
-keep class androidx.core.app.NotificationCompat { *; }

# Google ML Kit On-Device Translation (+ its required Firebase component runtime
# and datatransport backend). Reflection/native lookup must not be stripped in
# minified release builds; stripping these classes crashes the translation path.
-keep class com.google.mlkit.** { *; }
-keep interface com.google.mlkit.** { *; }
-keep class com.google.firebase.components.** { *; }
-keep class com.google.firebase.encoders.** { *; }
-keep class com.google.android.datatransport.** { *; }
-dontwarn com.google.mlkit.**
-dontwarn com.google.firebase.components.**
-dontwarn com.google.firebase.encoders.**
-dontwarn com.google.android.datatransport.**

# Google ML Kit Vision (OCR) + Language ID, pulled by ScreenTextCaptureService
-keep class com.google.mlkit.vision.** { *; }
-keep class com.google.mlkit.nl.** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_text** { *; }
-keep class com.google.android.gms.internal.mlkit_vision_common** { *; }
-keep class com.google.android.gms.internal.mlkit_language_id** { *; }
-dontwarn com.google.mlkit.vision.**
-dontwarn com.google.mlkit.nl.**

# flutter_whisper JNI bridge: native methods reference the Kotlin model classes.
-keep class io.github.govindtank.flutter_whisper.** { *; }

# Floating (PiP)
-keep class floating.** { *; }
-keep class io.flutter.plugins.floating.** { *; }

# Keep Provider classes
-keep class * extends androidx.lifecycle.ViewModel { *; }
-keep class * extends androidx.lifecycle.AndroidViewModel { *; }

# Prevent obfuscation of model classes (JSON serialization)
-keepclassmembers class id.maden.mattv.** {
    <init>(...);
    <fields>;
}

# Crashlytics (if added later)
-keepattributes SourceFile,LineNumberTable
-keep public class * extends java.lang.Exception

# General Android
-keep class androidx.** { *; }
-keep interface androidx.** { *; }

# Remove logging in release (optional - reduces APK size)
-assumenosideeffects class android.util.Log {
    public static *** d(...);
    public static *** v(...);
    public static *** i(...);
}

# Keep R8 compatible
-dontwarn org.bouncycastle.**
-dontwarn org.conscrypt.**
-dontwarn org.openjsse.**

# Suppress missing Play Core classes (not needed for sideloaded APKs)
-dontwarn com.google.android.play.core.**

# F-Droid: Remove splitinstall classes (Google Play dynamic delivery)
-dontwarn com.google.android.play.core.splitinstall.**
-dontwarn com.google.android.play.core.splitcompat.**
-assumenosideeffects class com.google.android.play.core.** { *; }
-assumenosideeffects class io.flutter.embedding.engine.deferredcomponents.PlayStoreDeferredComponentManager { *; }
-checkdiscard class com.google.android.play.core.splitinstall.** { *; }
-checkdiscard class com.google.android.play.core.splitcompat.** { *; }
-checkdiscard class io.flutter.embedding.engine.deferredcomponents.PlayStoreDeferredComponentManager** { *; }

# Firebase components/encoders/inject/datatransport pulled transitively by ML Kit translate
-dontwarn com.google.firebase.components.**
-dontwarn com.google.firebase.encoders.**
-dontwarn com.google.firebase.inject.**
-dontwarn com.google.android.datatransport.**
-keep class com.google.firebase.components.** { *; }
-keep class com.google.firebase.encoders.** { *; }
-keep class com.google.firebase.inject.** { *; }
-keep class com.google.android.datatransport.** { *; }

# audio_service / just_audio media session bridge
-keep class com.ryanheise.** { *; }
-dontwarn com.ryanheise.**

# Device / connectivity / info plugins
-keep class dev.fluttercommunity.plus.** { *; }
-keep class io.flutter.plugins.** { *; }
