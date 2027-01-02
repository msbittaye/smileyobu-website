import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';

import 'i18n/i18n.dart' show AppLanguage;
import 'supabase/spectrum_supabase.dart';

/// Push notifications (pilot item 4): offers, delivery stages, messages and
/// application decisions arrive even when the app is closed or the phone is locked.
///
/// Firebase settings come from supabase.local.json (FIREBASE_API_KEY, FIREBASE_APP_ID,
/// FIREBASE_SENDER_ID, FIREBASE_PROJECT_ID). Without them the app works as before,
/// just without push notifications.
class PushService {
  // The iPhone app has its own key and app ID in the same Firebase project.
  static const _androidApiKey = String.fromEnvironment('FIREBASE_API_KEY');
  static const _androidAppId = String.fromEnvironment('FIREBASE_APP_ID');
  static const _iosApiKey = String.fromEnvironment('FIREBASE_IOS_API_KEY');
  static const _iosAppId = String.fromEnvironment('FIREBASE_IOS_APP_ID');
  static bool get _iphone => defaultTargetPlatform == TargetPlatform.iOS;
  static String get _apiKey => _iphone ? _iosApiKey : _androidApiKey;
  static String get _appId => _iphone ? _iosAppId : _androidAppId;
  static const _senderId = String.fromEnvironment('FIREBASE_SENDER_ID');
  static const _projectId = String.fromEnvironment('FIREBASE_PROJECT_ID');

  static bool get configured =>
      _apiKey.isNotEmpty && _appId.isNotEmpty && _senderId.isNotEmpty && _projectId.isNotEmpty;

  /// Counts the offers that arrive while the app is open (the rider's Home then looks at once).
  static final ValueNotifier<int> offers = ValueNotifier<int>(0);

  static bool _ready = false;

  /// True once Firebase started (so notification settings can be checked).
  static bool get ready => _ready;
  static String? _token;

  /// Why this phone is not registered for notifications (a short code), or null when all is well.
  static final ValueNotifier<String?> problem = ValueNotifier<String?>(null);
  static StreamSubscription<String>? _refresh;

  /// Called by the app with (kind, delivery id) when a notification is tapped,
  /// and with the message when one arrives while the app is open.
  static void Function(Map<String, dynamic> data)? onOpen;
  static void Function(String title, String body, Map<String, dynamic> data)? onForeground;

  static Future<void> init() async {
    if (_ready || !configured) return;
    try {
      await Firebase.initializeApp(options: FirebaseOptions(
        apiKey: _apiKey, appId: _appId, messagingSenderId: _senderId, projectId: _projectId,
        iosBundleId: _iphone ? 'gm.smileyobu.app' : null));
      _ready = true;
      FirebaseMessaging.onMessage.listen((m) {
        if ('${m.data['kind']}' == 'offer') offers.value++;
        onForeground?.call(
          m.notification?.title ?? 'SmileYobu', m.notification?.body ?? '', Map<String, dynamic>.from(m.data));
      });
      if (_iphone) {
        // Also while the app is open: iPhone shows it at the top and keeps it in its list.
        await FirebaseMessaging.instance.setForegroundNotificationPresentationOptions(alert: true, sound: true);
      }
      FirebaseMessaging.onMessageOpenedApp.listen((m) => onOpen?.call(Map<String, dynamic>.from(m.data)));
      final initial = await FirebaseMessaging.instance.getInitialMessage();
      if (initial != null) {
        // Opened from a notification while the app was closed: wait for the first screen.
        Future<void>.delayed(const Duration(seconds: 2), () => onOpen?.call(Map<String, dynamic>.from(initial.data)));
      }
    } catch (e) {
      problem.value = 'Start: ${_short(e)}';
      debugPrint('Push notifications not available: $e');
    }
  }

  /// No internet: the red line at the top says it already, and the app tries again by itself.
  static bool _noInternet(Object e) => RegExp(
    r'SocketException|Failed host lookup|ClientException|TimeoutException|HandshakeException|Connection (closed|reset|refused|failed)|SERVICE_NOT_AVAILABLE|network|timed? ?out',
    caseSensitive: false).hasMatch('$e');
  static Timer? _later;

  /// A short code for people; the technical words stay behind it (Profile, tap on the version line).
  static String? get code {
    final p = problem.value;
    if (p == null) return null;
    if (p.startsWith('Start')) return 'N1';
    if (p.startsWith('Apple')) return 'N2';
    if (p.startsWith('Google')) return 'N3';
    if (p.contains('Postgrest') || p.contains('JWT')) return 'N5';
    return 'N4';
  }

  /// The code of a fault without long technical text, for example "apns-token-not-set".
  static String _short(Object e) {
    // "unknown" alone says nothing: then the words of Google or Apple are needed to find the cause.
    final text = e is FirebaseException ? '${e.code}${e.message == null ? '' : ' – ${e.message}'}' : '$e';
    return text.length > 180 ? text.substring(0, 180) : text;
  }

  /// iPhone shows a notification at the top by itself, also while the app is open, and keeps it in its
  /// list. On Android the app shows it at the top, where it waits until it is opened or closed.
  static bool shownByPhone = false;

  /// Tells the server the language of the signed-in person, so that notifications come in it.
  static Future<void> tellLanguage() async {
    try {
      if (SpectrumSupabase.client.auth.currentUser == null) return;
      await SpectrumSupabase.client.rpc('set_my_language', params: {'p_language': AppLanguage.instance.code});
    } catch (e) {
      debugPrint('Could not save the language: $e'); // Notifications then stay as they were.
    }
  }

  /// Asks permission (Android 13+) and tells the server this phone belongs to the signed-in person.
  static bool _registering = false;
  /// Tries again when the phone has no address for notifications yet (for example no internet at the start).
  static Future<void> registerAgain() async {
    if (_token == null && SpectrumSupabase.client.auth.currentUser != null) await register();
  }

  static Future<void> register() async {
    if (!_ready || _registering) return;
    _registering = true;
    try {
      final allowed = (await FirebaseMessaging.instance.requestPermission()).authorizationStatus == AuthorizationStatus.authorized;
      if (_iphone) {
        // Apple first gives the phone its own address; that can take a few seconds.
        var fromApple = await FirebaseMessaging.instance.getAPNSToken();
        for (var i = 0; i < 30 && fromApple == null; i++) {
          // The question at the start of the app can get lost: ask Apple again.
          if (i == 3 || i == 15) await FirebaseMessaging.instance.setAutoInitEnabled(true);
          await Future<void>.delayed(const Duration(seconds: 1));
          fromApple = await FirebaseMessaging.instance.getAPNSToken();
        }
        if (fromApple == null) {
          problem.value = 'Apple: no address';
          return;
        }
      }
      String? token;
      try {
        token = await FirebaseMessaging.instance.getToken();
      } catch (e) {
        if (!_iphone) rethrow;
        // The first answer can fail just after the start: once more.
        debugPrint('First try failed: $e');
        await Future<void>.delayed(const Duration(seconds: 6));
        token = await FirebaseMessaging.instance.getToken();
      }
      if (token == null) {
        problem.value = 'Google: no address';
        return;
      }
      _token = token;
      await SpectrumSupabase.client.rpc('register_push_token', params: {'p_token': token});
      problem.value = null;
      shownByPhone = _iphone && allowed;
      _refresh ??= FirebaseMessaging.instance.onTokenRefresh.listen((t) async {
        _token = t;
        try {
          await SpectrumSupabase.client.rpc('register_push_token', params: {'p_token': t});
          problem.value = null;
        } catch (_) {}
      });
    } catch (e) {
      _token = null;
      if (_noInternet(e)) {
        _later?.cancel();
        _later = Timer(const Duration(seconds: 30), registerAgain);
      } else {
        problem.value = _short(e);
      }
      debugPrint('Could not register for push notifications: $e');
    } finally {
      _registering = false;
    }
  }

  /// Before signing out: this phone stops receiving that person's notifications.
  static Future<void> unregister() async {
    shownByPhone = false;
    final token = _token;
    if (!_ready || token == null) return;
    try {
      await SpectrumSupabase.client.rpc('unregister_push_token', params: {'p_token': token})
          .timeout(const Duration(seconds: 5));
    } catch (_) {}
  }
}
