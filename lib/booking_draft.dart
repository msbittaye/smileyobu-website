import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// An unfinished booking kept on the phone, so nothing is lost if Android
/// closes the app (for example while the camera is open).
class BookingDraft {
  static const storageKey = 'spectrum_booking_draft_v1';
  static const keepFor = Duration(hours: 24);

  static Future<void> save(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(storageKey, jsonEncode({...data, 'savedAt': DateTime.now().toIso8601String()}));
  }

  static Future<Map<String, dynamic>?> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null) return null;
    try {
      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final saved = DateTime.tryParse('${data['savedAt'] ?? ''}');
      if (saved == null || DateTime.now().difference(saved) > keepFor) {
        await clear();
        return null;
      }
      return data;
    } catch (_) {
      await clear();
      return null;
    }
  }

  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(storageKey);
  }
}
