import 'package:supabase_flutter/supabase_flutter.dart';

/// Public client configuration only. Never put service_role or sb_secret here.
class SpectrumSupabase {
  static const url = String.fromEnvironment(
    'SUPABASE_URL',
    defaultValue: 'https://bvktrpyefynrjqrabxas.supabase.co',
  );
  static const publishableKey = String.fromEnvironment('SUPABASE_PUBLISHABLE_KEY');

  static bool get isConfigured => url.isNotEmpty && publishableKey.isNotEmpty;

  static bool _started = false;

  static Future<void> initialize() async {
    if (_started) return; // "Try again" after another problem
    if (!isConfigured) {
      throw StateError('Missing SUPABASE_PUBLISHABLE_KEY. Pass it using --dart-define-from-file=supabase.local.json.');
    }
    await Supabase.initialize(url: url, publishableKey: publishableKey);
    _started = true;
  }

  static SupabaseClient get client => Supabase.instance.client;
}
