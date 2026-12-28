import 'package:flutter/foundation.dart';

/// Backend configuration for the standalone build.
///
/// This repository no longer ships the upstream Supabase project URL/key.
/// Leave both empty for offline-first behavior: local favorites, watch history,
/// parental settings and cached channels keep working; statistics and shared
/// channel-health sync are simply skipped.
///
/// To connect your own Supabase project, either:
///   1. build with `--dart-define=SUPABASE_URL=... --dart-define=SUPABASE_ANON_KEY=...`, or
///   2. enter the values in the app's settings screen when supported by a service.
///
/// The publishable/anon key is public by design; Row Level Security is the
/// authorization boundary on the backend.
abstract final class BackendConfig {
  @visibleForTesting
  static String? testUrlOverride;

  @visibleForTesting
  static String? testAnonKeyOverride;

  static String get supabaseUrl =>
      testUrlOverride ??
      const String.fromEnvironment(
        'SUPABASE_URL',
        defaultValue: '',
      );

  static String get supabasePublishableKey =>
      testAnonKeyOverride ??
      const String.fromEnvironment(
        'SUPABASE_ANON_KEY',
        defaultValue: '',
      );

  /// True only when both backend values are configured and not placeholders.
  static bool get hasBackend =>
      supabaseUrl.isNotEmpty &&
      supabasePublishableKey.isNotEmpty &&
      supabaseUrl != 'YOUR_SUPABASE_PROJECT_URL' &&
      supabasePublishableKey != 'YOUR_SUPABASE_ANON_KEY';
}
