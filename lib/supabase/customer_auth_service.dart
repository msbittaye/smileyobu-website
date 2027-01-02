import 'dart:convert';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/foundation.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sign_in_with_apple/sign_in_with_apple.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'spectrum_supabase.dart';
import '../english_letters.dart';
import '../push_service.dart';

/// Customer authentication only; local preview orders are not synced.
class CustomerAuthService {
  SupabaseClient get _client => SpectrumSupabase.client;
  User? get currentUser => _client.auth.currentUser;
  Stream<AuthState> get authChanges => _client.auth.onAuthStateChange;

  Future<AuthResponse> signUpWithEmail(String email, String password, {required String fullName}) =>
      _client.auth.signUp(email: email.trim(), password: password,
        data: {'full_name': fullName.trim()});

  /// Sends the confirmation email for a new account once more.
  Future<void> resendConfirmation(String email) => _client.auth.resend(type: OtpType.signup, email: email.trim());

  Future<AuthResponse> signInWithEmail(String email, String password) =>
      _client.auth.signInWithPassword(email: email.trim(), password: password);

  /// Web client ID from Google Cloud (not a secret), set in supabase.local.json.
  static const googleWebClientId = String.fromEnvironment('GOOGLE_WEB_CLIENT_ID');
  /// iPhone client ID from Google Cloud (not a secret), also set in supabase.local.json.
  static const googleIosClientId = String.fromEnvironment('GOOGLE_IOS_CLIENT_ID');
  static bool _googleReady = false;
  static final String _googleNonce = _newNonce();

  static bool get onIphone => !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// A one-time code: Apple and Google put its fingerprint into their answer, and the server compares it.
  static String _newNonce() {
    final random = Random.secure();
    return base64Url.encode(List<int>.generate(24, (_) => random.nextInt(256)));
  }

  static String _fingerprint(String nonce) => sha256.convert(utf8.encode(nonce)).toString();

  /// Apple gives the name only the first time, so it is kept until the profile is saved.
  static String? _appleName;

  /// "Continue with Apple" (iPhone). True also when the person closed Apple's window.
  Future<bool> signInWithApple() async {
    final nonce = _newNonce();
    final AuthorizationCredentialAppleID apple;
    try {
      apple = await SignInWithApple.getAppleIDCredential(
        scopes: const [AppleIDAuthorizationScopes.email, AppleIDAuthorizationScopes.fullName],
        nonce: _fingerprint(nonce));
    } on SignInWithAppleAuthorizationException catch (e) {
      if (e.code == AuthorizationErrorCode.canceled) return true;
      rethrow;
    }
    final idToken = apple.identityToken;
    if (idToken == null) throw StateError('Apple gave no ID token');
    final name = [apple.givenName, apple.familyName].whereType<String>().join(' ').trim();
    if (name.isNotEmpty) _appleName = name;
    await _client.auth.signInWithIdToken(provider: OAuthProvider.apple, idToken: idToken, nonce: nonce);
    _rememberApple(apple.authorizationCode); // in the background: the person does not wait for it
    if (name.isNotEmpty) {
      try {
        await _client.auth.updateUser(UserAttributes(data: {'full_name': name}));
      } catch (_) {} // The person can still type the name in the profile.
    }
    return true;
  }

  /// Lets the server end the Apple sign-in later, when the account is deleted (Apple's rule).
  Future<void> _rememberApple(String code) async {
    try {
      await _client.functions.invoke('apple', body: {'action': 'save', 'code': code});
    } catch (_) {} // Signing in works without it; the next sign-in tries again.
  }

  /// Google sign-in inside the app: Android's own account picker, no browser and no
  /// "….supabase.co" address. If it is not set up (or fails), the browser sign-in is used.
  Future<bool> signInWithGoogle() async {
    final iphone = onIphone && googleIosClientId.isNotEmpty;
    if (googleWebClientId.isNotEmpty && !kIsWeb && (iphone || defaultTargetPlatform == TargetPlatform.android)) {
      try {
        final google = GoogleSignIn.instance;
        if (!_googleReady) {
          await google.initialize(serverClientId: googleWebClientId,
            clientId: iphone ? googleIosClientId : null, nonce: iphone ? _fingerprint(_googleNonce) : null);
          _googleReady = true;
        }
        final account = await google.authenticate();
        final idToken = account.authentication.idToken;
        if (idToken == null) throw StateError('Google gave no ID token');
        await _client.auth.signInWithIdToken(provider: OAuthProvider.google, idToken: idToken,
          nonce: iphone ? _googleNonce : null);
        return true;
      } on GoogleSignInException catch (e) {
        // The person closed the account picker: nothing to do.
        if (e.code == GoogleSignInExceptionCode.canceled) return true;
        debugPrint('Native Google sign-in failed (${e.code}): ${e.description} – using the browser');
      } on AuthException {
        rethrow; // e.g. Supabase does not accept the Google client ID yet – shown to the person.
      } catch (e) {
        debugPrint('Native Google sign-in failed: $e – using the browser');
      }
    }
    return _client.auth.signInWithOAuth(
      OAuthProvider.google,
      redirectTo: 'io.supabase.spectrumdelivery://login-callback/',
    );
  }

  /// Signing out also takes a rider offline, so no offers are sent to an
  /// account that is not signed in. After signing in again the rider stays
  /// offline until they tap "Go online". (Other accounts: nothing happens.)
  Future<void> signOut() async {
    _appleName = null;
    await PushService.unregister(); // This phone stops receiving this account's notifications.
    try {
      await _client.rpc('rider_set_online', params: {'p_online': false, 'p_lat': null, 'p_lng': null})
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      // Not a rider, or no connection: the server sets a silent rider offline after 10 minutes.
    }
    await _client.auth.signOut();
    // Next time Google asks which account to use.
    try { await GoogleSignIn.instance.signOut(); } catch (_) {}
  }

  static const _pendingResetKey = 'spectrum_pending_password_reset';

  /// Emails a reset link that opens the app on "Set a new password". The phone
  /// remembers the request, because the link signs in like a normal sign-in.
  Future<void> sendPasswordReset(String email) async {
    // The email now carries a one-time code (typed into the app), not a link:
    // email scanners (Outlook) used up links before the person tapped them, and a
    // code works even when the email is read on another device.
    await _client.auth.resetPasswordForEmail(email.trim(), redirectTo: 'io.supabase.spectrumdelivery://login-callback/');
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_pendingResetKey);
  }

  /// True while the app itself is checking a reset code, so the global
  /// "password recovery" listener does not open a second screen.
  static bool resettingWithCode = false;

  /// Checks the code from the reset email; on success the person is signed in
  /// and can choose a new password.
  Future<void> verifyRecoveryCode(String email, String code) async {
    await _client.auth.verifyOTP(type: OtpType.recovery, email: email.trim(), token: code.trim());
  }

  /// True once, when [email] signs in within 2 hours of asking for a reset
  /// on this phone (i.e. they came back through the reset link).
  static Future<bool> takePendingReset(String? email) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_pendingResetKey);
    if (raw == null || email == null) return false;
    try {
      final data = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      final at = DateTime.tryParse('${data['at'] ?? ''}');
      final fresh = at != null && DateTime.now().difference(at) < const Duration(hours: 2);
      if (!fresh) {
        await prefs.remove(_pendingResetKey);
        return false;
      }
      if (data['email'] != email.trim().toLowerCase()) return false;
      await prefs.remove(_pendingResetKey);
      return true;
    } catch (_) {
      await prefs.remove(_pendingResetKey);
      return false;
    }
  }

  /// Saves a new password for the signed-in (or recovering) account.
  Future<void> setNewPassword(String password) =>
      _client.auth.updateUser(UserAttributes(password: password));

  /// The database gives accounts without a name the placeholder "Customer".
  static bool isRealName(String? name) {
    final value = (name ?? '').trim();
    return value.isNotEmpty && value.toLowerCase() != 'customer' &&
        RegExp(r'[A-Za-zÀ-ÖØ-öø-ÿ]').hasMatch(value);
  }

  /// Name from the sign-in account itself (Google supplies one).
  String? metadataName() {
    final data = currentUser?.userMetadata;
    for (final key in ['full_name', 'name']) {
      final value = data?[key];
      final name = value is String ? inEnglishLetters(value).trim() : ''; // a Google name can be in Arabic letters
      if (isRealName(name)) return name;
    }
    final apple = inEnglishLetters(_appleName ?? '').trim();
    return currentUser != null && isRealName(apple) ? apple : null;
  }

  /// Name, phone and completion status of the signed-in customer. Works even
  /// before the profile SQL has been run, using the sign-in account as backup.
  Future<OwnProfile?> loadProfileDetails() async {
    final user = currentUser;
    if (user == null) return null;
    Map<String, dynamic>? row;
    try {
      row = await _client.from('profiles').select('id, full_name, phone, profile_completed_at')
          .eq('id', user.id).maybeSingle();
    } catch (_) {
      try { row = await loadOwnProfile(); } catch (_) { row = null; }
    }
    final data = user.userMetadata ?? const <String, dynamic>{};
    final dbName = inEnglishLetters('${row?['full_name'] ?? ''}').trim();
    final name = isRealName(dbName) ? dbName : metadataName();
    final dbPhone = '${row?['phone'] ?? ''}'.trim();
    final completed = row?['profile_completed_at'] != null || data['spectrum_profile_completed'] == true;
    return OwnProfile(
      fullName: name,
      phone: dbPhone.isNotEmpty ? dbPhone : '${data['phone_number'] ?? ''}'.trim(),
      email: user.email ?? '',
      completed: completed && name != null,
      deletionRequested: data['deletion_requested_at'] != null,
    );
  }

  /// Saves the customer's own name and phone. [acceptTerms] completes the
  /// first-time setup, after which the name is locked (the database refuses
  /// changes; SmileYobu support can correct it). Returns a warning when only
  /// the sign-in account copy could be saved.
  Future<String?> updateOwnProfile({required String fullName, required String phone, bool acceptTerms = false}) async {
    final name = fullName.trim();
    if (!isRealName(name)) throw ArgumentError('Please enter your full name.');
    try {
      await _client.rpc('update_own_profile', params: {
        'new_full_name': name, 'new_phone': phone.trim(), 'accept_terms': acceptTerms});
    } on PostgrestException catch (e) {
      if (e.message.toLowerCase().contains('locked')) throw StateError(e.message);
      await _saveToAccount(name, phone, acceptTerms);
      return 'Your details may not be saved completely. Please check them again later.';
    }
    await _saveToAccount(name, phone, acceptTerms);
    return null;
  }

  Future<void> _saveToAccount(String name, String phone, bool acceptTerms) =>
      _client.auth.updateUser(UserAttributes(data: {
        'full_name': name,
        'phone_number': phone.trim(),
        if (acceptTerms) 'terms_accepted_at': DateTime.now().toUtc().toIso8601String(),
        if (acceptTerms) 'spectrum_profile_completed': true,
      }));

  /// Asks SmileYobu to delete the account: Dispatch sees it under "Account deletion".
  Future<void> requestAccountDeletion() async {
    await _client.rpc('request_account_deletion');
    await _client.auth.updateUser(UserAttributes(data: {
      'deletion_requested_at': DateTime.now().toUtc().toIso8601String(),
    }));
  }

  Future<Map<String, dynamic>?> loadOwnProfile() async {
    final user = currentUser;
    if (user == null) return null;
    return _client.from('profiles').select('id, full_name, phone').eq('id', user.id).maybeSingle();
  }
}

class OwnProfile {
  const OwnProfile({required this.fullName, required this.phone, required this.email,
    required this.completed, this.deletionRequested = false});
  final String? fullName;
  final String phone;
  final String email;
  /// True once the customer finished the first-time setup.
  final bool completed;
  final bool deletionRequested;
  /// The name cannot be changed in the app after setup.
  bool get nameLocked => completed;
}
