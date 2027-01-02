import 'dart:async';

import 'package:flutter_localizations/flutter_localizations.dart';
import 'google_button.dart';
import 'phone_box.dart';
import 'i18n/material.dart';
import 'legal_links.dart';
import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'pricing.dart';
import 'offline_banner.dart';
import 'update_notice.dart';
import 'validators.dart';
import 'package:latlong2/latlong.dart';
import 'map_picker.dart';
import 'location_services.dart';
import 'settlement_service.dart';
import 'reverse_geocoding_service.dart';
import 'live_settlement_service.dart';
import 'coverage_service.dart';
import 'local_request_service.dart';
import 'payment_preview.dart';
import 'supabase/spectrum_supabase.dart';
import 'supabase/customer_auth_service.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'customer_deliveries.dart';
import 'delivery_chat.dart';
import 'dispatch_service.dart';
import 'english_name.dart';
import 'finance_service.dart';
import 'finance_widgets.dart';
import 'offer_alert.dart';
import 'rider_hub.dart';
import 'current_location.dart';
import 'photo_capture.dart';
import 'profile_page.dart';
import 'permissions_card.dart';
import 'google_maps_service.dart';
import 'goods_payment.dart';
import 'home_start.dart';
import 'sy_map.dart';
import 'parcel_info.dart';
import 'saved_places.dart';
import 'delivery_handover.dart';
import 'info_button.dart';
import 'booking_draft.dart';
import 'contact_button.dart';
import 'payment_choice.dart';
import 'pay_online_card.dart';
import 'customer_notifications.dart';
import 'fare_adjustment.dart';
import 'whatsapp_booking.dart';
import 'service_hours.dart';
import 'version_line.dart';
import 'whatsapp_help.dart';
import 'support_chat.dart';
import 'supabase/delivery_server.dart';
import 'supabase/dispatch_server.dart';
import 'online_rider_page.dart';
import 'online_bookings_page.dart';
import 'online_delivery_sync.dart';
import 'online_rider_tabs.dart';
import 'top_notice.dart';
import 'rider_admin.dart';
import 'missing_dialog.dart';
import 'request_sent_page.dart';
import 'dispatch_home.dart' show RiderApplicationsPage;
import 'dispatch_inbox.dart';
import 'dispatch_documents.dart';
import 'dispatch_live_map.dart' show DispatchLiveMapPage;
import 'dispatch_riders.dart' show VehicleRequestsPage;
import 'rider_documents_page.dart';
import 'signups_page.dart' show SignupsPage;
import 'dispatch_money.dart';
import 'push_service.dart';
import 'online_chat_page.dart';
import 'rider_application_page.dart';
import 'trip_booking.dart';
import 'vehicle_page.dart';
import 'shared_tracking.dart' show TrackingLinks;
import 'dispatch_food.dart';
import 'food_order_page.dart';
import 'food_server.dart';
import 'restaurant_page.dart';

final spectrumNavigatorKey = GlobalKey<NavigatorState>();
final spectrumMessengerKey = GlobalKey<ScaffoldMessengerState>();

/// Sound, vibration and a banner when a delivery offer goes to a rider.
Future<void> announceOffer(OfferEvent event) async {
  // Signed-in accounts: real offers reach riders through "Rider: go online".
  // Practice offers (simulated riders on this phone) make no sound or banner.
  if (DeliveryServer.signedIn) return;
  final state = await RiderStateStore.load();
  if (!RiderStateStore.alertAllRiders(state) && event.riderId != RiderStateStore.deviceRider(state)) return;
  await OfferAlert.play();
  spectrumMessengerKey.currentState?.showSnackBar(SnackBar(
    duration: const Duration(seconds: 12),
    content: Text('New delivery offer for ${SpectrumRiders.nameOf(event.riderId)}. Respond within 2 minutes.'),
    action: SnackBarAction(label: 'OPEN', onPressed: () => spectrumNavigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => RiderHubPage(initialRiderId: event.riderId)))),
  ));
}

/// A tapped notification: open the delivery or its messages.
Future<void> openFromNotification(Map<String, dynamic> data) async {
  final nav = spectrumNavigatorKey.currentState;
  if (nav == null) return;
  final kind = '${data['kind'] ?? ''}';
  final id = '${data['delivery_id'] ?? ''}';
  if (kind == 'chat' && id.isNotEmpty) {
    nav.push(MaterialPageRoute(builder: (_) => OnlineChatPage(deliveryId: id, title: 'Messages')));
  } else if (kind == 'delivery' && id.isNotEmpty) {
    Future<List<Map<String, dynamic>>> find() async =>
        (await LocalRequestService.recent()).where((r) => '${r['serverId']}' == id).toList();
    var match = await find();
    if (match.isEmpty) {
      await OnlineDeliverySync.restore(); // booked on another phone
      match = await find();
    }
    if (match.isNotEmpty) {
      nav.push(MaterialPageRoute(builder: (_) => MyDeliveriesPage(openReference: '${match.first['reference']}',
        desk: DeliveryServer.isDesk(match.first))));
    }
  }
  if (kind == 'dispatch_booking' && id.isNotEmpty) {
    await DispatchBoard.instance.refresh();
    final match = DispatchBoard.instance.deliveries.where((r) => '${r['id']}' == id).toList();
    if (match.isNotEmpty) nav.push(MaterialPageRoute(builder: (_) => DispatchBookingPage(r: match.first)));
  }
  if (kind == 'rider_application') nav.push(MaterialPageRoute(builder: (_) => const RiderApplicationsPage()));
  if (kind == 'application') nav.push(MaterialPageRoute(builder: (_) => const RiderApplicationPage()));
  if (kind == 'vehicle') nav.push(MaterialPageRoute(builder: (_) => const VehiclePage()));
  if (kind == 'vehicle_request') nav.push(MaterialPageRoute(builder: (_) => const VehicleRequestsPage()));
  if (kind == 'restaurant_change') nav.push(MaterialPageRoute(builder: (_) => const DispatchFoodPage()));
  if (kind == 'food_order') {
    await FoodServer.load();
    if (FoodServer.mine.isNotEmpty) {
      nav.push(MaterialPageRoute(builder: (_) => Scaffold(appBar: AppBar(title: const Text('Orders')), body: const RestaurantPage())));
    } else {
      nav.push(MaterialPageRoute(builder: (_) => const DispatchFoodPage()));
    }
  }
  if (kind == 'documents') nav.push(MaterialPageRoute(builder: (_) => const RiderDocumentsPage()));
  if (kind == 'rider_document') nav.push(MaterialPageRoute(builder: (_) => const DispatchDocumentsPage()));
  if (kind == 'bicycle_speed') nav.push(MaterialPageRoute(builder: (_) => const DispatchLiveMapPage()));
  if (kind == 'rider_account') nav.push(MaterialPageRoute(builder: (_) => const SupportChatPage()));
  if (kind == 'signup') nav.push(MaterialPageRoute(builder: (_) => const SignupsPage(initialTab: 1)));
  if (kind == 'support') nav.push(MaterialPageRoute(builder: (_) => const SupportChatPage()));
  if (kind == 'support_team') nav.push(MaterialPageRoute(builder: (_) => const SupportInboxPage()));
  if (kind == 'report') nav.push(MaterialPageRoute(builder: (_) => const ChatReportsPage()));
  // Offers open the rider's Home, which the app shows anyway.
}

/// In-app notification to the customer for each stage of their delivery.
void announceCustomerUpdate(String message, String reference) {
  // Riders and Dispatch do not get customer updates.
  if (DeliveryServer.signedIn && DispatchServer.staffOnly) return;
  if (PushService.shownByPhone) return; // iPhone has just shown the same notification
  // Drops in at the top like a phone notification; tap to open the delivery. It stays until the
  // next one, or until the person closes it.
  TopNotice.show(spectrumNavigatorKey.currentState?.overlay, message: message, stays: true,
    onTap: () => spectrumNavigatorKey.currentState?.push(
      MaterialPageRoute(builder: (_) => MyDeliveriesPage(openReference: reference))));
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  // Surface widget build failures on screen instead of leaving a blank form.
  ErrorWidget.builder = (details) => Material(
    color: const Color(0xFFFFF2F2),
    child: Padding(
      padding: const EdgeInsets.all(16),
      child: SingleChildScrollView(
        child: Text('SmileYobu could not display a form section.\n\n'
          '${details.exceptionAsString()}\n\n'
          'Please share this message so the exact issue can be corrected.',
          style: const TextStyle(color: Color(0xFF8B0000), fontSize: 15)),
      ),
    ),
  );

  FoodCheckoutPage.openDelivery = (id) => openFromNotification({'kind': 'delivery', 'delivery_id': id});
  await startSmileYobu();
}

/// Prepares the app and shows it. A problem is shown with "Try again" instead of staying on the logo.
Future<void> startSmileYobu() async {
  try {
    await _prepareApp();
    runApp(const SpectrumApp());
  } catch (e) {
    debugPrint('SmileYobu could not start: $e');
    runApp(StartProblem(details: '$e'));
  }
}

/// Shown when the app cannot start.
class StartProblem extends StatefulWidget {
  const StartProblem({super.key, required this.details});
  final String details;
  @override State<StartProblem> createState() => _StartProblemState();
}
class _StartProblemState extends State<StartProblem> {
  bool busy = false;
  @override Widget build(BuildContext context) => MaterialApp(
    debugShowCheckedModeBanner: false,
    home: Scaffold(body: SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: Column(
      mainAxisSize: MainAxisSize.min, children: [
        const Text('SmileYobu could not start', textAlign: TextAlign.center,
          style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        const Text('Please try again. If it happens again, send a picture of this page to support@smileyobu.com.',
          textAlign: TextAlign.center),
        const SizedBox(height: 16),
        FilledButton(
          onPressed: busy ? null : () async {
            setState(() => busy = true);
            await startSmileYobu();
            if (mounted) setState(() => busy = false);
          },
          child: Text(busy ? 'Please wait…' : 'Try again')),
        const SizedBox(height: 16),
        Text(widget.details, textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: Colors.grey)),
      ]))))),
  );
}

Future<void> _prepareApp() async {
  await AppLanguage.instance.load();
  await SpectrumSupabase.initialize();
  unawaited(Pricing.load()); // the prices of the server
  // Push notifications (works only when the Firebase settings are in supabase.local.json).
  // Never keeps the app waiting for more than a few seconds.
  await PushService.init().timeout(const Duration(seconds: 8), onTimeout: () {});
  AppLanguage.instance.addListener(PushService.tellLanguage); // when another language is chosen
  PushService.onOpen = openFromNotification;
  PushService.onForeground = (title, body, data) {
    if (PushService.shownByPhone) return;
    // Offers and delivery stages already show inside the open app; messages and decisions do not.
    final kind = '${data['kind'] ?? ''}';
    if (const {'chat', 'application', 'support', 'support_team', 'report', 'dispatch_booking', 'rider_application', 'signup',
        'documents', 'rider_document', 'bicycle_speed'}.contains(kind)) {
      TopNotice.show(spectrumNavigatorKey.currentState?.overlay, message: body.isEmpty ? title : '$title: $body',
        onTap: () => openFromNotification(data));
    }
  };
  await SpectrumAppearance.instance.load();
  DispatchService.offerStream.listen(announceOffer);
  DispatchService.startTicker();
  try {
    // The password-reset email link opens the app in "recovery" mode.
    SpectrumSupabase.client.auth.onAuthStateChange.listen((state) async {
      if (CustomerAuthService.resettingWithCode) return; // the code screen handles it
      if (state.event == AuthChangeEvent.passwordRecovery) {
        await CustomerAuthService.takePendingReset(state.session?.user.email);
        openPasswordRecovery();
      } else if (state.event == AuthChangeEvent.signedIn &&
          await CustomerAuthService.takePendingReset(state.session?.user.email)) {
        // The secure (PKCE) reset link arrives as a normal sign-in.
        openPasswordRecovery();
      }
    });
  } catch (_) { /* Supabase not configured (guest-only run). */ }
  CustomerNotifications.start(announceCustomerUpdate);
  OnlineDeliverySync.start();
  // Tracking links from WhatsApp or SMS open here (no sign-in needed).
  unawaited(TrackingLinks.start(spectrumNavigatorKey));
}
/// One height for all dashboard tiles (Rider and Dispatch). It grows with
/// the phone's text-size setting so labels are never cut off.
double spectrumTileHeight(BuildContext context) {
  final scaler = MediaQuery.textScalerOf(context);
  return 24 + 24 + scaler.scale(25) * 1.3 + scaler.scale(14) * 1.5 + 12;
}

const locations = [
  'Select location on map',
  'Google Plus Code',
  'GPS Coordinates',
  'Settlement / Town / Village',
];
const spectrumNavy = Color(0xFF141D27);
const spectrumOrange = Color(0xFFF59E0B);
const spectrumGreen = Color(0xFF08786C); // Reserved for success/completed statuses.

class SpectrumAppearance extends ChangeNotifier {
  SpectrumAppearance._();
  static final instance = SpectrumAppearance._();
  static const preferenceKey = 'spectrum_appearance_mode';
  ThemeMode mode = ThemeMode.system;
  Future<void> load() async {
    final prefs = await SharedPreferences.getInstance();
    switch (prefs.getString(preferenceKey)) {
      case 'light': mode = ThemeMode.light; break;
      case 'dark': mode = ThemeMode.dark; break;
      default: mode = ThemeMode.system;
    }
    notifyListeners();
  }
  Future<void> choose(ThemeMode next) async {
    mode = next;
    notifyListeners();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(preferenceKey, next.name);
  }
}

ThemeData spectrumTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final scheme = ColorScheme.fromSeed(
    seedColor: spectrumOrange, brightness: brightness,
    primary: spectrumOrange,
    onPrimary: spectrumNavy,
    surface: dark ? const Color(0xFF141D27) : const Color(0xFFFFFFFF),
    onSurface: dark ? const Color(0xFFF5F6F8) : spectrumNavy,
  );
  // The letters of an iPhone need no extra space between them; with it, texts look too big and wrap early.
  const tight = TextStyle(letterSpacing: 0);
  final iphone = defaultTargetPlatform == TargetPlatform.iOS;
  return ThemeData(
    useMaterial3: true, brightness: brightness, colorScheme: scheme,
    textTheme: iphone ? const TextTheme(
      titleMedium: tight, titleSmall: tight, bodyLarge: tight, bodyMedium: tight, bodySmall: tight,
      labelLarge: tight, labelMedium: tight, labelSmall: tight) : null,
    scaffoldBackgroundColor: dark ? const Color(0xFF101720) : const Color(0xFFF7FAF9),
    appBarTheme: AppBarTheme(backgroundColor: scheme.surface, foregroundColor: scheme.onSurface),
    filledButtonTheme: FilledButtonThemeData(style: FilledButton.styleFrom(
      backgroundColor: spectrumOrange, foregroundColor: spectrumNavy,
      disabledBackgroundColor: dark ? Colors.grey.shade700 : Colors.grey.shade300,
      disabledForegroundColor: dark ? Colors.grey.shade300 : Colors.grey.shade600,
      // Size(64, 48), not Size.fromHeight(48): fromHeight sets an infinite minimum
      // width, which crashes the layout of any button placed inside a Row
      // (this was the cause of the blank Pickup screen). Buttons inside
      // stretched Columns still fill the full width.
      minimumSize: const Size(64, 48),
      textStyle: const TextStyle(fontWeight: FontWeight.w700),
    )),
    outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
      foregroundColor: dark ? const Color(0xFFFFC65C) : const Color(0xFF8A4A00),
      side: BorderSide(color: dark ? const Color(0xFFFFC65C) : const Color(0xFFAA6200)),
      // Size(64, 48), not Size.fromHeight(48): fromHeight sets an infinite minimum
      // width, which crashes the layout of any button placed inside a Row
      // (this was the cause of the blank Pickup screen). Buttons inside
      // stretched Columns still fill the full width.
      minimumSize: const Size(64, 48),
    )),
    textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(
      foregroundColor: dark ? const Color(0xFFFFC65C) : const Color(0xFF8A4A00))),
    // Compact text boxes across the app.
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      focusedBorder: OutlineInputBorder(borderSide: const BorderSide(color: spectrumOrange, width: 2), borderRadius: BorderRadius.circular(5)),
    ),
  );
}

class SpectrumApp extends StatelessWidget {
  const SpectrumApp({super.key});
  @override Widget build(BuildContext context) => AnimatedBuilder(
    animation: Listenable.merge([SpectrumAppearance.instance, AppLanguage.instance]),
    builder: (context, _) => MaterialApp(
      locale: AppLanguage.instance.locale,
      supportedLocales: AppLanguage.supported,
      localizationsDelegates: GlobalMaterialLocalizations.delegates, // date pickers, and right-to-left for Arabic
      navigatorKey: spectrumNavigatorKey,
      scaffoldMessengerKey: spectrumMessengerKey,
      debugShowCheckedModeBanner: false,
      title: 'SmileYobu',
      theme: spectrumTheme(Brightness.light),
      darkTheme: spectrumTheme(Brightness.dark),
      themeMode: SpectrumAppearance.instance.mode,
      // Red "No internet connection" bar above every screen when offline.
      // The buttons of the phone (bottom) never cover the last line of a page.
      builder: (context, child) => OfflineBanner(child: ColoredBox(color: Theme.of(context).colorScheme.surface,
        child: SafeArea(top: false, left: false, right: false, child: child ?? const SizedBox.shrink()))),
      home: const SpectrumWelcome(),
    ),
  );
}

class SpectrumAppearancePage extends StatelessWidget {
  const SpectrumAppearancePage({super.key});
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Appearance')),
    body: AnimatedBuilder(
      animation: SpectrumAppearance.instance,
      builder: (context, _) => RadioGroup<ThemeMode>(
        groupValue: SpectrumAppearance.instance.mode,
        onChanged: (v) { if (v != null) SpectrumAppearance.instance.choose(v); },
        child: ListView(children: [
        const ListTile(title: Text('Choose your appearance'),
          subtitle: Text('Your choice is saved on this device.')),
        RadioListTile<ThemeMode>(title: const Text('Use device settings (recommended)'),
          secondary: const Icon(Icons.settings_brightness_outlined),
          value: ThemeMode.system),
        RadioListTile<ThemeMode>(title: const Text('Light'), secondary: const Icon(Icons.light_mode_outlined),
          value: ThemeMode.light),
        RadioListTile<ThemeMode>(title: const Text('Dark'), secondary: const Icon(Icons.dark_mode_outlined),
          value: ThemeMode.dark),
      ])),
    ),
  );
}

class SpectrumAppearanceButton extends StatelessWidget {
  const SpectrumAppearanceButton({super.key});
  @override Widget build(BuildContext context) => IconButton(
    tooltip: tr('Appearance settings'), icon: const Icon(Icons.palette_outlined),
    onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SpectrumAppearancePage())),
  );
}

/// The wide logo: map pin with the motorbike, and the name.
class SmileYobuLogo extends StatelessWidget {
  const SmileYobuLogo({super.key, this.width = 340});
  final double width;
  @override Widget build(BuildContext context) => Image.asset(
    'assets/branding/smileyobu_wide.png', width: width, fit: BoxFit.contain, semanticLabel: 'SmileYobu');
}

/// The small logo inside the app: only the pin, because the name could not be read at this size.
class SpectrumBrand extends StatelessWidget {
  const SpectrumBrand({super.key, this.size = 110});
  final double size;
  @override Widget build(BuildContext context) => Image.asset(
    'assets/branding/smileyobu_pin.png', width: size, height: size,
    fit: BoxFit.contain, semanticLabel: 'SmileYobu logo: a delivery motorbike in a map pin',
  );
}

/// The name as a wordmark: "Smile" bold, "Yobu" in the brand orange.
class SmileYobuWordmark extends StatelessWidget {
  const SmileYobuWordmark({super.key, this.fontSize = 28});
  final double fontSize;
  @override Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    return Text.rich(
      TextSpan(children: [
        TextSpan(text: 'Smile', style: TextStyle(fontWeight: FontWeight.w800, color: Theme.of(context).colorScheme.onSurface)),
        TextSpan(text: 'Yobu', style: TextStyle(fontWeight: FontWeight.w600,
          // Darker orange on light backgrounds keeps the text readable.
          color: dark ? spectrumOrange : const Color(0xFFB45309))),
      ]),
      textAlign: TextAlign.center,
      style: TextStyle(fontSize: fontSize, height: 1.1),
      semanticsLabel: 'SmileYobu',
    );
  }
}

class SpectrumWelcome extends StatefulWidget {
  const SpectrumWelcome({super.key});
  @override State<SpectrumWelcome> createState() => _SpectrumWelcomeState();
}
class _SpectrumWelcomeState extends State<SpectrumWelcome> {
  final auth = CustomerAuthService();
  @override Widget build(BuildContext context) => StreamBuilder<AuthState>(
    stream: auth.authChanges,
    builder: (context, snapshot) {
      final user = auth.currentUser;
      if (user != null) return Home(key: ValueKey(user.id));
      return Scaffold(appBar: AppBar(actions: const [LanguageButton(), SpectrumAppearanceButton()]), body: SafeArea(child: Center(child: SingleChildScrollView(
        padding: const EdgeInsets.all(24), child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Logo and words in one orange box, the same in the light and the dark theme (owner, 29 Dec 2026).
          Center(child: Container(
            width: 340,
            padding: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(color: const Color(0xFFF59E0B), borderRadius: BorderRadius.circular(14)),
            child: const Column(mainAxisSize: MainAxisSize.min, children: [
              SmileYobuLogo(),
              Text('Delivered with a smile', textAlign: TextAlign.center,
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w700, color: Color(0xFF1B2A4A))),
            ]),
          )),
          const SizedBox(height: 32),
          // Pre-launch (5.2): no guest/practice mode – everyone signs in. Google first: no new password.
          GoogleButton(
            onPressed: () async {
              try {
                final launched = await auth.signInWithGoogle();
                if (!launched && context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Could not open Google sign-in. Please try again.')));
                }
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Google sign-in could not start. Check your connection.')));
                }
              }
            },
            onApple: () async {
              try {
                await auth.signInWithApple();
              } catch (_) {
                if (context.mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    const SnackBar(content: Text('Could not sign in with Apple. Please try again.')));
                }
              }
            },
          ),
          const OrWithEmail(),
          OutlinedButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SpectrumAuthPage(register: false))), child: const Text('Sign in')),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => const SpectrumAuthPage(register: true))), child: const Text('Create an account')),
          const OrWithEmail(text: 'or without an account'),
          const WhatsAppButton(),
          const SizedBox(height: 8),
          const Center(child: VersionLine()),
        ])),
      ))));
    },
  );
}

/// Opened from the password-reset email link.
class SetNewPasswordPage extends StatefulWidget {
  const SetNewPasswordPage({super.key});
  @override State<SetNewPasswordPage> createState() => _SetNewPasswordPageState();
}
class _SetNewPasswordPageState extends State<SetNewPasswordPage> {
  final first = TextEditingController();
  final second = TextEditingController();
  bool busy = false, obscure = true, obscureAgain = true;
  String? message;
  @override void dispose() {
    passwordRecoveryActive.value = false;
    first.dispose(); second.dispose(); super.dispose();
  }
  Future<void> save() async {
    if (first.text.length < 6) { setState(() => message = 'Use at least six characters.'); return; }
    if (first.text != second.text) { setState(() => message = 'The two passwords are not the same.'); return; }
    setState(() { busy = true; message = null; });
    try {
      await CustomerAuthService().setNewPassword(first.text);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed. You are signed in.')));
      Navigator.of(context).pop();
    } on AuthException catch (e) {
      if (mounted) setState(() => message = e.message);
    } catch (_) {
      if (mounted) setState(() => message = 'Could not save the new password. Please try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Set a new password')),
    body: ListView(padding: const EdgeInsets.all(24), children: [
      const Text('Choose a new password for your SmileYobu account.'),
      const SizedBox(height: 16),
      TextField(controller: first, obscureText: obscure, autofillHints: const [AutofillHints.newPassword],
        decoration: InputDecoration(labelText: 'New password', border: const OutlineInputBorder(),
          suffixIcon: IconButton(onPressed: () => setState(() => obscure = !obscure),
            icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
      const SizedBox(height: 12),
      TextField(controller: second, obscureText: obscureAgain,
        decoration: InputDecoration(labelText: 'Type it again', border: const OutlineInputBorder(),
          suffixIcon: IconButton(onPressed: () => setState(() => obscureAgain = !obscureAgain),
                icon: Icon(obscureAgain ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
      if (message != null) Padding(padding: const EdgeInsets.only(top: 12),
        child: Text(message!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      const SizedBox(height: 16),
      FilledButton(onPressed: busy ? null : save, child: Text(busy ? 'Saving…' : 'Save new password')),
    ]),
  );
}

/// Forgot password, step 2: type the code from the email and choose a new password.
/// (A code instead of a link: works when the email is opened on another device,
/// and email scanners cannot use it up before the person does.)
class ResetWithCodePage extends StatefulWidget {
  const ResetWithCodePage({super.key, required this.email});
  final String email;
  @override State<ResetWithCodePage> createState() => _ResetWithCodePageState();
}
class _ResetWithCodePageState extends State<ResetWithCodePage> {
  final auth = CustomerAuthService();
  final code = TextEditingController();
  final first = TextEditingController();
  final second = TextEditingController();
  bool busy = false, obscure = true, obscureAgain = true;
  String? message;
  DateTime sentAt = DateTime.now();
  @override void dispose() {
    CustomerAuthService.resettingWithCode = false;
    code.dispose(); first.dispose(); second.dispose(); super.dispose();
  }
  Future<void> save() async {
    final c = code.text.replaceAll(RegExp(r'\s'), '');
    if (!RegExp(r'^\d{6,10}$').hasMatch(c)) { setState(() => message = 'Type the code from the email (numbers only).'); return; }
    if (first.text.length < 6) { setState(() => message = 'Use at least six characters for the new password.'); return; }
    if (first.text != second.text) { setState(() => message = 'The two passwords are not the same.'); return; }
    setState(() { busy = true; message = null; });
    CustomerAuthService.resettingWithCode = true;
    try {
      await auth.verifyRecoveryCode(widget.email, c);
      await auth.setNewPassword(first.text);
      TextInput.finishAutofillContext();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Password changed. You are signed in.')));
      Navigator.of(context).popUntil((route) => route.isFirst);
    } on AuthException catch (e) {
      final t = e.message.toLowerCase();
      if (mounted) {
        setState(() => message = t.contains('expired') || t.contains('invalid') || t.contains('otp')
            ? 'This code is wrong or has expired. Check the latest email, or tap "Send a new code".'
            : friendlyAuthError(e));
      }
    } catch (_) {
      if (mounted) setState(() => message = 'Could not change the password. Check your connection and try again.');
    } finally {
      CustomerAuthService.resettingWithCode = false;
      if (mounted) setState(() => busy = false);
    }
  }
  Future<void> resend() async {
    if (DateTime.now().difference(sentAt) < const Duration(seconds: 60)) {
      setState(() => message = 'Please wait a minute before asking for a new code.');
      return;
    }
    setState(() { busy = true; message = null; });
    try {
      await auth.sendPasswordReset(widget.email);
      sentAt = DateTime.now();
      if (mounted) setState(() => message = 'A new code is on its way. Use the newest email.');
    } on AuthException catch (e) {
      if (mounted) setState(() => message = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => message = 'Could not send a new code. Check your connection.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Reset your password')),
    body: AutofillGroup(child: ListView(padding: const EdgeInsets.all(24), children: [
      Text('If an account exists for ${widget.email}, we have emailed it a code. '
          'Type the code below and choose a new password. The code works for 1 hour.'),
      const SizedBox(height: 6),
      const Text('Not there? Check your Junk or Spam folder. If you joined with Google, '
          'go back and use "Continue with Google" instead.', style: TextStyle(fontSize: 13)),
      const SizedBox(height: 16),
      TextField(controller: code, keyboardType: TextInputType.number, maxLength: 10, inputFormatters: const [WesternDigits()],
        autofillHints: const [AutofillHints.oneTimeCode],
        decoration: const InputDecoration(labelText: 'Code from the email', border: OutlineInputBorder(), counterText: '')),
      const SizedBox(height: 12),
      TextField(controller: first, obscureText: obscure, autofillHints: const [AutofillHints.newPassword],
        decoration: InputDecoration(labelText: 'New password', border: const OutlineInputBorder(),
          suffixIcon: IconButton(onPressed: () => setState(() => obscure = !obscure),
            icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
      const SizedBox(height: 12),
      TextField(controller: second, obscureText: obscureAgain,
        decoration: InputDecoration(labelText: 'Type it again', border: const OutlineInputBorder(),
          suffixIcon: IconButton(onPressed: () => setState(() => obscureAgain = !obscureAgain),
                icon: Icon(obscureAgain ? Icons.visibility_outlined : Icons.visibility_off_outlined)))),
      if (message != null) Padding(padding: const EdgeInsets.only(top: 12),
        // Good news is never shown in red.
        child: Text(message!, style: TextStyle(color: message!.startsWith('A new code') ? null : Theme.of(context).colorScheme.error))),
      const SizedBox(height: 16),
      FilledButton(onPressed: busy ? null : save, child: Text(busy ? 'Please wait…' : 'Save new password')),
      const SizedBox(height: 8),
      TextButton(onPressed: busy ? null : resend, child: const Text('Send a new code')),
    ])),
  );
}

/// Shows "Set a new password" once the app is ready (the email link can
/// open the app before its first screen exists).
/// True while "Set a new password" is open, so the profile screen waits.
final passwordRecoveryActive = ValueNotifier<bool>(false);

void openPasswordRecovery() {
  passwordRecoveryActive.value = true;
  final navigator = spectrumNavigatorKey.currentState;
  if (navigator == null) {
    WidgetsBinding.instance.addPostFrameCallback((_) => openPasswordRecovery());
    return;
  }
  navigator.push(MaterialPageRoute(builder: (_) => const SetNewPasswordPage()));
}

/// Auth errors in plain words (Supabase sometimes returns raw JSON such as
/// {"code":"unexpected_failure","message":"Error sending recovery email"}).
String friendlyAuthError(AuthException e) {
  final text = e.message.toLowerCase();
  if (text.contains('error sending') || text.contains('unexpected_failure')) {
    return 'We could not send the email right now. Please try again in a few minutes.';
  }
  if (text.contains('rate limit') || text.contains('too many')) {
    return 'Too many attempts. Please wait a few minutes and try again.';
  }
  if (text.contains('invalid login credentials')) {
    return 'The email or the password is wrong, or there is no account with this email. If you joined with Google, use "Continue with Google".';
  }
  if (text.contains('email not confirmed')) {
    return 'Please open the confirmation link we emailed you (check Junk or Spam), then sign in.';
  }
  if (text.contains('already registered') || text.contains('already been registered')) {
    return 'An account with this email already exists. Sign in instead, or use "Forgot password?".';
  }
  return e.message.startsWith('{') ? 'Something went wrong. Please try again.' : e.message;
}

class SpectrumAuthPage extends StatefulWidget {
  const SpectrumAuthPage({super.key, required this.register});
  final bool register;
  @override State<SpectrumAuthPage> createState() => _SpectrumAuthPageState();
}
class _SpectrumAuthPageState extends State<SpectrumAuthPage> {
  final auth = CustomerAuthService();
  final formKey = GlobalKey<FormState>();
  final name = TextEditingController();
  final email = TextEditingController();
  final password = TextEditingController();
  final repeated = TextEditingController();
  bool busy = false, obscure = true, obscureAgain = true;
  /// The account exists; the person still has to open the link in the email.
  bool created = false;
  bool goodNews = false;
  DateTime sentAt = DateTime.now();
  String? message;
  StreamSubscription<AuthState>? authSubscription;
  @override void initState() {
    super.initState();
    authSubscription = auth.authChanges.listen((state) {
      if (state.session != null && mounted) {
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    });
  }
  @override void dispose() { authSubscription?.cancel(); name.dispose(); email.dispose(); password.dispose(); repeated.dispose(); super.dispose(); }
  Future<void> submit() async {
    if (!(formKey.currentState?.validate() ?? false)) {
      return showMissing(context, [
        if (widget.register && !SpectrumNameGuide.valid(EnglishName.of(name))) 'Enter your full name.',
        if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email.text.trim())) 'Enter a valid email address.',
        if (password.text.isEmpty) 'Please enter your password.'
        else if (password.text.length < 6) 'The password needs at least six characters.',
        if (widget.register && repeated.text != password.text) 'The two passwords are not the same.',
      ]);
    }
    setState(() { busy = true; message = null; });
    try {
      if (widget.register) {
        final response = await auth.signUpWithEmail(email.text, password.text, fullName: EnglishName.of(name));
        TextInput.finishAutofillContext();
        if (!mounted) return;
        final identities = response.user?.identities;
        if (response.session == null && identities != null && identities.isEmpty) {
          // Supabase gives no error for an email that is already in use.
          setState(() => message = 'An account with this email already exists. Sign in instead, or use "Forgot password?".');
        } else if (response.session == null) {
          setState(() { created = true; sentAt = DateTime.now(); });
        } else {
          Navigator.of(context).popUntil((route) => route.isFirst);
        }
      } else {
        await auth.signInWithEmail(email.text, password.text);
        // Signed in: ask the phone's password manager to save the email and password.
        TextInput.finishAutofillContext();
        if (!mounted) return;
        Navigator.of(context).popUntil((route) => route.isFirst);
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => message = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => message = 'Authentication failed. Check your connection and try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  /// After the link in the email was opened: straight into the account.
  Future<void> confirmed() async {
    setState(() { busy = true; message = null; goodNews = false; });
    try {
      await auth.signInWithEmail(email.text, password.text);
      if (!mounted) return;
      Navigator.of(context).popUntil((route) => route.isFirst);
    } on AuthException catch (e) {
      if (mounted) setState(() => message = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => message = 'Authentication failed. Check your connection and try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> sendLinkAgain() async {
    if (DateTime.now().difference(sentAt) < const Duration(seconds: 60)) {
      setState(() { goodNews = false; message = 'Please wait a minute before asking for a new email.'; });
      return;
    }
    setState(() { busy = true; message = null; goodNews = false; });
    try {
      await auth.resendConfirmation(email.text);
      sentAt = DateTime.now();
      if (mounted) setState(() { goodNews = true; message = 'A new email is on its way.'; });
    } on AuthException catch (e) {
      if (mounted) setState(() => message = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => message = 'Could not send the email. Check your connection.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  Widget _createdPage(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Create an account'), actions: const [SpectrumAppearanceButton()]),
    body: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24),
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Icon(Icons.check_circle, size: 84, color: Color(0xFF2E8B3D)),
          const SizedBox(height: 16),
          const Text('Your account is created', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          Text('We sent an email to ${email.text.trim()}.', textAlign: TextAlign.center, style: const TextStyle(fontSize: 16)),
          const SizedBox(height: 8),
          const Text('One last step: open the link in the email, then come back here.', textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16)),
          const SizedBox(height: 24),
          if (message != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(message!, textAlign: TextAlign.center,
            style: TextStyle(color: goodNews ? null : Theme.of(context).colorScheme.error))),
          FilledButton(onPressed: busy ? null : confirmed, child: Text(busy ? 'Please wait…' : 'I opened the link – continue')),
          const SizedBox(height: 12),
          TextButton(onPressed: busy ? null : sendLinkAgain, child: const Text('Send the email again')),
          const Text('Not there? Check your Junk or Spam folder.', textAlign: TextAlign.center, style: TextStyle(fontSize: 13)),
        ])))),
  );
  /// Shown next to the Google button, not at the email part.
  String? googleMessage;
  Future<void> google() async {
    setState(() { busy = true; message = null; googleMessage = null; });
    try {
      final launched = await auth.signInWithGoogle();
      if (!mounted) return;
      if (!launched) setState(() => googleMessage = 'Could not open Google sign-in. Please try again.');
    } on AuthException catch (e) {
      if (mounted) setState(() => googleMessage = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => googleMessage = 'Google sign-in could not start. Check your connection.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> apple() async {
    setState(() { busy = true; message = null; googleMessage = null; });
    try {
      await auth.signInWithApple();
    } on AuthException catch (e) {
      if (mounted) setState(() => googleMessage = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => googleMessage = 'Could not sign in with Apple. Please try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  Future<void> forgotPassword() async {
    final controller = TextEditingController(text: email.text.trim());
    final address = await showDialog<String>(context: context, builder: (dialogContext) => AlertDialog(
      title: const Text('Reset your password'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const Text('Enter the email you signed up with. We will send you a link to set a new password.'),
        const SizedBox(height: 12),
        TextField(controller: controller, keyboardType: TextInputType.emailAddress, autofocus: true,
          decoration: const InputDecoration(labelText: 'Email address', border: OutlineInputBorder())),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, controller.text.trim()), child: const Text('Send link')),
      ],
    ));
    if (address == null || !mounted) return;
    if (!RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(address)) {
      setState(() => message = 'Enter a valid email address to reset your password.');
      return;
    }
    setState(() { busy = true; message = null; });
    try {
      await auth.sendPasswordReset(address);
      if (mounted) {
        setState(() => message = null);
        Navigator.push(context, MaterialPageRoute(builder: (_) => ResetWithCodePage(email: address)));
      }
    } on AuthException catch (e) {
      if (mounted) setState(() => message = friendlyAuthError(e));
    } catch (_) {
      if (mounted) setState(() => message = 'Could not send the reset link. Check your connection and try again.');
    } finally { if (mounted) setState(() => busy = false); }
  }
  @override Widget build(BuildContext context) => created ? _createdPage(context) : Scaffold(
    appBar: AppBar(title: Text(widget.register ? 'Create an account' : 'Sign in'), actions: const [SpectrumAppearanceButton()]),
    body: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24),
      // AutofillGroup + finishAutofillContext: Google Password Manager / Samsung Pass
      // offer to save the email and password, and fill them in next time.
      child: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 460), child: AutofillGroup(child: Form(key: formKey,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Center(child: SmileYobuLogo(width: 260)), const SizedBox(height: 24),
          if (widget.register) ...[
            GoogleButton(onPressed: busy ? null : google, onApple: busy ? null : apple),
            if (googleMessage != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(googleMessage!,
              textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error))),
            const OrWithEmail(),
            TextFormField(controller: name, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Full name', border: OutlineInputBorder()),
              validator: (_) => SpectrumNameGuide.valid(EnglishName.of(name)) ? null : 'Enter your full name.'),
            EnglishName(name),
            const SizedBox(height: 12),
          ],
          TextFormField(controller: email, keyboardType: TextInputType.emailAddress, autofillHints: const [AutofillHints.email, AutofillHints.username],
            decoration: const InputDecoration(labelText: 'Email address', border: OutlineInputBorder()),
            validator: (v) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch((v ?? '').trim()) ? null : 'Enter a valid email address.'),
          const SizedBox(height: 12),
          TextFormField(controller: password, obscureText: obscure, autofillHints: [widget.register ? AutofillHints.newPassword : AutofillHints.password],
            decoration: InputDecoration(labelText: 'Password', border: const OutlineInputBorder(),
              suffixIcon: IconButton(onPressed: () => setState(() => obscure = !obscure),
                icon: Icon(obscure ? Icons.visibility_outlined : Icons.visibility_off_outlined))),
            validator: (v) => (v ?? '').length >= 6 ? null : 'Use at least six characters.'),
          if (widget.register) ...[
            const SizedBox(height: 12),
            TextFormField(controller: repeated, obscureText: obscureAgain, autofillHints: const [AutofillHints.newPassword],
              decoration: InputDecoration(labelText: 'Type the password again', border: const OutlineInputBorder(),
                suffixIcon: IconButton(onPressed: () => setState(() => obscureAgain = !obscureAgain),
                icon: Icon(obscureAgain ? Icons.visibility_outlined : Icons.visibility_off_outlined))),
              validator: (v) => v == password.text ? null : 'The two passwords are not the same.'),
          ],
          if (!widget.register) Align(alignment: Alignment.centerRight,
            child: TextButton(onPressed: busy ? null : forgotPassword, child: const Text('Forgot password?')))
          else const SizedBox(height: 16),
          if (message != null) Padding(padding: const EdgeInsets.only(bottom: 12), child: Text(message!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          FilledButton(onPressed: busy ? null : submit, child: Text(busy ? 'Please wait…' : widget.register ? 'Create account' : 'Sign in')),
          if (!widget.register) ...[
            const SizedBox(height: 12),
            GoogleButton(first: false, onPressed: busy ? null : google, onApple: busy ? null : apple),
            if (googleMessage != null) Padding(padding: const EdgeInsets.only(top: 12), child: Text(googleMessage!,
              textAlign: TextAlign.center, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          ],
          const SizedBox(height: 12),
          if (widget.register) const Center(child: LegalLinks()),
          TextButton(onPressed: busy ? null : () => Navigator.pushReplacement(context,
            MaterialPageRoute(builder: (_) => SpectrumAuthPage(register: !widget.register))),
            child: Text(widget.register ? 'Already registered? Sign in' : 'New customer? Create an account')),
        ]),
      ))))),
  );
}

class Home extends StatefulWidget {
  const Home({super.key, this.guest = false});
  final bool guest;
  @override State<Home> createState() => _HomeState();
}
class _HomeState extends State<Home> {
  final auth = CustomerAuthService();
  final phoneController = TextEditingController();
  String? accountName;
  bool profileLoading = false;
  Map<String, dynamic>? draft;
  /// Selected bottom tab: 0 Home, 1 My deliveries, 2 Profile.
  int tab = 0;
  /// Roles of the signed-in account (customer, rider, dispatcher, admin).
  /// Staff screens are shown only to accounts that have the role.
  Set<String> roles = const {};
  bool rolesLoaded = false;
  @override void initState() {
    super.initState();
    SavedPlacesStore.changes.addListener(loadDraft); // places from the account
    LocalRequestService.changes.addListener(loadDraft); // recent deliveries that arrive from the server
    loadProfile(); loadDraft(); loadRoles();
  }

  Future<void> loadRoles() async {
    if (!signedIn) {
      rolesLoaded = true;
      return;
    }
    final found = await DispatchServer.roles();
    String? saved;
    try {
      final prefs = await SharedPreferences.getInstance();
      saved = prefs.getString(_modeKey);
    } catch (_) { /* First use on this phone. */ }
    if (!mounted) return;
    setState(() { roles = found; mode = saved; rolesLoaded = true; });
    // Food, and the restaurants this person works for. Home changes when the answer comes.
    FoodServer.load().then((_) {
      if (!mounted) return;
      setState(() {});
      DispatchServer.activeMode = activeMode;
    });
    DispatchServer.activeMode = activeMode;
    loadApplication(announce: true);
    PushService.tellLanguage(); // Notifications come in the language of the app.
    PushService.register(); // This phone receives this account's notifications.
    // Android closed the app while a photo was being taken for the rider application.
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getString(RiderApplicationPage.pendingPhotoKey) != null && mounted) {
        Navigator.push(context, MaterialPageRoute(builder: (_) => const RiderApplicationPage()));
      }
    } catch (_) { /* Nothing to reopen. */ }
  }

  bool get isDispatch => roles.contains('dispatcher') || roles.contains('admin');

  /// How this account can use the app. Everyone without a staff role is a customer.
  List<String> get modes => [
    if (roles.contains('customer') || (!roles.contains('rider') && !isDispatch)) 'customer',
    if (roles.contains('rider')) 'rider',
    if (isDispatch) 'dispatch',
    if (FoodServer.mine.isNotEmpty) 'restaurant',
  ];

  /// The chosen way of using the app (remembered on this phone per account).
  String? mode;
  String get _modeKey => 'spectrum_app_mode_${auth.currentUser?.id ?? 'guest'}';

  String get activeMode {
    final available = modes;
    final chosen = mode;
    if (chosen != null && available.contains(chosen)) return chosen;
    // First time: the staff role, because that is why the account was given it.
    return available.contains('dispatch') ? 'dispatch' : available.contains('rider') ? 'rider' : available.contains('restaurant') ? 'restaurant' : 'customer';
  }

  bool get riderOnly => signedIn && activeMode == 'rider';
  bool get dispatchOnly => signedIn && activeMode == 'dispatch';
  bool get restaurantOnly => signedIn && activeMode == 'restaurant';

  /// "Use the app as": a rider goes offline first, and cannot switch during a delivery.
  Future<void> switchMode(String next) async {
    if (next == activeMode) return;
    final messenger = ScaffoldMessenger.of(context);
    if (activeMode == 'rider') {
      try {
        final state = await DispatchServer.riderHeartbeat(null, null);
        if (state['active'] != null) {
          messenger.showSnackBar(const SnackBar(content: Text('Finish your current delivery before switching.')));
          return;
        }
        if (state['online'] == true) {
          if (!mounted) return;
          final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
            title: const Text('Go offline?'),
            content: const Text('You are online as a rider. You will go offline and receive no delivery offers.'),
            actions: [
              TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Stay a rider')),
              FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Go offline and switch')),
            ],
          ));
          if (yes != true) return;
          await DispatchServer.riderSetOnline(false, null, null);
        }
      } catch (e) {
        messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
        return;
      }
    }
    if (!mounted) return;
    setState(() { mode = next; tab = 0; });
    DispatchServer.activeMode = next;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_modeKey, next);
    } catch (_) { /* The choice still applies until the app is closed. */ }
    if (next == 'customer') loadDraft();
  }

  /// Top of Profile: the "Use the app as" switch, and (customers) "Apply to ride".
  /// The customer's rider application, if any (refreshed when Profile opens).
  Map<String, dynamic>? application;

  Future<void> loadApplication({bool announce = false}) async {
    if (!signedIn) return;
    try {
      final a = await DispatchServer.myApplication();
      if (!mounted) return;
      setState(() => application = a);
      if (!announce || a == null) return;
      // Tell the applicant once when SmileYobu has decided.
      final status = '${a['status']}';
      final prefs = await SharedPreferences.getInstance();
      final key = 'spectrum_application_seen_${auth.currentUser?.id}';
      if (prefs.getString(key) == status) return;
      await prefs.setString(key, status);
      final message = switch (status) {
        'approved' => 'Your rider application was approved! Open Profile to start as a rider.',
        'changes_requested' => 'SmileYobu asked for changes to your rider application. Open Profile to see them.',
        'rejected' => 'Your rider application was not accepted. Open Profile for details.',
        _ => null,
      };
      if (message != null) {
        TopNotice.show(spectrumNavigatorKey.currentState?.overlay, message: message,
          duration: const Duration(seconds: 10),
          onTap: () { if (mounted) setState(() => tab = 2); });
      }
    } catch (_) { /* Not installed yet or no connection. */ }
  }

  /// Approved: give the account its rider screens without signing out.
  Future<void> startAsRider() async {
    await loadRoles();
    if (!mounted) return;
    if (roles.contains('rider')) {
      await switchMode('rider');
    } else {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
        content: Text('Not ready yet. Please sign out and sign in again.')));
    }
  }

  Widget _applicationCard() {
    final a = application;
    final status = '${a?['status'] ?? ''}';
    final note = '${a?['review_note'] ?? ''}'.trim();
    void open() async {
      await Navigator.push(context, MaterialPageRoute(builder: (_) => const RiderApplicationPage()));
      loadApplication();
    }
    final (Color bg, Color fg, IconData icon, String title, String text) = switch (status) {
      'submitted' => (const Color(0xFFDCEBFF), const Color(0xFF1656A0), Icons.hourglass_top,
        'Rider application sent', 'SmileYobu is reviewing it. We will let you know.'),
      'changes_requested' => (const Color(0xFFFFF1B8), const Color(0xFF806000), Icons.edit_note,
        'Changes needed to your application', note.isEmpty ? 'Open it to see what to change.' : note),
      'approved' => (const Color(0xFFD9F3E3), const Color(0xFF187344), Icons.verified,
        'Approved – welcome to SmileYobu!', 'You can now use the app as a rider.'),
      'rejected' => (const Color(0xFFFFE1E1), const Color(0xFFB42318), Icons.cancel_outlined,
        'Application not accepted', note.isEmpty ? 'Thank you for your interest.' : note),
      'draft' => (const Color(0xFFEDEFF3), const Color(0xFF344054), Icons.description_outlined,
        'Finish your rider application', 'Saved but not sent yet.'),
      _ => (const Color(0xFFFFF1DC), const Color(0xFF7A4A00), Icons.two_wheeler,
        'Apply to ride with SmileYobu', 'Earn money delivering packages. Fill in the form and send your documents.'),
    };
    return Card(color: bg, child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InkWell(onTap: open, child: Row(children: [
          Icon(icon, color: fg),
          const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: fg)),
            Text(text, style: TextStyle(color: fg)),
          ])),
          Icon(Icons.chevron_right, color: fg),
        ])),
        if (status == 'approved') Padding(
          padding: const EdgeInsets.only(top: 8),
          child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF187344), foregroundColor: Colors.white),
            onPressed: startAsRider,
            icon: const Icon(Icons.two_wheeler),
            label: const Text('Start as a rider'),
          ),
        ),
      ],
    )));
  }

  Widget? get profileHeader {
    final switcher = modeSwitch;
    final apply = signedIn && activeMode == 'customer' && !roles.contains('rider') ? _applicationCard() : null;
    final permissions = signedIn ? PermissionsCard(rider: activeMode == 'rider') : null;
    if (switcher == null && apply == null && permissions == null) return null;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (switcher != null) switcher,
      if (permissions != null) permissions,
      if (activeMode == 'rider') const DocumentsCard(),
      if (activeMode == 'rider') const VehicleCard(),
      if (apply != null) apply,
    ]);
  }

  /// Shown at the top of Profile when the account has more than one way to use the app.
  Widget? get modeSwitch {
    final available = modes;
    if (!signedIn || available.length < 2) return null;
    const labels = {'customer': 'Customer', 'rider': 'Rider', 'dispatch': 'Dispatch', 'restaurant': 'Restaurant'};
    const icons = {'customer': Icons.inventory_2_outlined, 'rider': Icons.two_wheeler, 'dispatch': Icons.dashboard_outlined, 'restaurant': Icons.restaurant};
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const InfoHeading('Use the app as', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
          info: 'Your account has more than one role. Choose how you want to use SmileYobu now; '
              'the screens change to match. A rider goes offline before switching.'),
        const SizedBox(height: 8),
        SegmentedButton<String>(
          segments: [
            for (final m in available)
              ButtonSegment(value: m, label: Text(labels[m] ?? m), icon: Icon(icons[m] ?? Icons.person)),
          ],
          selected: {activeMode},
          showSelectedIcon: false,
          onSelectionChanged: (choice) => switchMode(choice.first),
        ),
      ],
    )));
  }

  List<Map<String, dynamic>> recent = const [];
  List<SavedPlace> places = const [];
  /// "Is this your home?" after a delivery.
  SavedPlace? askHome;

  /// Unfinished booking, saved places and recent deliveries for the home screen.
  Future<void> loadDraft() async {
    final value = await BookingDraft.load();
    final all = await LocalRequestService.recent();
    final saved = await SavedPlacesStore.load();
    final ask = await AskHome.find(all.where(DeliveryServer.isPersonal).toList(), saved);
    if (!mounted) return;
    setState(() {
      askHome = ask;
      draft = value;
      places = saved;
      recent = all.where(DeliveryServer.isPersonal)
          .where((r) => r['foodGmd'] == null && r['cancelled'] != true && r['pickupLat'] is num && r['dropLat'] is num)
          .where((r) => !TripRules.isFollower(r)).take(5).toList(); // a trip shows once
    });
  }

  static List<String> _list(Object? value) => value is List ? value.map((e) => '$e').toList() : const [];

  static String _area(String? label) {
    final parts = (label ?? '').split(',').map((p) => p.trim()).where((p) => p.isNotEmpty).toList();
    if (parts.isEmpty) return 'Unknown place';
    final road = RegExp(r'\b(street|road|highway|avenue|lane|drive|junction)\b', caseSensitive: false);
    return parts.length > 1 && road.hasMatch(parts.first) ? parts[1] : parts.first;
  }

  Map<String, dynamic> _placeJson(Object? lat, Object? lng,
      {String landmarks = '', List<String> phones = const [], String label = ''}) => {
    'method': locations[0], 'reference': lat is num && lng is num ? '$lat, $lng' : '', 'lat': lat, 'lng': lng,
    'settlement': '', 'settlementLabel': '', 'area': '', 'directions': landmarks, 'pointSettlement': null,
    'phones': phones.isEmpty ? [''] : phones, 'label': label,
  };

  /// Saved place as the pickup, in one tap.
  void sendFromPlace(SavedPlace place) => requestDelivery(draft: {
    'step': 0,
    'pickup': _placeJson(place.point.latitude, place.point.longitude,
      landmarks: place.landmarks, phones: [phoneController.text.trim()], label: place.placeName),
  });

  /// "Bring it to me": collected at a shop or from a person, brought to the customer
  /// (Home when it is known, or the place that was tapped).
  void bringToMe([SavedPlace? to]) {
    final place = to ?? HomeStart.named(places, 'Home');
    final own = phoneController.text.trim();
    requestDelivery(draft: {
      'bring': true, 'step': 0,
      'senderChoice': 'Someone else', 'recipientChoice': 'Myself',
      'pickup': Place().toJson(),
      'drop': place == null ? (Place()..phones[0] = own).toJson()
          : _placeJson(place.point.latitude, place.point.longitude, landmarks: place.landmarks, phones: [own], label: place.placeName),
    });
  }

  /// Repeat an earlier delivery: same places, people and parcel, ready to check.
  /// A trip comes back with all its drop-offs.
  Future<void> sendAgain(Map<String, dynamic> r) async {
    final others = !TripRules.isTrip(r) ? const <Map<String, dynamic>>[]
        : ((await LocalRequestService.recent()).where((x) => x['tripId'] == r['tripId'] && TripRules.isFollower(x)).toList()
          ..sort((a, b) => TripRules.stop(a).compareTo(TripRules.stop(b))));
    if (!mounted) return;
    // "Myself": the number in the profile now, not the one from last time.
    final own = phoneController.text.trim();
    List<String> phonesOf(String who) => own.isNotEmpty && r['${who}Choice'] == 'Myself' ? [own] : _list(r['${who}Phones']);
    requestDelivery(draft: {
    'extraDrops': [
      for (final x in others) {
        'name': '${x['recipientName'] ?? ''}',
        'place': _placeJson(x['dropLat'], x['dropLng'], landmarks: '${x['destinationLandmarks'] ?? ''}',
          phones: _list(x['recipientPhones']), label: '${x['destination'] ?? ''}'),
      },
    ],
    'step': 0,
    'bring': r['bring'] == true || r['goodsPayment'] != null,
    'pickup': _placeJson(r['pickupLat'], r['pickupLng'],
      landmarks: '${r['pickupLandmarks'] ?? ''}', phones: phonesOf('sender'), label: '${r['pickup'] ?? ''}'),
    'drop': _placeJson(r['dropLat'], r['dropLng'],
      landmarks: '${r['destinationLandmarks'] ?? ''}', phones: phonesOf('recipient'), label: '${r['destination'] ?? ''}'),
    // Same sender as last time ("Myself" or the other person's name).
    'senderChoice': '${r['senderChoice'] ?? 'Myself'}',
    'otherSenderName': '${r['senderChoice'] ?? 'Myself'}' == 'Myself' ? '' : '${r['senderName'] ?? ''}',
    'recipientChoice': '${r['recipientChoice'] ?? 'Someone else'}',
    'recipientName': '${r['recipientName'] ?? ''}',
    'category': '${r['parcelCategory'] ?? ''}',
    'description': '${r['parcelDescription'] ?? ''}',
    'size': '${r['size'] ?? ''}',
    'fragile': '${r['fragile'] ?? ''}',
    });
  }
  @override void dispose() {
    SavedPlacesStore.changes.removeListener(loadDraft);
    LocalRequestService.changes.removeListener(loadDraft);
    phoneController.dispose();
    super.dispose();
  }
  bool get signedIn => !widget.guest && auth.currentUser != null;

  bool profileComplete = false;
  bool setupOpen = false;

  Future<void> loadProfile() async {
    if (!signedIn) return;
    setState(() => profileLoading = true);
    try {
      final profile = await auth.loadProfileDetails();
      if (!mounted) return;
      setState(() {
        // "Customer" is only a placeholder from the database, never a real name.
        accountName = profile?.fullName;
        profileComplete = profile?.completed ?? false;
        if (phoneController.text.trim().isEmpty) phoneController.text = profile?.phone ?? '';
      });
    } catch (_) {
      // A failed lookup must not block the app; fall back to the sign-in account.
      if (mounted) setState(() => accountName = auth.metadataName());
    } finally {
      if (mounted) setState(() => profileLoading = false);
    }
    // First sign-in: the profile must be completed before using the app.
    if (mounted && signedIn && !profileComplete) {
      WidgetsBinding.instance.addPostFrameCallback((_) => openSetupWhenReady());
    }
  }

  /// Profile setup waits until "Set a new password" (if open) is finished.
  void openSetupWhenReady() {
    if (!mounted) return;
    if (passwordRecoveryActive.value) {
      void waitForRecovery() {
        if (passwordRecoveryActive.value) return;
        passwordRecoveryActive.removeListener(waitForRecovery);
        openSetupWhenReady();
      }
      passwordRecoveryActive.addListener(waitForRecovery);
      return;
    }
    openProfile(setup: true);
  }

  /// The Profile tab was already loaded behind "Complete your profile": a new number loads it again.
  int profileVersion = 0;

  Future<bool> openProfile({bool setup = false}) async {
    if (setupOpen) return false;
    setupOpen = setup;
    final result = await Navigator.push<({String name, String phone})>(context, MaterialPageRoute(
      builder: (_) => ProfilePage(setup: setup)));
    setupOpen = false;
    if (result == null || !mounted) return false;
    setState(() {
      accountName = result.name;
      profileVersion++;
      if (setup) profileComplete = true;
      if (result.phone.isNotEmpty) phoneController.text = result.phone;
    });
    loadDraft(); // A home address added in the profile appears as a shortcut.
    return true;
  }

  Future<void> requestDelivery({Map<String, dynamic>? draft}) async {
    if (signedIn && !profileComplete && !await openProfile(setup: true)) return;
    if (!mounted) return;
    await BookingDraft.clear(); // A new booking replaces any unfinished one.
    if (!mounted) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => Booking(
      registeredPhone: phoneController.text.trim(), accountHolderName: signedIn ? accountName : null, draft: draft)));
    loadDraft();
  }

  @override Widget build(BuildContext context) {
    final homeBar = AppBar(title: const SmileYobuWordmark(fontSize: 22), actions: [
      if (!dispatchOnly) const LanguageButton(small: true),
      if (signedIn) SupportChatButton(role: dispatchOnly ? SupportChat.spectrum : SupportChat.customer),
      const SpectrumAppearanceButton(),
      if (signedIn) IconButton(tooltip: tr('Sign out'), icon: const Icon(Icons.logout), onPressed: () async {
        final sure = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
          title: const Text('Sign out?'),
          content: Text(riderOnly
              ? 'Are you sure you want to sign out? You will go offline and receive no delivery offers.'
              : 'Are you sure you want to sign out of SmileYobu?'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Cancel')),
            FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Sign out')),
          ],
        ));
        if (sure != true) return;
        try { await auth.signOut(); if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst); }
        on AuthException catch (e) { if (context.mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message))); }
      }),
    ]);
    final homeBody = SingleChildScrollView(padding: const EdgeInsets.all(20), child: Center(child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 520), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const SpectrumBrand(size: 56),
          const SizedBox(width: 12),
          Expanded(child: Text(signedIn ? 'Hello${accountName == null ? '' : ', ${accountName!.split(' ').first}'}' : 'Welcome, guest',
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold))),
        ]),
        if (profileLoading) const LinearProgressIndicator(),
        if (signedIn && !profileComplete && !profileLoading) Padding(
          padding: const EdgeInsets.only(top: 10),
          child: Card(child: ListTile(
            leading: const Icon(Icons.person_add_alt_1_outlined),
            title: const Text('Complete your profile'),
            subtitle: const Text('Needed before your first delivery.'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => openProfile(setup: true),
          )),
        ),
        const UpdateNotice(),
        const ClosedNotice(),
        if (signedIn) const PermissionsCard(home: true),
        const SizedBox(height: 16),
        // One yellow card at a time: this question waits.
        if (askHome case final found?) ValueListenableBuilder<bool>(valueListenable: PermissionsCard.onHome,
          builder: (_, other, __) => other ? const SizedBox.shrink() : Padding(padding: const EdgeInsets.only(bottom: 12),
            child: AskHomeCard(key: ValueKey('ask-${found.point}'), found: found, places: places, onDone: loadDraft))),
        // The two things people want to do, as big as possible.
        if (FoodServer.show && signedIn) HomeChoice(onFood: () async {
          await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const FoodPage()));
          loadDraft();
        }, onPackages: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => PackagesPage(
          start: HomeStart(places: places, onSend: requestDelivery, onBring: bringToMe, onSendFrom: sendFromPlace, onBringTo: bringToMe)))))
        else HomeStart(places: places, onSend: requestDelivery, onBring: bringToMe, onSendFrom: sendFromPlace, onBringTo: bringToMe),
        const SizedBox(height: 16),
        if (draft != null) Card(child: ListTile(
          leading: const Icon(Icons.restore),
          title: const Text('Continue your unfinished booking'),
          subtitle: const Text('Pick up where you left off.'),
          onTap: () async {
            final saved = draft;
            await Navigator.push(context, MaterialPageRoute(builder: (_) => Booking(
              registeredPhone: phoneController.text.trim(), accountHolderName: signedIn ? accountName : null, draft: saved)));
            loadDraft();
          },
          trailing: IconButton(tooltip: tr('Discard'), icon: const Icon(Icons.close),
            onPressed: () async { await BookingDraft.clear(); loadDraft(); }),
        )),
        if (recent.isNotEmpty) ...[
          const SizedBox(height: 4),
          Text('Recent deliveries', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Card(child: Column(children: [
            for (var i = 0; i < recent.length; i++) ...[
              if (i > 0) const Divider(height: 1),
              ListTile(
                leading: const Icon(Icons.history),
                visualDensity: const VisualDensity(vertical: -1), horizontalTitleGap: 10, contentPadding: const EdgeInsets.only(left: 14, right: 4),
                titleTextStyle: Theme.of(context).textTheme.bodyLarge?.copyWith(fontSize: 15),
                title: Text('To ${recent[i]['recipientName'] ?? 'receiver'}'
                    '${TripRules.isTrip(recent[i]) ? ' + ${TripRules.count(recent[i]) - 1} more' : ''}', maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: Text('${_area('${recent[i]['pickup']}')} → ${_area('${recent[i]['destination']}')}',
                  maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: TextButton(onPressed: () => sendAgain(recent[i]), child: const Text('Send again')),
              ),
            ],
          ])),
          const SizedBox(height: 12),
        ],
      ]),
    )));
    final staff = riderOnly || dispatchOnly || restaurantOnly;
    // Riders and Dispatch: a short welcome at the top of their first tab.
    final greeting = Row(children: [
      if (riderOnly) const MyRiderFace(size: 52) else const SpectrumBrand(size: 40),
      const SizedBox(width: 10),
      Expanded(child: Text('Hello${accountName == null ? '' : ', ${accountName!.split(' ').first}'}',
        style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold), overflow: TextOverflow.ellipsis)),
    ]);
    // Home · My deliveries · Profile, always one tap away at the bottom.
    // Riders and Dispatch: their own Home and Profile only.
    final profile = ProfilePage(key: ValueKey('profile-$profileVersion'), embedded: true, header: profileHeader, onSaved: (name, phone) => setState(() {
      accountName = name;
      if (phone.isNotEmpty) phoneController.text = phone;
    }));
    final pages = <Widget>[
      if (signedIn && !rolesLoaded) const Center(child: CircularProgressIndicator())
      else if (riderOnly) OnlineRiderPage(embedded: true, header: greeting)
      else if (dispatchOnly) DispatchOverviewTab(header: greeting)
      else if (restaurantOnly) RestaurantPage(header: greeting)
      else homeBody,
      if (!staff) const MyDeliveriesPage(embedded: true),
      // Rider: Home · Deliveries · Earnings · Statistics · Profile.
      if (riderOnly) ...const [RiderDeliveriesTab(), RiderEarningsTab(), RiderStatsTab()],
      // Dispatch: Overview · Bookings · Riders · Profile.
      if (dispatchOnly) ...const [DispatchBookingsTab(), DispatchPeopleTab(), DispatchMoneyTab()],
      if (signedIn) profile,
    ];
    final current = tab.clamp(0, pages.length - 1);
    return Scaffold(
      // Rider tabs share the top bar; Profile and My deliveries have their own.
      appBar: current == 0 || (staff && current < pages.length - 1) ? homeBar : null,
      body: IndexedStack(index: current, children: pages),
      bottomNavigationBar: NavigationBar(
        selectedIndex: current,
        onDestinationSelected: (i) {
          setState(() => tab = i);
          if (i == 0) loadDraft(); // Refresh shortcuts and recent deliveries.
          loadApplication(); // Profile shows the rider application status.
        },
        destinations: [
          dispatchOnly
              ? const NavigationDestination(icon: Icon(Icons.dashboard_outlined), selectedIcon: Icon(Icons.dashboard),
                  label: 'Overview')
              : const NavigationDestination(icon: Icon(Icons.home_outlined), selectedIcon: Icon(Icons.home), label: 'Home'),
          if (!staff) const NavigationDestination(icon: Icon(Icons.local_shipping_outlined), selectedIcon: Icon(Icons.local_shipping),
            label: 'My deliveries'),
          if (dispatchOnly) ...const [
            NavigationDestination(icon: Icon(Icons.inbox_outlined), selectedIcon: Icon(Icons.inbox), label: 'Bookings'),
            NavigationDestination(icon: Icon(Icons.two_wheeler), selectedIcon: Icon(Icons.two_wheeler),
              label: 'Riders'),
            NavigationDestination(icon: Icon(Icons.payments_outlined), selectedIcon: Icon(Icons.payments),
              label: 'Money'),
          ],
          if (riderOnly) ...const [
            NavigationDestination(icon: Icon(Icons.local_shipping_outlined), selectedIcon: Icon(Icons.local_shipping),
              label: 'Deliveries'),
            NavigationDestination(icon: Icon(Icons.account_balance_wallet_outlined),
              selectedIcon: Icon(Icons.account_balance_wallet), label: 'Earnings'),
            NavigationDestination(icon: Icon(Icons.bar_chart_outlined), selectedIcon: Icon(Icons.bar_chart),
              label: 'Statistics'),
          ],
          if (signedIn) const NavigationDestination(icon: Icon(Icons.person_outline), selectedIcon: Icon(Icons.person),
            label: 'Profile'),
        ],
      ),
    );
  }
}

/// A name is accepted when it contains at least one alphabetic letter.
class SpectrumNameGuide {
  static final _letter = RegExp(r'[A-Za-zÀ-ÖØ-öø-ÿ]');
  static bool valid(String input) => _letter.hasMatch(input.trim());
}
/// Formatting separators are removed before saving; a single leading + is retained.
/// Unusual numbers are confirmed, never silently rejected.
class SpectrumPhoneGuide {
  static String normalize(String input) => PhoneRule.tidy(input);
  static bool looksExpected(String input) => PhoneRule.valid(input);
  static bool unusual(String input) =>
      input.trim().isNotEmpty && !looksExpected(input);
}

class Place {
  String? method;
  String reference = '', settlement = '', settlementLabel = '', area = '', directions = '';
  /// Address shown with a map pin (e.g. from "Send again"); cleared when the pin changes.
  String label = '';
  LatLng? point;
  String? pointSettlement; // Name to which an optional map pin belongs.
  final List<String> phones = [''];

  Map<String, dynamic> toJson() => {
    'method': method, 'reference': reference, 'settlement': settlement, 'settlementLabel': settlementLabel,
    'area': area, 'directions': directions, 'lat': point?.latitude, 'lng': point?.longitude,
    'pointSettlement': pointSettlement, 'phones': phones, 'label': label,
  };

  void restore(Object? json) {
    if (json is! Map) return;
    method = json['method'] as String?;
    reference = '${json['reference'] ?? ''}';
    settlement = '${json['settlement'] ?? ''}';
    settlementLabel = '${json['settlementLabel'] ?? ''}';
    area = '${json['area'] ?? ''}';
    directions = '${json['directions'] ?? ''}';
    final lat = json['lat'], lng = json['lng'];
    point = lat is num && lng is num ? LatLng(lat.toDouble(), lng.toDouble()) : null;
    pointSettlement = json['pointSettlement'] as String?;
    label = '${json['label'] ?? ''}';
    final saved = json['phones'];
    if (saved is List && saved.isNotEmpty) {
      phones
        ..clear()
        ..addAll(saved.map((e) => '$e'));
    }
  }
}

class SelectedMapPreview extends StatelessWidget {
  const SelectedMapPreview({super.key, required this.point, required this.onTap, required this.label});
  final LatLng point;
  final VoidCallback onTap;
  final String label;
  @override Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    Text(label, style: const TextStyle(fontWeight: FontWeight.bold)),
    const SizedBox(height: 8),
    InkWell(onTap: onTap, child: ClipRRect(borderRadius: BorderRadius.circular(12), child: SizedBox(height: 180,
      child: Stack(children: [IgnorePointer(child: SyMap(key: ValueKey('${point.latitude},${point.longitude}'),
        center: point, zoom: 16, interactive: false,
        markers: [SyMarker(point, Icons.location_pin, Colors.red)])), Positioned(bottom: 8, left: 8, child: Chip(avatar: const Icon(Icons.edit_location_alt_outlined), label: Text(label))),
      ])))),
    const SizedBox(height: 6),
    FutureBuilder<String?>(
      future: ReverseGeocodingService.describe(point),
      builder: (context, snapshot) => Text(
        snapshot.data ?? (snapshot.connectionState == ConnectionState.done ? 'Place name unavailable' : 'Finding the place name…'),
        style: const TextStyle(fontWeight: FontWeight.w600)),
    ),
    Text('${point.latitude.toStringAsFixed(6)}, ${point.longitude.toStringAsFixed(6)}', style: Theme.of(context).textTheme.bodySmall),
  ]);
}

/// Shared visual hierarchy for customer summaries and rider assignments.
/// Values are provided by the caller; this widget never invents a quotation.
class DeliveryDetailsCard extends StatelessWidget {
  const DeliveryDetailsCard({super.key, required this.pickup, required this.destination,
    required this.parcel, required this.distance, required this.fee, required this.note,
    this.pickupPoint, this.destinationPoint});
  final String pickup, destination, parcel, distance, fee, note;
  final LatLng? pickupPoint, destinationPoint;

  @override
  Widget build(BuildContext context) {
    Widget detail(String label, String value) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 6),
        Text(value.isEmpty ? 'Not provided' : value, style: Theme.of(context).textTheme.titleMedium),
      ]),
    );
    Widget placeDetail(String label, String value, LatLng? point) => Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(label, style: Theme.of(context).textTheme.labelLarge?.copyWith(color: Theme.of(context).colorScheme.onSurfaceVariant)),
        const SizedBox(height: 6),
        // The name that was chosen comes first; a pin without a name shows what is nearby.
        if (point == null || RegExp(r'\p{L}', unicode: true).hasMatch(value))
          Text(value.isEmpty ? 'Not provided' : value, style: Theme.of(context).textTheme.titleMedium)
        else ...[
          FutureBuilder<String?>(
            future: ReverseGeocodingService.describe(point),
            builder: (context, snapshot) => Text(
              snapshot.connectionState != ConnectionState.done
                ? 'Identifying nearby location…'
                : (snapshot.data?.isNotEmpty == true ? snapshot.data! : 'Location name unavailable'),
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ]),
    );
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        placeDetail('PICKUP', pickup, pickupPoint),
        placeDetail('DESTINATION', destination, destinationPoint),
        detail('PACKAGE', parcel),
        const Divider(height: 28),
        Text('Estimated road distance', style: Theme.of(context).textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(distance, style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 18),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: Row(children: [
            Flexible(child: Text('Estimated delivery cost', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold))),
            if (note.trim().isNotEmpty) InfoButton(note, title: 'About this estimate'),
          ])),
          const SizedBox(width: 10),
          Text(fee, textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        ]),
      ],
    )));
  }
}

class PlaceForm extends StatefulWidget {
  final Place place;
  final String title;
  final bool isPickup;
  const PlaceForm({super.key, required this.place, required this.title, required this.isPickup, this.onChanged});
  /// Called whenever the location changes (used to clear old error messages).
  final VoidCallback? onChanged;
  @override State<PlaceForm> createState() => _PlaceFormState();
}

class _PlaceFormState extends State<PlaceForm> {
  bool other = false;
  late final Future<List<SettlementRecord>> settlementRecords;
  late final TextEditingController settlementController;
  late final TextEditingController referenceController;
  late final TextEditingController areaController;
  late final TextEditingController directionsController;
  final List<TextEditingController> phoneControllers = [];
  Timer? coverageDebounce;
  int coverageRequest = 0;
  String coverageMessage = '';
  bool coverageChecking = false;
  LatLng? selectedPoint() {
    final p = widget.place;
    if (p.point != null && (p.method != locations[3] || p.pointSettlement == p.settlement.trim())) return p.point;
    if (p.method == locations[2] && LocationValidators.validCoordinates(p.reference)) {
      final values = p.reference.split(',');
      return LatLng(double.parse(values[0].trim()), double.parse(values[1].trim()));
    }
    if (p.method == locations[1]) return PlusCodeDecoder.decode(p.reference);
    return null;
  }
  void checkCoverage() {
    widget.onChanged?.call();
    coverageDebounce?.cancel();
    final token = ++coverageRequest;
    setState(() { coverageChecking = false; coverageMessage = ''; });
    final p = widget.place;
    if (p.method == null) return;
    coverageDebounce = Timer(const Duration(milliseconds: 450), () async {
      LatLng? point = selectedPoint();
      if (point == null && p.method == locations[3] && p.settlement.trim().isNotEmpty) {
        try { point = await SettlementService.approximateCentre(p.settlement.trim()); }
        catch (_) { /* A manually confirmed pin is required. */ }
      }
      if (!mounted || token != coverageRequest) return;
      if (point == null) {
        if (p.method == locations[3] && p.settlement.trim().isNotEmpty) {
          setState(() => coverageMessage = 'Please choose a place from the list, or set the pin on the map.');
        }
        return;
      }
      setState(() => coverageChecking = true);
      final result = await CoverageService.check(point);
      if (!mounted || token != coverageRequest) return;
      setState(() {
        coverageChecking = false;
        coverageMessage = switch (result) {
          CoverageStatus.inside => '',
          CoverageStatus.outside => 'We do not deliver to this location. We currently deliver only within Banjul, Kanifing Municipality and West Coast Region (excluding Foni). Please select another location.',
          CoverageStatus.unverified => 'We cannot verify delivery coverage for this location right now (no connection to the map service).',
        };
      });
    });
  }

  @override void initState() {
    super.initState();
    settlementRecords = SettlementService.all();
    final p = widget.place;
    settlementController = TextEditingController(text: p.settlement);
    referenceController = TextEditingController(text: p.reference);
    areaController = TextEditingController(text: p.area);
    directionsController = TextEditingController(text: p.directions);
    // Keep the UI and the persisted phone list aligned even for restored drafts.
    if (p.phones.isEmpty) p.phones.add('');
    for (final phone in p.phones) {
      phoneControllers.add(TextEditingController(text: phone));
    }
  }
  /// A number chosen from the contacts (ContactButton) also has to appear in the boxes.
  @override void didUpdateWidget(PlaceForm oldWidget) {
    super.didUpdateWidget(oldWidget);
    final phones = widget.place.phones;
    if (phones.isEmpty) phones.add('');
    var same = phones.length == phoneControllers.length;
    for (var i = 0; same && i < phones.length; i++) {
      same = SpectrumPhoneGuide.normalize(phoneControllers[i].text) == SpectrumPhoneGuide.normalize(phones[i]);
    }
    if (same) return;
    final old = [...phoneControllers];
    phoneControllers
      ..clear()
      ..addAll([for (final phone in phones) TextEditingController(text: phone)]);
    WidgetsBinding.instance.addPostFrameCallback((_) { for (final c in old) { c.dispose(); } });
  }
  @override void dispose() {
    // Not offered again as the drop-off.
    if (widget.isPickup) { try { RecentPlace.pickup = selectedPoint(); } catch (_) { RecentPlace.pickup = null; } }
    coverageDebounce?.cancel();
    settlementController.dispose(); referenceController.dispose();
    areaController.dispose(); directionsController.dispose();
    for (final c in phoneControllers) { c.dispose(); }
    super.dispose();
  }
  bool locating = false;
  String? locateMessage;
  bool showLandmarks = false;
  late final Future<List<SavedPlace>> savedPlaces =
      DeliveryServer.deskOpen ? Future.value(const <SavedPlace>[]) : SavedPlacesStore.load();
  late final Future<List<RecentPlace>> recentPlaces = RecentPlace.load();

  bool allRecent = false;
  final Set<String> removedPlaces = {};

  /// Press and hold: this place is no longer offered (until it is used again).
  Future<void> removeRecentPlace(RecentPlace place) async {
    final ok = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: const Text('Remove this place from the list?'),
      content: Text(place.label),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Keep it')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Remove')),
      ]));
    if (ok != true) return;
    await place.hide();
    if (mounted) setState(() => removedPlaces.add(place.key));
  }

  /// A place used before: the same pin, address and landmarks.
  void useRecentPlace(RecentPlace place) {
    final p = widget.place;
    setState(() {
      _resetLocation(locations[0]);
      p.point = place.point;
      p.reference = '${place.point.latitude}, ${place.point.longitude}';
      p.label = place.label;
      if (place.landmarks.isNotEmpty) {
        p.directions = place.landmarks;
        directionsController.text = place.landmarks;
      }
      locateMessage = null;
    });
    checkCoverage();
  }

  void useSavedPlace(SavedPlace place) {
    final p = widget.place;
    setState(() {
      _resetLocation(locations[0]);
      p.point = place.point;
      p.reference = '${place.point.latitude}, ${place.point.longitude}';
      if (place.landmarks.isNotEmpty) {
        p.directions = place.landmarks;
        directionsController.text = place.landmarks;
      }
      locateMessage = 'Using your saved place "${place.label}".';
    });
    checkCoverage();
  }

  static IconData methodIcon(String? method) {
    if (method == locations[1]) return Icons.tag;
    if (method == locations[2]) return Icons.gps_fixed;
    if (method == locations[3]) return Icons.search;
    return Icons.place_outlined;
  }

  static String methodLabel(String? method) {
    if (method == locations[1]) return 'Google Plus Code';
    if (method == locations[2]) return 'GPS coordinates';
    if (method == locations[3]) return 'Town, village or area';
    return 'Map pin';
  }

  void _resetLocation(String? method) {
    final p = widget.place;
    p.method = method; p.point = null; p.pointSettlement = null; p.reference = ''; p.label = '';
    p.settlement = ''; p.settlementLabel = '';
    referenceController.clear(); settlementController.clear();
    locating = false; locateMessage = null; other = false;
  }

  /// "Change": back to the single location box.
  void changeMethod() {
    setState(() => _resetLocation(null));
    checkCoverage();
  }

  /// The single box recognises GPS coordinates and Plus Codes; anything else
  /// is a search for a town, village or area.
  void smartBoxChanged(String value) {
    final text = value.trim();
    if (LocationValidators.validCoordinates(text) ||
        (text.contains('+') && LocationValidators.validPlusCode(text))) {
      final method = LocationValidators.validCoordinates(text) ? locations[2] : locations[1];
      setState(() {
        _resetLocation(method);
        p.reference = text;
        referenceController.text = text;
      });
      checkCoverage();
      return;
    }
    setState(() {
      p.method = text.isEmpty ? null : locations[3];
      p.settlement = value;
      p.settlementLabel = '';
      p.point = null;
      p.pointSettlement = null;
    });
    checkCoverage();
  }

  Place get p => widget.place;

  Future<void> chooseMethod(String method, {bool openMap = false}) async {
    final p = widget.place;
    setState(() => _resetLocation(method));
    checkCoverage();
    if (!openMap) return;
    final point = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(auto: widget.isPickup)));
    if (!mounted || p.method != locations[0] || point == null) return;
    setState(() { p.point = point; p.reference = '${point.latitude}, ${point.longitude}'; });
    checkCoverage();
  }

  /// The map for a place with a name. A pin far away from the known place is asked about,
  /// so that "Madiana" is never booked with a pin in Banjul.
  Future<void> pinFor(String name, LatLng? known) async {
    var start = known;
    while (true) {
      final point = await Navigator.push<LatLng>(context,
        MaterialPageRoute(builder: (_) => MapPicker(initial: start, place: name)));
      if (!mounted || point == null || p.settlement.trim() != name) return;
      final metres = known == null ? 0.0 : const Distance()(known, point);
      if (metres > 5000) {
        final right = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
          title: const Text('Is the pin right?'),
          content: Text('The pin is about ${(metres / 1000).round()} km away from $name.'),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes, it is right')),
            FilledButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Change the pin')),
          ]));
        if (!mounted || p.settlement.trim() != name) return;
        if (right != true) { start = point; continue; }
      }
      setState(() { p.point = point; p.pointSettlement = name; });
      checkCoverage();
      return;
    }
  }

  Future<void> useCurrentLocation() async {
    final p = widget.place;
    setState(() {
      _resetLocation(locations[0]);
      locating = true;
      locateMessage = 'Finding your current location…';
    });
    try {
      final point = await CurrentLocation.get();
      if (!mounted || p.method != locations[0]) return;
      setState(() {
        p.point = point;
        p.reference = '${point.latitude}, ${point.longitude}';
        locateMessage = null;
      });
      checkCoverage();
    } catch (e) {
      if (mounted) setState(() => locateMessage = '${e is StateError ? e.message : 'Could not find your location.'} You can open the map and place the pin instead.');
    } finally {
      if (mounted) setState(() => locating = false);
    }
  }

  Widget field(String title, TextEditingController controller, void Function(String) changed,
      {String? hint, TextInputType? keyboardType, int maxLines = 1}) =>
    TextField(controller: controller, keyboardType: keyboardType, maxLines: maxLines,
      decoration: InputDecoration(labelText: title, hintText: hint, border: const OutlineInputBorder()),
      onChanged: changed);

  @override Widget build(BuildContext context) {
    final p = widget.place;
    final isSettlement = p.method == locations[3];
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(widget.title, style: Theme.of(context).textTheme.titleLarge),
      const SizedBox(height: 8),
      // ONE box: type a town or area, or paste a Plus Code or GPS coordinates.
      // Current location and the map are offered right underneath.
      if (p.method == null || isSettlement) ...[
        if (p.method == null)
          FutureBuilder<List<SavedPlace>>(
          future: savedPlaces,
          builder: (context, snapshot) {
            final places = snapshot.data ?? const <SavedPlace>[];
            if (places.isEmpty) return const SizedBox.shrink();
            return Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text('Your saved places', style: Theme.of(context).textTheme.labelLarge),
                const SizedBox(height: 6),
                Wrap(spacing: 8, runSpacing: 6, children: [
                  for (final place in places) ActionChip(
                    avatar: Icon(savedPlaceIcon(place.label), size: 18),
                    label: Text(place.label),
                    onPressed: () => useSavedPlace(place),
                  ),
                ]),
              ]),
            );
          },
        ),
        if (!other) LiveSettlementPicker(
          key: ValueKey('smart-box-${widget.isPickup}'),
          initial: p.settlement,
          label: widget.isPickup ? 'Pickup location *' : 'Drop-off location *',
          hint: 'Shop, restaurant, town, Plus Code or GPS',
          onSelected: (r) { setState(() {
            p.method = locations[3];
            p.settlement = r.name;
            p.settlementLabel = r.label;
            p.point = (r.name.trim().toLowerCase() == 'banjul' &&
                r.label.toLowerCase().contains('banjul'))
                ? const LatLng(13.4549, -16.5790) : r.point;
            p.pointSettlement = p.point == null ? null : r.name;
            settlementController.text = r.name;
          }); checkCoverage(); },
          onChanged: smartBoxChanged,
        ),
        if (p.method == null) ...[
          const SizedBox(height: 4),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.my_location, color: Theme.of(context).colorScheme.primary),
            title: const Text('Use my current location'),
            subtitle: Text(widget.isPickup ? 'If you are at the pickup place now' : 'If you are at the drop-off place now'),
            onTap: useCurrentLocation,
          ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(Icons.map_outlined, color: Theme.of(context).colorScheme.primary),
            title: const Text('Choose on the map'),
            onTap: () => chooseMethod(locations[0], openMap: true),
          ),
          // Places used before, most often used first.
          FutureBuilder<List<RecentPlace>>(
            future: recentPlaces,
            builder: (context, snapshot) {
              // Not the pickup again under the drop-off.
              final pickupKey = widget.isPickup || RecentPlace.pickup == null ? null : RecentPlace.keyOf(RecentPlace.pickup!);
              final list = [for (final x in snapshot.data ?? const <RecentPlace>[])
                if (!removedPlaces.contains(x.key) && x.key != pickupKey) x];
              if (list.isEmpty) return const SizedBox.shrink();
              return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const Divider(height: 16),
                InfoHeading('Recent places', style: Theme.of(context).textTheme.labelLarge,
                  info: 'Press and hold a place to remove it from this list.'),
                for (final place in list.take(allRecent ? 8 : 3)) ListTile(
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  visualDensity: VisualDensity.compact,
                  leading: const Icon(Icons.history, size: 20),
                  title: Text(place.label, maxLines: 1, overflow: TextOverflow.ellipsis),
                  onTap: () => useRecentPlace(place),
                  onLongPress: () => removeRecentPlace(place),
                ),
                if (!allRecent && list.length > 3) TextButton(
                  onPressed: () => setState(() => allRecent = true), child: const Text('Show more')),
              ]);
            },
          ),
        ],
      ] else Container(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outline),
          borderRadius: BorderRadius.circular(8),
        ),
        child: Row(children: [
          Icon(methodIcon(p.method), color: Theme.of(context).colorScheme.primary),
          const SizedBox(width: 10),
          Expanded(child: Text(p.label.isNotEmpty ? p.label : methodLabel(p.method),
            style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 2, overflow: TextOverflow.ellipsis)),
          TextButton(onPressed: changeMethod, child: const Text('Change')),
        ]),
      ),
      const SizedBox(height: 12),
      if (p.method == locations[0]) ...[
        if (locating) const LinearProgressIndicator(),
        if (locateMessage != null) Padding(padding: const EdgeInsets.only(bottom: 8), child: Text(locateMessage!)),
        if (p.point == null && !locating) OutlinedButton.icon(icon: const Icon(Icons.map_outlined),
          label: const Text('Open map'), onPressed: () async {
            final point = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(auto: widget.isPickup)));
            if (!mounted || point == null) return;
            setState(() { p.point = point; p.reference = '${point.latitude}, ${point.longitude}'; p.label = ''; locateMessage = null; }); checkCoverage();
          }),
        if (p.point != null) SelectedMapPreview(point: p.point!, label: 'Adjust pin', onTap: () async {
          final point = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(initial: p.point)));
          if (!mounted || point == null) return;
          setState(() { p.point = point; p.reference = '${point.latitude}, ${point.longitude}'; p.label = ''; }); checkCoverage();
        }),
      ] else if (p.method == locations[1]) ...[
        field('Google Plus Code *', referenceController,
          (v) { setState(() { p.reference = v; p.point = null; }); checkCoverage(); }, hint: 'e.g. 98GW+HWM'),
        if (p.reference.trim().isNotEmpty && !LocationValidators.validPlusCode(p.reference))
          const Text('This Plus Code is not right. Please check it.', style: TextStyle(color: Colors.red)),
        // The place is found by itself: the customer only looks whether the pin is right.
        if (selectedPoint() case final found?) ...[
          const SizedBox(height: 8),
          SelectedMapPreview(point: found, label: 'Adjust pin', onTap: () async {
            final point = await Navigator.push<LatLng>(context, MaterialPageRoute(builder: (_) => MapPicker(initial: found)));
            if (!mounted || point == null) return;
            setState(() => p.point = point); checkCoverage();
          }),
        ],
      ] else if (p.method == locations[2]) ...[
        field('Enter or paste GPS coordinates *', referenceController,
          (v) { setState(() => p.reference = v); checkCoverage(); },
          hint: 'Latitude, longitude (e.g. 13.4549, -16.5790)'),
        if (p.reference.trim().isNotEmpty && !LocationValidators.validCoordinates(p.reference))
          const Text('Invalid GPS coordinates. Use latitude, longitude; latitude -90 to 90, longitude -180 to 180.',
            style: TextStyle(color: Colors.red)),
      ] else if (isSettlement) ...[
        TextButton(
          onPressed: () { setState(() {
            other = !other; p.settlement = ''; p.settlementLabel = ''; p.point = null; p.pointSettlement = null; settlementController.clear();
          }); checkCoverage(); },
          child: Text(other ? 'Back to the search' : 'Can’t find it? Type the name and pin it on the map'),
        ),
        if (other) field('Name of the place *', settlementController,
          (v) { p.settlement = v; p.settlementLabel = ''; p.point = null; p.pointSettlement = null; checkCoverage(); }, hint: 'e.g. the name of the place or area'),
        const SizedBox(height: 8),
        if (p.point == null || p.pointSettlement != p.settlement.trim()) OutlinedButton(
          onPressed: locating ? null : () async {
            final name = p.settlement.trim();
            if (name.isEmpty) {
              ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Select a settlement first.')));
              return;
            }
            setState(() => locating = true);
            LatLng? centre;
            try {
              centre = await SettlementService.approximateCentre(name);
            } catch (_) {
              centre = await LiveSettlementService.exactMatch(name);
            }
            if (!mounted) return;
            setState(() => locating = false);
            await pinFor(name, centre);
          },
          child: Text(locating ? 'Searching…' : 'Set the pin on the map'),
        ),
        if (p.point != null && p.pointSettlement == p.settlement.trim()) SelectedMapPreview(
          point: p.point!, label: 'Edit selected location', onTap: () => pinFor(p.settlement.trim(), p.point)),
      ],
      // Area / neighbourhood: no separate button any more – customers write it in "Note for the rider".
      // (An area saved in an older draft is still kept and shown.)
      if (p.method == locations[3] && p.area.trim().isNotEmpty) ...[
        const SizedBox(height: 6),
        field('Area / Neighbourhood (optional)', areaController, (v) => p.area = v, hint: 'e.g. Kaw Junction, Westfield'),
      ],
      if (coverageChecking) const Padding(padding: EdgeInsets.only(top: 10), child: Text('Checking delivery coverage…')),
      if (coverageMessage.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10),
        child: Text(coverageMessage, style: const TextStyle(color: Colors.red, fontWeight: FontWeight.w600))),
      if (coverageMessage.startsWith('We cannot verify')) Align(alignment: Alignment.centerLeft,
        child: TextButton.icon(onPressed: checkCoverage, icon: const Icon(Icons.refresh), label: const Text('Check again'))),
      if (p.method != null) ...[
        const SizedBox(height: 12),
        InfoHeading(widget.isPickup ? 'Pickup contact telephone number(s) *' : 'Receiver telephone number(s) *',
          info: widget.isPickup
            ? 'Your registered number is filled in if you provided one. You may change it or add more numbers.'
            : 'Enter the receiver’s number. You may add more numbers. At least one valid number is required.'),
        for (int i = 0; i < phoneControllers.length; i++) ...[
          const SizedBox(height: 8),
          Row(children: [
            Expanded(child: PhoneBox(
              controller: phoneControllers[i], label: 'Telephone number ${i + 1}',
              onChanged: (v) => setState(() => p.phones[i] = v),
            )),
            if (phoneControllers.length > 1) IconButton(
              tooltip: tr('Remove number'),
              icon: const Icon(Icons.remove_circle_outline),
              onPressed: () => setState(() {
                phoneControllers.removeAt(i).dispose();
                p.phones.removeAt(i);
              }),
            ),
          ]),
        ],
        // Optional extras in one small row instead of two big links.
        const SizedBox(height: 6),
        Wrap(spacing: 8, runSpacing: 4, children: [
          ActionChip(
            avatar: const Icon(Icons.add, size: 18),
            label: const Text('Another number'),
            onPressed: () => setState(() {
              p.phones.add(''); phoneControllers.add(TextEditingController());
            }),
          ),
          if (!(showLandmarks || p.directions.trim().isNotEmpty)) ActionChip(
            avatar: const Icon(Icons.edit_note, size: 18),
            label: const Text('Note for the rider'),
            onPressed: () => setState(() => showLandmarks = true),
          ),
        ]),
        // One optional note for the rider: a landmark, the gate colour, "call when you arrive"…
        if (showLandmarks || p.directions.trim().isNotEmpty) ...[
          const SizedBox(height: 10),
          TextField(controller: directionsController, minLines: 1, maxLines: 3,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Note for the rider (optional)',
              hintText: 'e.g. area or neighbourhood, blue gate opposite the pharmacy, call when you arrive', border: OutlineInputBorder()),
            onChanged: (v) => p.directions = v),
        ],
      ],
    ]);
  }
}

class Booking extends StatefulWidget {
  final String registeredPhone;
  final String? accountHolderName; // Account name from authenticated profile, if available.
  const Booking({super.key, this.registeredPhone = '', this.accountHolderName, this.draft, this.desk = false});
  /// Dispatch books for a person who wrote or spoke to us on WhatsApp: cash only, no draft.
  final bool desk;
  /// An unfinished booking to continue (see BookingDraft).
  final Map<String, dynamic>? draft;
  @override State<Booking> createState() => _BookingState();
}
class _BookingState extends State<Booking> {
  final pickup = Place(), drop = Place();
  int step = 0;
  String category = '', description = '', size = '', fragile = '', paymentTiming = '', paymentMethod = '', error = '';
  /// The customer's usual way to pay (Profile), chosen first. Cash still asks who pays the rider.
  String? usualPayment;
  /// "Request a rider": shown as soon as a way to pay is chosen.
  final requestButton = GlobalKey();
  /// Dispatch books: how the customer contacted us.
  String channel = 'whatsapp';
  /// The price was told and accepted.
  bool priceAgreed = false;
  /// "Bring it to me": collected at a shop or from a person, for the customer himself.
  bool bring = false;
  /// Who pays the shop: '', 'paid', 'send_first' or 'pay_back' (see Goods).
  String goodsChoice = '';
  final goodsAmount = TextEditingController();
  Goods? get goods {
    final amount = Goods.read(goodsAmount.text);
    return !bring || !signedIn || isTrip || goodsChoice.isEmpty || goodsChoice == 'paid' || amount == null ? null : Goods(goodsChoice, amount);
  }
  Future<void> clearDraft() async { if (!widget.desk) await BookingDraft.clear(); }
  static String firstPhone(Place p) {
    final all = phonesOf(p);
    return all.isEmpty ? '' : all.first;
  }
  void applyUsualPayment() {
    priceAgreed = false;
    if (widget.desk) {
      paymentMethod = 'Cash';
      paymentTiming = isTrip ? 'Pay at pickup' : '';
      return;
    }
    paymentMethod = usualPayment ?? '';
    paymentTiming = paymentMethod.isEmpty ? '' : paymentMethod != 'Cash' ? 'Pay now' : isTrip ? 'Pay at pickup' : bring ? 'Pay at delivery' : '';
  }
  /// Drop-offs 2 and 3 (drop-off 1 is [drop]).
  final List<ExtraDrop> extraDrops = [];
  bool get isTrip => extraDrops.isNotEmpty;
  /// Best order, distances and price of a trip (null for one drop-off).
  TripPlan? trip;
  /// The same booking sent again keeps its number, so it is never booked twice.
  String tripId = '', tripSent = '';
  bool noProhibitedItems = false;
  String? parcelPhotoPath;

  bool provisional = false;
  String senderChoice = 'Myself', recipientChoice = 'Someone else';
  final otherSenderNameController = TextEditingController();
  final recipientNameController = TextEditingController();
  bool get signedIn => widget.accountHolderName != null;
  String get senderName => signedIn && senderChoice == 'Myself'
      ? widget.accountHolderName!.trim() : EnglishName.of(otherSenderNameController);
  String get recipientName => signedIn && recipientChoice == 'Myself'
      ? widget.accountHolderName!.trim() : EnglishName.of(recipientNameController);
  final descriptionController = TextEditingController();
  RoadQuote? quote;
  LatLng? quoteFrom, quoteTo; // Resolved points used for the quote and for rider dispatch.
  /// Null = collect now; otherwise the scheduled pickup time.
  DateTime? scheduledAt;

  static String formatWhen(DateTime t) {
    const days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    String two(int n) => n.toString().padLeft(2, '0');
    return '${days[t.weekday - 1]} ${t.day} ${months[t.month - 1]}, ${two(t.hour)}:${two(t.minute)}';
  }

  Future<void> pickScheduleTime() async {
    final now = DateTime.now();
    var first = now.add(DispatchService.scheduleMinimumAhead);
    // Closed then: begin with the opening time.
    if (!ServiceHours.now.value.isOpen(first)) first = ServiceHours.now.value.nextOpen(first).toLocal();
    final date = await showDatePicker(context: context,
      initialDate: scheduledAt ?? first, firstDate: DateTime(now.year, now.month, now.day),
      lastDate: now.add(DispatchService.scheduleMaximumAhead), helpText: tr('Pickup date'));
    if (date == null || !mounted) return;
    final time = await showTimePicker(context: context, helpText: tr('Pickup time'),
      initialTime: TimeOfDay.fromDateTime(scheduledAt ?? first.add(const Duration(minutes: 15))));
    if (time == null || !mounted) return;
    final chosen = DateTime(date.year, date.month, date.day, time.hour, time.minute);
    final problem = DispatchService.scheduleProblem(chosen);
    if (problem != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(problem)));
      return;
    }
    setState(() => scheduledAt = chosen);
  }
  bool loadingQuote = false;
  bool savingPreview = false;
  String quoteMessage = '';
  int quoteRequest = 0;

  LatLng? pointFor(Place place) {
    if (place.point != null && (place.method != locations[3] || place.pointSettlement == place.settlement.trim())) return place.point;
    if (place.method == locations[2] && LocationValidators.validCoordinates(place.reference)) {
      final values = place.reference.split(',');
      return LatLng(double.parse(values[0].trim()), double.parse(values[1].trim()));
    }
    if (place.method == locations[1]) {
      return PlusCodeDecoder.decode(place.reference);
    }
    return null;
  }

  Future<LatLng?> resolvePoint(Place place) async {
    final precise = pointFor(place);
    if (precise != null) return precise;
    if (place.method == locations[3]) {
      return SettlementService.approximateCentre(place.settlement);
    }
    return null;
  }

  /// Short distances the customer has already said yes to.
  final Set<String> closeAccepted = {};

  /// Pickup and drop-off (almost) the same place, or two drop-offs at the same place, is usually a mistake:
  /// a window in the middle of the screen says so. [number] = which drop-off, [others] = the other ones.
  /// True = go on.
  Future<bool> farEnough(BuildContext pageContext, Place to, {int number = 1, List<(int, Place)> others = const []}) async {
    final several = number > 1 || others.isNotEmpty || isTrip;
    final here = await _pointOrNull(to), start = await _pointOrNull(pickup);
    if (here == null || !pageContext.mounted) return true; // checked elsewhere
    if (start != null) {
      final metres = const Distance().as(LengthUnit.Meter, start, here);
      final about = (metres / 10).round() * 10;
      if (metres < 50) {
        return _askPlace(pageContext, null, 'The same place', several
            ? 'Drop-off $number is the same place as the pickup. Please check it on the map.'
            : 'The pickup and drop-off are the same place. Please check the drop-off on the map.', '');
      }
      if (metres < 300 && !await _askPlace(pageContext, 'pickup|$start|$here', 'Very close', several
          ? 'Drop-off $number is very close to the pickup (about $about m). Continue?'
          : 'The drop-off is very close to the pickup (about $about m). '
            'The minimum price of ${gmd(Pricing.fare(0))} still applies. Continue?', 'Continue')) {
        return false;
      }
    }
    for (final (n, place) in others) {
      final there = await _pointOrNull(place);
      if (there == null || const Distance().as(LengthUnit.Meter, there, here) >= 50) continue;
      if (!pageContext.mounted) return false;
      final a = n < number ? n : number, b = n < number ? number : n;
      final pair = ['$there', '$here']..sort();
      if (!await _askPlace(pageContext, pair.join('|'), 'The same place',
          'Drop-off $a and drop-off $b are the same place. '
          'If one person can take both packages, one drop-off is enough and costs less.', 'Keep both')) {
        return false;
      }
    }
    return true;
  }

  Future<LatLng?> _pointOrNull(Place p) async {
    try { return await resolvePoint(p); } catch (_) { return null; }
  }

  /// The window. [goOn] empty = it has to be changed; [key] = a yes is remembered.
  Future<bool> _askPlace(BuildContext pageContext, String? key, String title, String text, String goOn) async {
    if (key != null && closeAccepted.contains(key)) return true;
    if (!pageContext.mounted) return false;
    final go = await showDialog<bool>(context: pageContext, builder: (dialog) => AlertDialog(
      icon: const Icon(Icons.wrong_location_outlined, size: 40, color: Color(0xFFB45309)),
      title: Text(title),
      content: Text(text),
      actions: [
        if (goOn.isNotEmpty) TextButton(onPressed: () => Navigator.pop(dialog, true), child: Text(goOn)),
        FilledButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Change the place')),
      ],
    ));
    if (go == true && key != null) closeAccepted.add(key);
    return go == true;
  }

  /// Every drop-off, also after the pickup or another drop-off was changed.
  Future<bool> allFarEnough(BuildContext pageContext) async {
    final places = [drop, for (final d in extraDrops) d.place];
    for (var i = 0; i < places.length; i++) {
      if (!pageContext.mounted) return false;
      if (!await farEnough(pageContext, places[i], number: i + 1, others: [for (var k = 0; k < i; k++) (k + 1, places[k])])) return false;
    }
    return true;
  }

  Future<void> calculateQuote() async {
    final request = ++quoteRequest;
    setState(() {
      quote = null; trip = null; quoteFrom = null; quoteTo = null; provisional = false; loadingQuote = true;
      quoteMessage = 'Finding locations and calculating the road route…'; applyUsualPayment();
    });
    if (isTrip) return calculateTrip(request);
    try {
      final from = await resolvePoint(pickup);
      final to = await resolvePoint(drop);
      if (!mounted || request != quoteRequest) return;
      if (from == null || to == null) {
        throw const FormatException('A location could not be resolved. Please refine it on the map.');
      }
      final pickupAllowed = await CoverageService.allows(from);
      final destinationAllowed = await CoverageService.allows(to);
      if (!pickupAllowed || !destinationAllowed) {
        throw const FormatException('Pickup or destination is outside the verified launch area, or the approved boundary dataset has not yet been installed. No quotation can be issued.');
      }
      final km = await RoutingService.roadDistanceKm(from, to);
      await Pricing.refresh();
      if (!mounted || request != quoteRequest) return;
      setState(() {
        provisional = (pickup.method == locations[3] && pickup.point == null) ||
          (drop.method == locations[3] && drop.point == null);
        quote = RoadQuote(km, Pricing.fare(km));
        quoteFrom = from;
        quoteTo = to;
        loadingQuote = false;
        quoteMessage = provisional
          ? 'Provisional estimate using an approximate settlement centre. The final fare may change after the precise location is confirmed. Any revised amount requires customer approval.'
          : 'Estimate based on the road distance between the selected locations. '
            'The final fee is verified at delivery; any change needs your approval.';
      });
    } catch (e) {
      if (!mounted || request != quoteRequest) return;
      setState(() {
        loadingQuote = false;
        quoteMessage = 'We could not calculate the route: $e. Check the locations or your connection, then retry.';
      });
    }
  }
  /// Several drop-offs: shortest order and one price for the whole trip.
  Future<void> calculateTrip(int request) async {
    try {
      final places = [pickup, drop, for (final d in extraDrops) d.place];
      final points = <LatLng>[];
      for (var i = 0; i < places.length; i++) {
        final p = pointFor(places[i]);
        final what = i == 0 ? 'the pickup' : 'drop-off $i';
        // A town name alone is not exact enough: the price of a trip does not change afterwards.
        if (p == null) throw TripProblem('Please mark $what on the map. With several drop-offs we need the exact place.');
        if (!await CoverageService.allows(p)) throw TripProblem('We cannot deliver to $what: it is outside our delivery area, or could not be checked.');
        points.add(p);
      }
      final plan = await TripServer.plan(points.first, points.sublist(1));
      if (!mounted || request != quoteRequest) return;
      setState(() {
        trip = plan;
        quote = RoadQuote(plan.km, plan.total);
        quoteFrom = points[0];
        quoteTo = points[1];
        loadingQuote = false;
        quoteMessage = '';
      });
    } catch (e) {
      if (!mounted || request != quoteRequest) return;
      setState(() {
        loadingQuote = false;
        quoteMessage = e is TripProblem ? e.message : 'We could not calculate the trip. Check your connection and try again.';
      });
    }
  }

  /// "Add another drop-off", or change one ([index]).
  Future<void> editExtraDrop([int? index]) async {
    final result = await Navigator.push<ExtraDrop>(context, MaterialPageRoute(builder: (_) => DropOffPage(
      number: (index ?? extraDrops.length) + 2,
      initial: index == null ? null : extraDrops[index],
      check: (pageContext, place) async {
        final problem = await checkPlace(pageContext, place, false);
        if (problem != null || !pageContext.mounted) return problem;
        final own = (index ?? extraDrops.length) + 2;
        return await farEnough(pageContext, place, number: own, others: [
          (1, drop),
          for (var k = 0; k < extraDrops.length; k++) if (k + 2 != own) (k + 2, extraDrops[k].place),
        ]) ? null : ''; // '' = explained in the window
      },
    )));
    if (result == null || !mounted) return;
    setState(() {
      if (index == null) { extraDrops.add(result); } else { extraDrops[index] = result; }
      error = '';
    });
    saveDraft();
  }

  static List<String> phonesOf(Place p) =>
      p.phones.where((x) => x.trim().isNotEmpty).map(SpectrumPhoneGuide.normalize).toList();

  /// Books all drop-offs at once. They are kept on this phone only when the server has saved them.
  Future<void> requestTrip() async {
    final plan = trip;
    if (plan == null || savingPreview) return;
    final messenger = ScaffoldMessenger.of(context);
    setState(() { savingPreview = true; error = ''; });
    try {
      final when = scheduledAt;
      final problem = when == null ? null : DispatchService.scheduleProblem(when);
      if (problem != null) throw TripProblem(problem);
      final people = <({Place place, String name})>[
        (place: drop, name: recipientName),
        for (final d in extraDrops) (place: d.place, name: d.name),
      ];
      final pickupLabel = await placeLabel(pickup, plan.pickup);
      final labels = <String>[
        for (var i = 0; i < people.length; i++) await placeLabel(people[i].place, plan.drops[i]),
      ];
      final common = <String, dynamic>{
        'sender_name': senderName, 'sender_phones': phonesOf(pickup),
        'pickup_label': pickupLabel, 'pickup_landmarks': pickup.directions.trim(),
        'parcel_size': size, 'fragile': fragile == 'Yes', 'no_prohibited_items': noProhibitedItems,
        'payment_method': paymentMethod, 'payment_timing': paymentTiming,
        'scheduled_for': when?.toUtc().toIso8601String(),
      };
      final stops = <Map<String, dynamic>>[
        for (final leg in plan.legs) {
          'recipient_name': people[leg.index].name, 'recipient_phones': phonesOf(people[leg.index].place),
          'destination_label': labels[leg.index], 'destination_landmarks': people[leg.index].place.directions.trim(),
        },
      ];
      // Sent again unchanged (bad connection) = the same booking; changed = a new one.
      final signature = '$common|$stops|${plan.pickup}|${plan.drops}|${plan.total}';
      if (tripId.isEmpty || signature != tripSent) tripId = TripServer.newId();
      tripSent = signature;
      final saved = await TripServer.create(tripId, plan, common, stops);

      final now = DateTime.now().toIso8601String();
      final serverStops = [for (final s in saved['stops'] as List) Map<String, dynamic>.from(s as Map)];
      final known = (await LocalRequestService.recent()).map((r) => '${r['serverId']}').toSet();
      // Last one first, so drop-off 1 is on top of the list.
      for (var i = plan.legs.length - 1; i >= 0; i--) {
        final leg = plan.legs[i], server = serverStops[i], person = people[leg.index];
        if (known.contains('${server['delivery_id']}')) continue;
        final fee = i == 0 ? plan.total : 0.0; // the whole price is on drop-off 1
        await LocalRequestService.save({
          'reference': '${server['reference']}', 'serverId': server['delivery_id'], 'serverSyncedAt': now,
          if (widget.desk) 'bookedThrough': channel,
          'createdAt': now, 'status': LocalRequestService.stages.first,
          'tripId': tripId, 'tripStop': i + 1, 'tripCount': plan.legs.length,
          'tripTotalGmd': plan.total, 'tripLegFeeGmd': leg.fee,
          'pickup': pickupLabel, 'destination': labels[leg.index],
          'pickupReference': pickup.reference, 'destinationReference': person.place.reference,
          'pickupLandmarks': pickup.directions.trim(), 'destinationLandmarks': person.place.directions.trim(),
          'pickupArea': pickup.area.trim(), 'destinationArea': person.place.area.trim(),
          'parcelPhotoPath': i == 0 ? parcelPhotoPath : null, 'parcelCategory': '', 'parcelDescription': '',
          'noProhibitedItemsConfirmed': noProhibitedItems, 'size': size, 'fragile': fragile,
          'estimatedKm': leg.km, 'estimatedGmd': fee, 'provisional': false,
          'requesterName': widget.accountHolderName, 'customerAccessMode': 'Authenticated account',
          'authenticatedUserId': DeliveryServer.currentUserId,
          'senderName': senderName, 'recipientName': person.name,
          'senderChoice': senderChoice, 'recipientChoice': leg.index == 0 ? recipientChoice : 'Someone else',
          'senderPhones': phonesOf(pickup), 'recipientPhones': phonesOf(person.place),
          'finalPaidGmd': null, 'actualDistanceKm': null,
          'paymentTimingPreference': paymentTiming, 'paymentMethodPreference': paymentMethod,
          'pickupLat': plan.pickup.latitude, 'pickupLng': plan.pickup.longitude,
          'dropLat': plan.drops[leg.index].latitude, 'dropLng': plan.drops[leg.index].longitude,
          'scheduledFor': when?.toIso8601String(),
          'payment': {'status': PaymentRules.awaiting, 'amountDueGmd': fee},
        });
      }
      await clearDraft();
      if (!mounted) return;
      if (widget.desk) {
        await DeliveryServer.markDesk('${saved['lead_id']}', channel);
        if (!mounted) return;
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => WhatsAppBookedPage(channel: channel,
          senderName: senderName, senderPhone: firstPhone(pickup), price: plan.total, receiverPays: false,
          when: when == null ? null : formatWhen(when),
          stops: [
            for (var i = 0; i < plan.legs.length; i++) DeskStop(
              id: '${serverStops[i]['delivery_id']}', reference: '${serverStops[i]['reference']}',
              name: people[plan.legs[i].index].name, phone: firstPhone(people[plan.legs[i].index].place)),
          ])));
        return;
      }
      final what = '${plan.legs.length} drop-offs';
      if (paymentMethod != 'Cash') {
        messenger.showSnackBar(SnackBar(duration: const Duration(seconds: 6), content: Text(
          when != null ? 'Trip with $what scheduled. Opening the secure payment page…'
              : 'Trip with $what saved. Pay now and we find your rider. Opening the secure payment page…')));
        await OnlinePay.open(context, '${saved['lead_id']}');
        if (!mounted) return;
        Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => MyDeliveriesPage(openReference: '${serverStops.first['reference']}')));
      } else {
        Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => RequestSentPage(
          reference: '${serverStops.first['reference']}', dropOffs: plan.legs.length,
          route: [pickupLabel, for (final leg in plan.legs) labels[leg.index]].join(' → '),
          when: when == null ? null : formatWhen(when),
          payment: 'Pay the rider ${gmd(plan.total)} in cash at the pickup.')));
      }
    } catch (e) {
      if (mounted) setState(() => error = e is TripProblem ? e.message : 'The trip could not be booked. Please try again.');
    } finally {
      if (mounted) setState(() => savingPreview = false);
    }
  }

  /// Phone, place and delivery area of a pickup or drop-off: null = fine,
  /// '' = already explained.
  Future<String?> checkPlace(BuildContext pageContext, Place selected, bool isPickup) async {
    final problems = placeProblems(selected, isPickup);
    if (problems.isNotEmpty) return problems.join('\n');
    LatLng? point;
    try { point = await resolvePoint(selected); } catch (_) { /* unresolved */ }
    if (point == null) return 'We cannot verify this location. Please confirm a map pin before continuing.';
    return await CoverageService.check(point) == CoverageStatus.inside ? null
        : 'We cannot deliver to this place. It is outside our delivery area, or could not be checked.';
  }

  @override void initState() {
    super.initState();
    DeliveryServer.deskOpen = widget.desk;
    RecentPlace.pickup = null;
    if (widget.desk) {
      senderChoice = 'Someone else';
      applyUsualPayment();
    }
    if (!widget.desk) PaymentDefault.get().then((v) { if (!mounted) return; setState(() { usualPayment = v; if (paymentMethod.isEmpty) applyUsualPayment(); }); });
    if (widget.registeredPhone.trim().isNotEmpty) {
      pickup.phones[0] = widget.registeredPhone.trim();
    }
    final d = widget.draft;
    if (d != null) {
      pickup.restore(d['pickup']);
      drop.restore(d['drop']);
      final extras = d['extraDrops'];
      if (extras is List && signedIn) {
        extraDrops.addAll(extras.map(ExtraDrop.fromJson).whereType<ExtraDrop>().take(TripRules.maxDropOffs - 1));
      }
      bring = d['bring'] == true;
      goodsChoice = '${d['goodsChoice'] ?? ''}';
      goodsAmount.text = '${d['goodsAmount'] ?? ''}';
      senderChoice = '${d['senderChoice'] ?? senderChoice}';
      recipientChoice = '${d['recipientChoice'] ?? recipientChoice}';
      otherSenderNameController.text = '${d['otherSenderName'] ?? ''}';
      recipientNameController.text = '${d['recipientName'] ?? ''}';
      category = '${d['category'] ?? ''}';
      description = '${d['description'] ?? ''}';
      descriptionController.text = description;
      size = '${d['size'] ?? ''}';
      fragile = '${d['fragile'] ?? ''}';
      final photo = '${d['parcelPhotoPath'] ?? ''}';
      parcelPhotoPath = photo.isEmpty ? null : photo;
      // Resume on the parcel step at the latest; the price is recalculated after that.
      step = ((d['step'] as num?)?.toInt() ?? 0).clamp(0, 2);
      // A photo taken just before Android closed the app is handed back now.
      SpectrumPhotos.recoverLostPhoto('parcel').then((path) {
        if (path != null && mounted) setState(() => parcelPhotoPath = path);
      });
    }
  }

  /// Back to "Myself": the number of the account instead of the number of another person.
  void _ownNumber(Place place) {
    final own = widget.registeredPhone.trim();
    if (own.isNotEmpty) {
      place.phones
        ..clear()
        ..add(own);
    }
  }

  /// "Someone else": the number of the account belongs to the wrong person. Other numbers stay.
  void _withoutOwnNumber(Place place) {
    final own = SpectrumPhoneGuide.normalize(widget.registeredPhone);
    if (own.isEmpty) return;
    place.phones.removeWhere((p) => SpectrumPhoneGuide.normalize(p) == own);
    if (place.phones.isEmpty) place.phones.add('');
  }

  void clearError() {
    if (error.isNotEmpty && mounted) setState(() => error = '');
  }

  /// Keeps the unfinished booking on the phone in case the app is closed.
  Future<void> saveDraft() async {
    if (widget.desk) return;
    await BookingDraft.save({
    'step': step,
    'bring': bring,
    'goodsChoice': goodsChoice,
    'goodsAmount': goodsAmount.text,
    'pickup': pickup.toJson(),
    'drop': drop.toJson(),
    'extraDrops': [for (final d in extraDrops) d.toJson()],
    'senderChoice': senderChoice,
    'recipientChoice': recipientChoice,
    'otherSenderName': EnglishName.of(otherSenderNameController),
    'recipientName': EnglishName.of(recipientNameController),
    'category': category,
    'description': description,
    'size': size,
    'fragile': fragile,
    'parcelPhotoPath': parcelPhotoPath,
    });
  }
  @override void dispose() {
    otherSenderNameController.dispose();
    recipientNameController.dispose();
    goodsAmount.dispose();
    descriptionController.dispose();
    super.dispose();
  }
  /// A readable name for a place: the settlement, or the street/area name
  /// found for the pin, falling back to what the customer entered.
  Future<String> placeLabel(Place place, LatLng? point) async {
    final entered = place.method == locations[3]
        ? (place.settlementLabel.isNotEmpty ? place.settlementLabel : place.settlement)
        : place.reference;
    if (place.method == locations[3] || point == null) return entered;
    // "Send again": the same pin as last time keeps last time's address.
    if (place.label.trim().isNotEmpty) return place.label.trim();
    try {
      final name = await ReverseGeocodingService.describe(point).timeout(const Duration(seconds: 5));
      if (name != null && name.trim().isNotEmpty) return name.trim();
    } catch (_) { /* Fall back to what the customer entered. */ }
    return entered;
  }

  /// What the customer entered for a place, before looking up a street name.
  static String enteredName(Place p) => p.label.trim().isNotEmpty ? p.label.trim()
      : p.settlementLabel.trim().isNotEmpty ? p.settlementLabel.trim()
      : p.settlement.trim().isNotEmpty ? p.settlement.trim() : p.reference.trim();

  String? placeError(Place p, bool isPickup) {
    if (p.method == null) return isPickup ? 'Please choose where we collect the package.' : 'Please choose where we deliver the package.';
    if (p.method == locations[0] && p.point == null) return 'Please open the map and confirm a pin.';
    if (p.method == locations[1] && !LocationValidators.validPlusCode(p.reference)) {
      return 'Invalid Google Plus Code. Please check and correct it.';
    }
    if (p.method == locations[2] && !LocationValidators.validCoordinates(p.reference)) {
      return 'Invalid GPS coordinates. Enter valid latitude, longitude.';
    }
    if (p.method == locations[3] && p.settlement.trim().isEmpty) {
      return 'Please enter or select a settlement.';
    }
    return null;
  }

  /// Everything that is missing for a place, one line each.
  List<String> placeProblems(Place p, bool isPickup) {
    final place = placeError(p, isPickup);
    final numbers = p.phones.where((x) => x.trim().isNotEmpty).toList();
    return [
      if (place != null) place,
      // The number box appears only after a place is chosen.
      if (p.method != null && numbers.isEmpty) isPickup ? 'Please enter a pickup contact telephone number.'
          : 'Please enter a receiver telephone number.',
      if (numbers.any(SpectrumPhoneGuide.unusual))
        'Please check the telephone number ${numbers.firstWhere(SpectrumPhoneGuide.unusual)}. ${PhoneRule.gambianHint} For another country, choose its code.',
    ];
  }
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text('${widget.desk ? 'For a customer · ' : ''}${['Pickup', 'Destination', 'Package', 'Check and pay'][step.clamp(0, 3)]}')),
    body: SafeArea(child: Column(children: [
      // This header is deliberately outside the scrolling form so that it remains
      // visible even when a child widget fails to lay out as expected.
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          LinearProgressIndicator(value: (step + 1) / 4),
          const SizedBox(height: 8),
          Text('Step ${step + 1} of 4', style: Theme.of(context).textTheme.labelMedium),
        ]),
      ),
      if (step == 0) const Padding(
        padding: EdgeInsets.fromLTRB(16, 8, 16, 0),
        child: Align(alignment: Alignment.centerLeft, child: Text(
          'Pickup details', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold))),
      ),
      Expanded(
        child: SingleChildScrollView(
          key: ValueKey('step-$step'), // every step starts at the top
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
        const SizedBox(height: 12),
        if (widget.desk && step == 0) ...[
          const Text('How did the customer contact us?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Wrap(spacing: 8, runSpacing: 4, children: [
            for (final c in deskChannels.entries) ChoiceChip(label: Text(c.value), selected: channel == c.key,
              onSelected: (_) => setState(() => channel = c.key)),
          ]),
          const SizedBox(height: 14),
        ],
        if (widget.desk && step < 2) const Padding(padding: EdgeInsets.only(bottom: 14), child: InfoHeading('How to find the place',
          info: 'WhatsApp: ask the customer to share the location. Open it in Google Maps, copy the two numbers '
              '(for example 13.4432, -16.6781), choose "GPS Coordinates" below and paste them. '
              'Phone call or SMS: ask for the town and a well-known place nearby, and find it on the map together.')),
        // Bring it to me: first the place, then the name and number of the shop or person there.
        if (step == 0 && bring) ...[
          PlaceForm(key: const ValueKey('pickup'), title: 'Where should we collect it?', place: pickup, isPickup: true,
            onChanged: clearError),
          const SizedBox(height: 16),
          TextField(controller: otherSenderNameController, textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name of the shop or person *', border: OutlineInputBorder())),
          EnglishName(otherSenderNameController),
          ContactButton(name: otherSenderNameController, place: pickup, onChanged: () { setState(() {}); clearError(); }),
        ],
        if (step == 0 && !bring) ...[
          const InfoHeading('Who is sending the package?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            info: 'Choose Myself if you are sending the package. Choose Someone else to enter the name of the person sending it.'),
          const SizedBox(height: 10),
          if (signedIn && !widget.desk) ...[
            DropdownButtonFormField<String>(initialValue: senderChoice,
              decoration: const InputDecoration(labelText: 'Sender *', border: OutlineInputBorder()),
              items: ['Myself', 'Someone else'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
              onChanged: (v) => setState(() {
                senderChoice = v ?? 'Myself';
                senderChoice == 'Myself' ? _ownNumber(pickup) : _withoutOwnNumber(pickup);
              })),
            const SizedBox(height: 10),
          ],
          if (signedIn && senderChoice == 'Myself')
            InputDecorator(decoration: const InputDecoration(labelText: 'Sender full name (account)', border: OutlineInputBorder()),
              child: Text(senderName))
          else ...[
            TextField(controller: otherSenderNameController, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Full name of the person sending the package *', border: OutlineInputBorder())),
            EnglishName(otherSenderNameController),
            ContactButton(name: otherSenderNameController, place: pickup, onChanged: () { setState(() {}); clearError(); }),
          ],
          const SizedBox(height: 16),
          PlaceForm(key: const ValueKey('pickup'), title: 'Where should we collect your package?', place: pickup, isPickup: true,
            onChanged: clearError),
        ],
        if (step == 1) ...[
          const InfoHeading('Who is receiving the package?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            info: 'Choose Myself if the package is for you. Choose Someone else to enter the name of the person receiving it.'),
          const SizedBox(height: 10),
          if (signedIn && !widget.desk) ...[
            DropdownButtonFormField<String>(initialValue: recipientChoice,
              decoration: const InputDecoration(labelText: 'Receiver *', border: OutlineInputBorder()),
              items: ['Myself', 'Someone else'].map((v) => DropdownMenuItem(value: v, child: Text(v))).toList(),
              onChanged: (v) => setState(() {
                recipientChoice = v ?? 'Someone else';
                recipientChoice == 'Myself' ? _ownNumber(drop) : _withoutOwnNumber(drop);
              })),
            const SizedBox(height: 10),
          ],
          if (signedIn && recipientChoice == 'Myself')
            InputDecorator(decoration: const InputDecoration(labelText: 'Receiver full name (account)', border: OutlineInputBorder()),
              child: Text(recipientName))
          else ...[
            TextField(controller: recipientNameController, textCapitalization: TextCapitalization.words,
              decoration: const InputDecoration(labelText: 'Full name of the person receiving the package *', border: OutlineInputBorder())),
            EnglishName(recipientNameController),
            ContactButton(name: recipientNameController, place: drop, onChanged: () { setState(() {}); clearError(); }),
          ],
          const SizedBox(height: 16),
          PlaceForm(key: const ValueKey('destination'), title: bring ? 'Where should we bring it?' : 'Where should we deliver your package?', place: drop, isPickup: false,
            onChanged: clearError),
          // Several drop-offs need an account (the server finds the rider and checks the price).
          if (signedIn && (!bring || isTrip)) ExtraDropsSection(
            drops: extraDrops,
            onAdd: () => editExtraDrop(),
            onEdit: (i) => editExtraDrop(i),
            onRemove: (i) { setState(() => extraDrops.removeAt(i)); saveDraft(); },
          ),
        ],
        if (step == 2) ...[
          if (bring && signedIn && !isTrip) ...[
            GoodsQuestion(choice: goodsChoice, amount: goodsAmount, onChanged: (v) => setState(() => goodsChoice = v)),
            const SizedBox(height: 20),
          ],
          // Privacy: we do not ask what is inside. Only what the rider needs:
          // size (motorcycle capacity), fragile, an optional photo, and a
          // confirmation that nothing prohibited is being sent.
          const InfoHeading('About the package', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            info: 'We do not ask what is inside your package. The size tells us it fits on the motorcycle and whether '
                'the rider can carry it with other deliveries.'),
          const SizedBox(height: 8),
          InfoHeading(isTrip ? 'Size of the biggest package' : 'Size', style: const TextStyle(fontWeight: FontWeight.w600),
            info: 'Small: fits in a shopping bag, for example documents, a phone or clothes.\n'
                'Medium: from a shoe box up to a backpack.\n'
                'Large: bigger than a backpack, still carried by one person.'),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            emptySelectionAllowed: true,
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'Small', label: Text('Small'), tooltip: 'Fits in a shopping bag: documents, phone, clothes'),
              ButtonSegment(value: 'Medium', label: Text('Medium'), tooltip: 'Shoe box to backpack size'),
              ButtonSegment(value: 'Large', label: Text('Large'), tooltip: 'Bigger than a backpack, still carried by one person'),
            ],
            selected: size.isEmpty ? <String>{} : {size},
            onSelectionChanged: (v) => setState(() => size = v.isEmpty ? '' : v.first),
          ),
          if (size.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 4), child: Text(switch (size) {
            'Small' => 'Fits in a shopping bag: documents, a phone, clothes.',
            'Medium' => 'From a shoe box up to a backpack.',
            _ => 'Bigger than a backpack, still carried by one person.',
          }, style: Theme.of(context).textTheme.bodySmall)),
          const SizedBox(height: 14),
          Text(isTrip ? 'Is any of them fragile?' : 'Is it fragile?', style: const TextStyle(fontWeight: FontWeight.w600)),
          const SizedBox(height: 6),
          SegmentedButton<String>(
            emptySelectionAllowed: true,
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(value: 'No', label: Text('No')),
              ButtonSegment(value: 'Yes', label: Text('Yes')),
            ],
            selected: fragile.isEmpty ? <String>{} : {fragile},
            onSelectionChanged: (v) => setState(() => fragile = v.isEmpty ? '' : v.first),
          ),
          const SizedBox(height: 16),
          const InfoHeading('Package photo (recommended)',
            info: 'A photo helps the rider recognise the package and check that it fits on the motorcycle.'),
          const SizedBox(height: 8),
          if (parcelPhotoPath != null) ...[
            PhotoThumb(path: parcelPhotoPath),
            TextButton(onPressed: () => setState(() => parcelPhotoPath = null), child: const Text('Remove photo')),
          ],
          OutlinedButton.icon(
            key: const ValueKey('package-photo-button'),
            icon: const Icon(Icons.add_a_photo_outlined),
            label: Text(parcelPhotoPath == null ? 'Add a photo' : 'Replace photo'),
            onPressed: () async {
              final messenger = ScaffoldMessenger.of(context);
              try {
                await saveDraft(); // Survives Android closing the app while the camera is open.
                if (!context.mounted) return;
                final path = await SpectrumPhotos.choose(context, prefix: 'parcel');
                if (path != null && mounted) setState(() => parcelPhotoPath = path);
              } catch (e) {
                messenger.showSnackBar(SnackBar(content: Text('Could not add the photo. Please try again.')));
              }
            },
          ),
          const SizedBox(height: 10),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            value: noProhibitedItems,
            onChanged: (v) => setState(() => noProhibitedItems = v ?? false),
            // Required, without a loose "*": Continue explains if it is not ticked.
            title: Text(widget.desk ? 'I asked the customer: nothing illegal, dangerous or prohibited is being sent.' : 'I confirm ${isTrip ? 'these packages contain' : 'this package contains'} no illegal, dangerous or prohibited items.'),
            secondary: const InfoButton('For example: weapons, drugs, flammable liquids or gas, cash or valuables above D10,000, '
                'live animals, or anything illegal in The Gambia. The rider may refuse a package that seems unsafe.',
                title: 'Prohibited items'),
          ),
        ],
        if (step == 3) ...[
          const Text('Check your delivery', style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Text('Sender: $senderName'),
          if (!isTrip) Text('Receiver: $recipientName'),
          if (goods case final g?) Padding(padding: const EdgeInsets.only(top: 6),
            child: Text(g.forCustomer, style: const TextStyle(fontWeight: FontWeight.w600))),
          const SizedBox(height: 12),
          if (trip != null) ...[
            TripRouteMap(plan: trip!),
            const SizedBox(height: 12),
            TripSummaryCard(
              plan: trip!,
              pickup: TripPlaceName(entered: enteredName(pickup), point: pointFor(pickup)),
              names: [recipientName, for (final d in extraDrops) d.name],
              places: [
                TripPlaceName(entered: enteredName(drop), point: pointFor(drop)),
                for (final d in extraDrops) TripPlaceName(entered: d.entered, point: pointFor(d.place)),
              ],
              parcel: 'Biggest: $size · ${fragile == 'Yes' ? 'Fragile' : 'Not fragile'}',
            ),
          ],
          if (isTrip && !loadingQuote && trip == null) Card(child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(quoteMessage, style: TextStyle(color: Theme.of(context).colorScheme.error, fontWeight: FontWeight.w600)),
              const SizedBox(height: 10),
              OutlinedButton(
                onPressed: () => setState(() { quoteRequest++; step = 1; error = ''; }),
                child: const Text('Change the drop-offs')),
            ]),
          )),
          // The route on a map, as on the parcel step (shown once the price is calculated).
          if (!isTrip && quoteFrom != null && quoteTo != null) Padding(
            padding: const EdgeInsets.only(bottom: 12),
            child: ClipRRect(borderRadius: BorderRadius.circular(14),
              child: OfferRouteMap(pickup: quoteFrom!, drop: quoteTo!, height: 180)),
          ),
          if (!isTrip) DeliveryDetailsCard(
            pickup: enteredName(pickup),
            destination: enteredName(drop),
            parcel: '$size package · ${fragile == 'Yes' ? 'Fragile' : 'Not fragile'}',
            distance: quote == null
                ? (loadingQuote ? 'Calculating…' : 'Unavailable')
                : '${quote!.km.toStringAsFixed(1)} km',
            fee: quote == null
                ? (loadingQuote ? 'Calculating…' : 'Unavailable')
                : 'D${quote!.dalasi.toStringAsFixed(0)}',
            note: quoteMessage,
            pickupPoint: pickup.method == locations[3] && pickup.point == null ? null : pointFor(pickup),
            destinationPoint: drop.method == locations[3] && drop.point == null ? null : pointFor(drop),
          ),
          if (loadingQuote) const LinearProgressIndicator(),
          if (!loadingQuote && quote == null) OutlinedButton(
            onPressed: calculateQuote,
            child: const Text('Retry estimate'),
          ),
        ],
        if (step == 3) ...[
          const Divider(height: 36),
          InfoHeading('When should we collect it?', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            info: 'Schedule a pickup from 1 hour to 7 days ahead, while we are open. '
                'We offer it to the nearest rider about 45 minutes before the pickup time. '
                'You can cancel free of charge until the package is collected.'),
          if (!widget.desk) const ClosedNotice(),
          const SizedBox(height: 8),
          SegmentedButton<bool>(
            segments: const [
              ButtonSegment(value: false, icon: Icon(Icons.bolt), label: Text('Now')),
              ButtonSegment(value: true, icon: Icon(Icons.event), label: Text('Schedule')),
            ],
            selected: {scheduledAt != null},
            onSelectionChanged: (v) {
              if (v.first) {
                pickScheduleTime();
              } else {
                setState(() => scheduledAt = null);
              }
            },
          ),
          if (scheduledAt != null) Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(children: [
              Expanded(child: Text('Pickup: ${formatWhen(scheduledAt!)}', style: const TextStyle(fontWeight: FontWeight.bold))),
              TextButton(onPressed: pickScheduleTime, child: const Text('Change')),
            ]),
          ),
          const SizedBox(height: 20),
          if (isTrip && quote != null) Padding(padding: const EdgeInsets.only(bottom: 12),
            child: Text('Whole trip: ${gmd(quote!.dalasi)} for ${extraDrops.length + 1} drop-offs',
              style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
          InfoHeading('How would you like to pay?', style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
            info: isTrip ? TripRules.payment : 'Mobile money and Bank Card: the secure Modem Pay page opens as soon as you request the rider, and we look for a '
                'rider once your payment is confirmed. Cash: the sender pays when the rider takes the package, '
                'or the receiver pays when the rider brings it. If the price changes you are asked to approve it, and any overpayment is refunded.'),
          const SizedBox(height: 12),
          PaymentChoice(
            method: paymentMethod, timing: paymentTiming, enabled: quote != null, trip: isTrip, cashOnly: widget.desk, bring: bring && recipientChoice == 'Myself',
            onChanged: (m, t) {
              setState(() { paymentMethod = m; paymentTiming = t; });
              if (!PaymentChoice.complete(m, t)) return; // first: who pays?
              // Bring the button for the next step onto the screen.
              WidgetsBinding.instance.addPostFrameCallback((_) {
                final button = requestButton.currentContext;
                if (button != null) Scrollable.ensureVisible(button, alignment: 1, duration: const Duration(milliseconds: 350));
              });
            },
            usual: usualPayment,
            onMakeUsual: widget.desk ? null : () async {
              await PaymentDefault.set(paymentMethod);
              if (!context.mounted) return;
              setState(() => usualPayment = paymentMethod);
              ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(
                '${PaymentChoice.title(paymentMethod)} is now your usual way to pay. Change it any time in Profile.')));
            },
          ),
          const SizedBox(height: 12),
          const InfoHeading('If the receiver is not available', info: DeliveryRules.customerNotice),
          const SizedBox(height: 12),
          if (widget.desk && quote != null) Card(child: CheckboxListTile(
            controlAffinity: ListTileControlAffinity.leading,
            value: priceAgreed,
            onChanged: (v) => setState(() => priceAgreed = v ?? false),
            title: Text('The customer knows the price (${gmd(quote!.dalasi)}) and said yes.'))),
          FilledButton(
            key: requestButton,
            onPressed: quote == null || savingPreview ? null : () async {
              final verifiedQuote = quote;
              if (verifiedQuote == null) return;
              if (!widget.desk && scheduledAt == null) {
                setState(() => savingPreview = true);
                await ServiceHours.load();
                if (!context.mounted) return;
                setState(() => savingPreview = false);
              }
              final missing = <String>[
                if (!widget.desk && scheduledAt == null && !ServiceHours.now.value.isOpen())
                  'We are closed now. Please tap “Schedule” and choose a time.',
                if (!PaymentChoice.methods.contains(paymentMethod)) 'Please choose how you would like to pay.'
                else if (!PaymentChoice.complete(paymentMethod, paymentTiming)) 'Please choose who will pay the rider.',
                if (widget.desk && !priceAgreed) 'Please tell the customer the price and tick the box.',
              ];
              if (missing.isNotEmpty) return showMissing(context, missing);
              if (isTrip) return requestTrip();
              if (!await farEnough(context, drop) || !context.mounted) return; // asked before; here only for old drafts
              final now = DateTime.now();
              var reference = LocalRequestService.newReference(now);
              setState(() => savingPreview = true);
              try {
                // Riders see place names, not raw coordinates.
                final pickupLabel = await placeLabel(pickup, quoteFrom);
                final dropLabel = await placeLabel(drop, quoteTo);
                await LocalRequestService.save({
                  'reference': reference,
                  if (widget.desk) 'bookedThrough': channel,
                  'createdAt': now.toIso8601String(),
                  'status': 'Saved locally – not submitted',
                  'pickup': pickupLabel,
                  'destination': dropLabel,
                  'pickupReference': pickup.reference,
                  'destinationReference': drop.reference,
                  'pickupLandmarks': pickup.directions.trim(),
                  'destinationLandmarks': drop.directions.trim(),
                  'pickupArea': pickup.area.trim(),
                  'destinationArea': drop.area.trim(),
                  'parcelPhotoPath': parcelPhotoPath,
                  'parcelCategory': '', // Not asked, for the customer's privacy.
                  'noProhibitedItemsConfirmed': noProhibitedItems,
                  'parcelDescription': description.trim(),
                  'size': size,
                  'fragile': fragile,
                  'estimatedKm': verifiedQuote.km,
                  'estimatedGmd': verifiedQuote.dalasi,
                  'provisional': provisional,
                  'requesterName': signedIn ? widget.accountHolderName : null,
                  'customerAccessMode': signedIn ? 'Authenticated account' : 'Guest',
                   'authenticatedUserId': SpectrumSupabase.client.auth.currentUser?.id,
                  'senderName': senderName,
                  'recipientName': recipientName,
                  'senderChoice': senderChoice,
                  'recipientChoice': recipientChoice,
                  if (bring) 'bring': true,
                  if (goods case final g?) ...{'goodsPayment': g.payment, 'goodsAmountGmd': g.amount},
                  'senderPhones': pickup.phones.where((x) => x.trim().isNotEmpty).map(SpectrumPhoneGuide.normalize).toList(),
                  'recipientPhones': drop.phones.where((x) => x.trim().isNotEmpty).map(SpectrumPhoneGuide.normalize).toList(),
                  'finalPaidGmd': null,
                  'actualDistanceKm': null,
                  'paymentTimingPreference': paymentTiming,
                  'paymentMethodPreference': paymentMethod,
                  'pickupLat': quoteFrom?.latitude,
                  'pickupLng': quoteFrom?.longitude,
                  'dropLat': quoteTo?.latitude,
                  'dropLng': quoteTo?.longitude,
                  'payment': {'status': PaymentRules.awaiting, 'amountDueGmd': verifiedQuote.dalasi},
                });
                final when = scheduledAt;
                if (DeliveryServer.signedIn) {
                  // Signed in: the server finds a real rider. No simulated riders on this phone.
                  if (when != null) {
                    final problem = DispatchService.scheduleProblem(when);
                    if (problem != null) throw ArgumentError(problem);
                    await LocalRequestService.setFields(reference, {'scheduledFor': when.toIso8601String()},
                      history: 'Scheduled for pickup at ${when.toIso8601String()}');
                  }
                  await DeliveryServer.sync(reference);
                  reference = DeliveryServer.renamed[reference] ?? reference;
                } else if (when != null) {
                  await DispatchService.scheduleDispatch(reference, when);
                } else {
                  await DispatchService.startDispatch(reference);
                }
                if (!context.mounted) return;
                if (widget.desk) {
                  final saved = await LocalRequestService.byReference(reference);
                  if (!context.mounted) return;
                  Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => WhatsAppBookedPage(channel: channel,
                    senderName: senderName, senderPhone: firstPhone(pickup), price: verifiedQuote.dalasi,
                    receiverPays: paymentTiming == 'Pay at delivery', when: when == null ? null : formatWhen(when),
                    stops: [DeskStop(id: '${saved?['serverId'] ?? ''}', reference: reference,
                      name: recipientName, phone: firstPhone(drop))])));
                  return;
                }
                // Mobile money / Bank Card: open the payment page straight away (no extra question).
                final online = paymentMethod != 'Cash' && DeliveryServer.signedIn;
                Object? serverId;
                if (online) {
                  final saved = await LocalRequestService.byReference(reference);
                  serverId = saved == null ? null : saved['serverId'];
                }
                if (!context.mounted) return;
                if (online && serverId != null) {
                  await clearDraft();
                  if (!context.mounted) return;
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(duration: const Duration(seconds: 6), content: Text(
                    when != null ? 'Delivery $reference scheduled. Opening the secure payment page…'
                        : 'Request $reference saved. Pay now and we find your rider. Opening the secure payment page…')));
                  await OnlinePay.open(context, '$serverId');
                  if (!context.mounted) return;
                  Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => MyDeliveriesPage(openReference: reference)));
                  return;
                }
                await clearDraft();
                if (!context.mounted) return;
                Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => RequestSentPage(
                  reference: reference, route: '$pickupLabel → $dropLabel', when: when == null ? null : formatWhen(when),
                  payment: paymentMethod != 'Cash' ? 'To pay: ${gmd(verifiedQuote.dalasi)}'
                      : paymentTiming == 'Pay at delivery' && recipientChoice == 'Myself' ? 'Pay the rider ${gmd(verifiedQuote.dalasi)} in cash when he brings it.'
                      : paymentTiming == 'Pay at delivery' ? 'The receiver pays the rider ${gmd(verifiedQuote.dalasi)} in cash.'
                      : 'Pay the rider ${gmd(verifiedQuote.dalasi)} in cash at the pickup.',
                  goods: goods?.forCustomer)));
              } catch (e) {
                if (!context.mounted) return;
                ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
              } finally {
                if (mounted) setState(() => savingPreview = false);
              }
            }, child: Text(savingPreview ? 'Sending…'
                : paymentMethod.isNotEmpty && paymentMethod != 'Cash' && quote != null
                    ? 'Request a rider and pay ${gmd(quote!.dalasi)}' : 'Request a rider',
                textAlign: TextAlign.center),
          ),
        ],
        if (error.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12),
          child: Text(error, style: const TextStyle(color: Colors.red))),
        const SizedBox(height: 20),
        Row(children: [
          if (step > 0) OutlinedButton(
            // The price is calculated again, because the places can change.
            onPressed: () {
              setState(() {
                quoteRequest++; step--; error = ''; quote = null; trip = null; applyUsualPayment(); loadingQuote = false;
              });
              if (step == 2) calculateQuote(); // ready for the last step
            },
            child: const Text('Back')),
          const Spacer(),
          if (step < 3) FilledButton(onPressed: () async {
            // Everything that is missing is told at once, in the middle of the screen.
            final missing = <String>[
              if (step == 0 && !SpectrumNameGuide.valid(senderName)) bring ? 'Please enter the name of the shop or person.' : 'Please enter the sender’s name.',
              if (step == 1 && !SpectrumNameGuide.valid(recipientName)) 'Please enter the receiver’s name.',
              if (step == 2 && bring && signedIn && !isTrip && Goods.problem(goodsChoice, goodsAmount.text).isNotEmpty)
                Goods.problem(goodsChoice, goodsAmount.text),
              if (step == 2 && size.isEmpty) 'Please choose the package size.',
              if (step == 2 && fragile.isEmpty) 'Please say whether the package is fragile.',
              if (step == 2 && !noProhibitedItems) 'Please confirm the package contains no prohibited items.',
            ];
            if (step == 0 || step == 1) {
              final problem = await checkPlace(context, step == 0 ? pickup : drop, step == 0);
              if (!context.mounted) return;
              if (problem != null) missing.add(problem);
            }
            if (missing.isNotEmpty) return showMissing(context, missing);
            if (step == 1 && (!await allFarEnough(context) || !context.mounted)) return;
            setState(() { step++; error = ''; });
            saveDraft();
            // Calculated while the parcel questions are answered, so the last step shows it at once.
            if (step == 2 || (step == 3 && quote == null)) calculateQuote();
          }, child: const Text('Continue')),
        ]),
            ],
          ),
        ),
      ),
    ])),
  );
}
class LocalRequestsPage extends StatefulWidget {
  const LocalRequestsPage({super.key});
  @override
  State<LocalRequestsPage> createState() => _LocalRequestsPageState();
}
class _LocalRequestsPageState extends State<LocalRequestsPage> {
  late Future<List<Map<String, dynamic>>> recordsFuture;
  @override void initState() { super.initState(); refresh(); }
  void refresh() => recordsFuture = LocalRequestService.recent();
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Saved request previews')),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: recordsFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('Could not read saved previews: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final records = snapshot.data!;
        if (records.isEmpty) return const Center(child: Text('No request previews saved on this device yet.'));
        return ListView.builder(
          padding: const EdgeInsets.all(16), itemCount: records.length,
          itemBuilder: (context, index) {
            final r = records[index];
            return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SelectableText('${r['reference'] ?? ''}', style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 8),
                Text('${r['pickup'] ?? ''} → ${r['destination'] ?? ''}'),
                Text('${r['parcelCategory'] ?? ''} · ${r['size'] ?? ''} · Fragile: ${r['fragile'] ?? ''}'),
                Text('Estimated road distance: ${r['estimatedKm']} km'),
                Text('Estimated fee: D${r['estimatedGmd']}'),
                SpectrumPaymentPreview(
                  estimatedFee: r['estimatedGmd'] is num ? r['estimatedGmd'] as num : null,
                  timing: r['paymentTimingPreference']?.toString(),
                  method: r['paymentMethodPreference']?.toString(),
                  provisional: r['provisional'] == true,
                ),
                Text('Status: ${r['status'] ?? LocalRequestService.stages.first}', style: const TextStyle(fontWeight: FontWeight.bold)),
                if (r['provisional'] == true) const Text('Provisional estimate; revised fare requires customer approval.'),
                const SizedBox(height: 10),
              ],
            )));
          },
        );
      },
    ),
  );
}

class DeliveryStageVisual {
  static const colors = <Color>[
    Color(0xFFB42318), Color(0xFFA34A16), Color(0xFF806000),
    Color(0xFF1656A0), Color(0xFF087F80), Color(0xFF187344),
  ];
  static const backgrounds = <Color>[
    Color(0xFFFFE1E1), Color(0xFFFFE4D0), Color(0xFFFFF1B8),
    Color(0xFFDCEBFF), Color(0xFFD6F4F1), Color(0xFFD9F3E3),
  ];
  static const icons = <IconData>[
    Icons.assignment_outlined, Icons.person_pin_circle_outlined,
    Icons.navigation_outlined, Icons.inventory_2_outlined,
    Icons.local_shipping_outlined, Icons.task_alt,
  ];
  static int indexOf(String? status) {
    final index = LocalRequestService.stages.indexOf(status ?? '');
    return index < 0 ? 0 : index;
  }
}


bool deliveryInPeriod(DateTime? dt, String period, DateTimeRange? custom) {
  if (dt == null) return false;
  final now = DateTime.now();
  final today = DateTime(now.year, now.month, now.day);
  if (period == 'All') return true;
  if (period == 'Last 24 hours') return !dt.isBefore(now.subtract(const Duration(hours: 24))) && !dt.isAfter(now);
  DateTime from = today;
  DateTime until = today.add(const Duration(days: 1));
  switch (period) {
    case 'Past 7 days': from = today.subtract(const Duration(days: 6)); break;
    case 'This week': from = today.subtract(Duration(days: now.weekday - 1)); break;
    case 'This month': from = DateTime(now.year, now.month); break;
    case 'This year': from = DateTime(now.year); break;
    case 'Custom':
      if (custom == null) return false;
      from = DateTime(custom.start.year, custom.start.month, custom.start.day);
      until = DateTime(custom.end.year, custom.end.month, custom.end.day).add(const Duration(days: 1));
      break;
  }
  return !dt.isBefore(from) && dt.isBefore(until);
}
const deliveryPeriodOptions = <String>[
  'All', 'Last 24 hours', 'Today', 'Past 7 days', 'This week', 'This month', 'This year', 'Custom'
];

class RiderDashboardPage extends StatefulWidget {
  const RiderDashboardPage({super.key, this.embedded = false});
  /// True when shown as a tab inside the SmileYobu Rider hub.
  final bool embedded;
  @override State<RiderDashboardPage> createState() => _RiderDashboardPageState();
}
class _RiderDashboardPageState extends State<RiderDashboardPage> {
  late Future<List<Map<String, dynamic>>> future;
  String period = 'Today';
  DateTimeRange? custom;
  @override void initState() { super.initState(); refresh(); LocalRequestService.changes.addListener(_changed); }
  void _changed() { if (mounted) setState(refresh); }
  @override void dispose() { LocalRequestService.changes.removeListener(_changed); super.dispose(); }
  void refresh() => future = LocalRequestService.recent();
  bool inPeriod(Map<String,dynamic> r, String key) =>
    deliveryInPeriod(DateTime.tryParse('${r[key] ?? ''}')?.toLocal(), period, custom);
  @override Widget build(BuildContext context) {
    final page = _page(context);
    return widget.embedded ? page.body! : page;
  }

  Scaffold _page(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('SmileYobu Rider'), actions: [
      IconButton(onPressed: () => setState(refresh), icon: const Icon(Icons.refresh), tooltip: 'Refresh')]),
    body: FutureBuilder<List<Map<String,dynamic>>>(future: future, builder: (context, snap) {
      if (snap.hasError) return Center(child: Text('${snap.error}'));
      if (!snap.hasData) return const Center(child: CircularProgressIndicator());
      final all = snap.data!;
      // Requests handled by automatic dispatch are answered in the SmileYobu Rider hub.
      final offers = all.where((r) => (r['status'] ?? LocalRequestService.stages.first) == LocalRequestService.stages.first && r['offerDecision'] == null && r['dispatch'] == null && r['cancelled'] != true).toList();
      final active = all.where((r) => (r['offerDecision'] == 'accepted' || LocalRequestService.stages.indexOf('${r['status'] ?? LocalRequestService.stages.first}') > 0) && r['riderReleased'] != true && r['status'] != LocalRequestService.stages.last).toList();
      final accepted = all.where((r) => (r['offerDecision'] == 'accepted' || (r['offerDecision'] == null && LocalRequestService.stages.indexOf('${r['status'] ?? LocalRequestService.stages.first}') > 0))).toList();
      final rejected = all.where((r) => r['offerDecision'] == 'rejected').toList();
      final completed = all.where((r) => r['status'] == LocalRequestService.stages.last).toList();
      final issues = all.where((r) {
        if (r['stageIssue'] is! Map) return false;
        return true;
      }).toList();
      Widget tile(String label, int count, IconData icon, Color fg, Color bg, VoidCallback action) =>
        Card(color: bg, child: InkWell(onTap: action, child: Padding(padding: const EdgeInsets.all(12), child: Column(
          crossAxisAlignment: CrossAxisAlignment.start, mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [Icon(icon,color:fg,size:24),Text('$count',style: TextStyle(color:fg,fontSize:25,fontWeight:FontWeight.bold)),
          Text(label,maxLines:1,overflow:TextOverflow.ellipsis,style:TextStyle(color:fg,fontWeight:FontWeight.bold,fontSize:14))]))));
      void open(String title, List<Map<String,dynamic>> items, {bool pending = false}) async {
        await Navigator.push(context, MaterialPageRoute(builder: (_) => RiderRecordsPage(title:title, records:items, pending:pending)));
        if (mounted) setState(refresh);
      }
      return ListView(padding: const EdgeInsets.all(16), children: [
        const Text('Performance overview',style:TextStyle(fontSize:21,fontWeight:FontWeight.bold)),
        DropdownButton<String>(value:period, items:deliveryPeriodOptions.map((p)=>DropdownMenuItem(value:p,child:Text(p))).toList(),
          onChanged:(v) async { if(v == null)return; if(v == 'Custom') {
            final range=await showDateRangePicker(context:context,firstDate:DateTime(2020),lastDate:DateTime.now(),initialDateRange:custom);
            if(range == null)return; custom=range;
          } setState(()=>period=v); }),
        GridView(shrinkWrap:true,physics:const NeverScrollableScrollPhysics(),
          gridDelegate:SliverGridDelegateWithFixedCrossAxisCount(crossAxisCount:2,
            mainAxisSpacing:8,crossAxisSpacing:8,mainAxisExtent:spectrumTileHeight(context)),children:[
          tile('Available Offers',offers.length,Icons.inbox_outlined,const Color(0xFF806000),const Color(0xFFFFF1B8),()=>open('Delivery Offers',offers,pending:true)),
          tile('Accepted',accepted.where((r)=>inPeriod(r,r['acceptedAt'] == null ? 'createdAt' : 'acceptedAt')).length,Icons.check_circle_outline,const Color(0xFF1656A0),const Color(0xFFDCEBFF),()=>open('Accepted',accepted)),
          tile('Rejected',rejected.where((r)=>inPeriod(r,'rejectedAt')).length,Icons.cancel_outlined,const Color(0xFFB42318),const Color(0xFFFFE1E1),()=>open('Rejected',rejected)),
          tile('Completed',completed.where((r)=>inPeriod(r,r['completedAt'] == null ? 'createdAt' : 'completedAt')).length,Icons.inventory_2_outlined,const Color(0xFF187344),const Color(0xFFD9F3E3),()=>open('Completed',completed)),
          tile('Reported Issues',issues.where((r)=>inPeriod({...r,'issueReportedAt':(r['stageIssue'] as Map)['reportedAt'] ?? r['createdAt']},'issueReportedAt')).length,Icons.warning_amber_rounded,const Color(0xFF912018),const Color(0xFFFFD7D7),()=>open('Reported Issues',issues)),
        ]),
        const SizedBox(height:12),
        // Light card in both themes, so its text is always dark.
        Card(color:const Color(0xFFE1E8FF),child:DefaultTextStyle.merge(style:const TextStyle(color:Color(0xFF1B2A4A)),
          child:Padding(padding:const EdgeInsets.all(16),child:Column(crossAxisAlignment:CrossAxisAlignment.start,children:[
          Row(children:[const Icon(Icons.navigation,color:Color(0xFF264B99)),const SizedBox(width:8),const Expanded(child:Text('Current Delivery',style:TextStyle(fontWeight:FontWeight.bold,color:Color(0xFF264B99)))),
            Text('${active.length}',style:const TextStyle(fontSize:28,fontWeight:FontWeight.bold,color:Color(0xFF264B99)))]),
          if(active.isNotEmpty)...[
            const SizedBox(height:8),
            Text(active.first['stageIssue'] != null ? 'Paused — Stage ${DeliveryStageVisual.indexOf(active.first['status'] as String?)+1} of 6' :
              'Stage ${DeliveryStageVisual.indexOf(active.first['status'] as String?)+1} of 6 — ${active.first['status']}',style:const TextStyle(fontWeight:FontWeight.bold)),
            Text('${active.first['reference'] ?? ''}'),
            if (active.first['stageIssue'] is Map) Text('Issue: ${(active.first['stageIssue'] as Map)['reason'] ?? 'Reported'}', style: const TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.w600)),
            FilledButton(onPressed:() async {await Navigator.push(context,MaterialPageRoute(builder:(_)=>RiderDemo(savedPreview:active.first)));if(mounted)setState(refresh);},child:const Text('Continue Delivery')),
          ] else const Text('No current delivery. You are available for an offer.'),
          if(active.length > 1) Text('${active.length} deliveries are active on this device (up to 3 are allowed on a compatible route). Open the SmileYobu Rider hub to see them in route order.'),
        ])))),

      ]);
    }),
  );
}

class DeliveryRecordDetails extends StatelessWidget {
  const DeliveryRecordDetails({super.key, required this.record});
  final Map<String, dynamic> record;
  @override Widget build(BuildContext context) {
    final r = record;
    String show(String key) {
      final value = r[key];
      if (value == null || '$value'.trim().isEmpty) return 'Not recorded';
      if (value is List) return value.isEmpty ? 'Not recorded' : value.join(', ');
      return '$value';
    }
    String when(String key) {
      final d = DateTime.tryParse('${r[key] ?? ''}')?.toLocal();
      if (d == null) return 'Not recorded';
      String two(int n) => n.toString().padLeft(2, '0');
      return '${d.year}-${two(d.month)}-${two(d.day)} ${two(d.hour)}:${two(d.minute)}';
    }
    Widget line(String title, String value) => Padding(padding: const EdgeInsets.symmetric(vertical: 7),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(title, style: Theme.of(context).textTheme.labelMedium),
        SelectableText(value, style: Theme.of(context).textTheme.bodyLarge),
      ]));
    final issue = r['stageIssue'] is Map ? Map<String,dynamic>.from(r['stageIssue'] as Map) : null;
    return Scaffold(appBar: AppBar(title: const Text('Delivery details')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        SelectableText(show('reference'), style: Theme.of(context).textTheme.titleLarge),
        line('Delivery status', show('status')),
        line('Offer decision', show('offerDecision')),
        if (r['rejectionReason'] != null) line('Rejection reason', show('rejectionReason')),
        if (issue != null) line('Reported issue', '${issue['reason'] ?? 'Not recorded'}'),
        const Divider(),
        line('Sender / pickup location', show('pickup')),
        line('Sender name', show('senderName')),
        line('Sender phone(s)', show('senderPhones')),
        line('Receiver / destination location', show('destination')),
        line('Receiver name', show('recipientName')),
        line('Receiver phone(s)', show('recipientPhones')),
        const Divider(),
        line('Package category', show('parcelCategory')),
        line('Description', show('parcelDescription')),
        line('Package size', show('size')),
        line('Fragile', show('fragile')),
        line('Estimated road distance', r['estimatedKm'] == null ? 'Not recorded' : '${r['estimatedKm']} km'),
        line('Actual distance travelled', r['actualDistanceKm'] == null ? 'Not measured' : '${r['actualDistanceKm']} km'),
        line('Quoted delivery fee', r['estimatedGmd'] == null ? 'Not recorded' : 'D${r['estimatedGmd']}'),
        line('Verified final amount paid', r['finalPaidGmd'] == null ? 'Not verified / not recorded' : 'D${r['finalPaidGmd']}'),
        SpectrumPaymentPreview(
          estimatedFee: r['estimatedGmd'] is num ? r['estimatedGmd'] as num : null,
          timing: r['paymentTimingPreference']?.toString(),
          method: r['paymentMethodPreference']?.toString(),
          provisional: r['provisional'] == true,
        ),
        line('Payment timing preference', show('paymentTimingPreference')),
        line('Payment method preference', show('paymentMethodPreference')),
        const Divider(),
        line('Request created', when('createdAt')),
        line('Offer accepted', when('acceptedAt')),
        line('Offer rejected', when('rejectedAt')),
        line('Package collected', when('collectedAt')),
        line('Delivery journey started', when('deliveryStartedAt')),
        line('Delivery completed', when('completedAt')),
        if (issue != null) line('Issue reported', '${issue['reportedAt'] ?? 'Not recorded'}'),
        line('Rider released', when('releasedAt')),
        const Divider(),
        Text('Activity history', style: Theme.of(context).textTheme.titleMedium),
        for (final event in (r['statusHistory'] as List? ?? const []))
          Padding(padding: const EdgeInsets.symmetric(vertical: 4), child: Text('$event')),
      ]));
  }
}

class DeliveryRecordCover extends StatelessWidget {
  const DeliveryRecordCover({super.key, required this.record});
  final Map<String, dynamic> record;

  String field(String key) {
    final v = record[key];
    if (v == null || '$v'.trim().isEmpty) return 'Not recorded';
    if (v is List) return v.isEmpty ? 'Not recorded' : v.join(', ');
    return '$v';
  }

  String when(String key) {
    final dt = DateTime.tryParse('${record[key] ?? ''}')?.toLocal();
    if (dt == null) return 'Not recorded';
    String two(int x) => x.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  @override Widget build(BuildContext context) {
    final status = field('status');
    final issue = record['stageIssue'];
    final reported = issue is Map ? DateTime.tryParse('${issue['reportedAt'] ?? ''}')?.toLocal() : null;
    final details = <String>[
      'Requested: ${when('createdAt')}',
      if (record['acceptedAt'] != null) 'Accepted: ${when('acceptedAt')}',
      if (record['rejectedAt'] != null) 'Rejected: ${when('rejectedAt')}',
      if (record['collectedAt'] != null) 'Collected: ${when('collectedAt')}',
      if (record['completedAt'] != null) 'Delivered: ${when('completedAt')}',
      if (reported != null) 'Issue reported: ${reported.year}-${reported.month.toString().padLeft(2, '0')}-${reported.day.toString().padLeft(2, '0')} ${reported.hour.toString().padLeft(2, '0')}:${reported.minute.toString().padLeft(2, '0')}',
    ];
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('${record['pickup'] ?? 'Pickup not recorded'} → ${record['destination'] ?? 'Destination not recorded'}',
        maxLines: 3, overflow: TextOverflow.ellipsis),
      const SizedBox(height: 4),
      Text(status, style: const TextStyle(fontWeight: FontWeight.w600)),
      const SizedBox(height: 4),
      Text('Sender: ${field('senderName')} · ${field('senderPhones')}',
        maxLines: 2, overflow: TextOverflow.ellipsis),
      Text('Receiver: ${field('recipientName')} · ${field('recipientPhones')}',
        maxLines: 2, overflow: TextOverflow.ellipsis),
      const SizedBox(height: 4),
      for (final detail in details) Text(detail, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

class RiderRecordsPage extends StatefulWidget {
  const RiderRecordsPage({super.key,required this.title,required this.records,this.pending=false});
  final String title;
  final List<Map<String,dynamic>> records;
  final bool pending;
  @override State<RiderRecordsPage> createState() => _RiderRecordsPageState();
}
class _RiderRecordsPageState extends State<RiderRecordsPage> {
  late String period;
  DateTimeRange? custom;
  late Future<List<Map<String,dynamic>>> future;
  @override void initState() {
    super.initState();
    period = widget.pending ? 'All' : 'Last 24 hours';
    refresh();
    LocalRequestService.changes.addListener(_changed);
  }
  void _changed() { if(mounted) setState(refresh); }
  @override void dispose() { LocalRequestService.changes.removeListener(_changed); super.dispose(); }
  void refresh() => future = LocalRequestService.recent();
  bool inPeriod(Map<String,dynamic> r) {
    if (widget.pending) return true;
    final key = switch(widget.title) {
      'Accepted' => r['acceptedAt'] == null ? 'createdAt' : 'acceptedAt',
      'Rejected' || 'Rejected Offers' => 'rejectedAt',
      'Completed' => r['completedAt'] == null ? 'createdAt' : 'completedAt',
      'Reported Issues' => 'issueReportedAt',
      'Active Deliveries' => r['acceptedAt'] == null ? 'createdAt' : 'acceptedAt',
      _ => 'createdAt',
    };
    final raw = key == 'issueReportedAt' && r['stageIssue'] is Map
      ? (r['stageIssue'] as Map)['reportedAt'] : r[key];
    return deliveryInPeriod(DateTime.tryParse('${raw ?? ''}')?.toLocal(),period,custom);
  }
  @override Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title:Text(widget.title), actions:[IconButton(onPressed:()=>setState(refresh),icon:const Icon(Icons.refresh))]),
    body:FutureBuilder<List<Map<String,dynamic>>>(future:future,builder:(context,snapshot) {
      if(snapshot.hasError)return Center(child:Text('${snapshot.error}'));
      if(!snapshot.hasData)return const Center(child:CircularProgressIndicator());
      final refs = widget.records.map((r)=>'${r['reference']}').toSet();
      final records = snapshot.data!.where((r)=>refs.contains('${r['reference']}') && inPeriod(r)).toList();
      return Column(children:[
        if(!widget.pending) Padding(padding:const EdgeInsets.symmetric(horizontal:16),child:
          DropdownButton<String>(isExpanded:true,value:period,
            items:deliveryPeriodOptions.map((v)=>DropdownMenuItem(value:v,child:Text(v))).toList(),
            onChanged:(v) async { if(v == null)return; if(v == 'Custom') {
              final range = await showDateRangePicker(context:context,firstDate:DateTime(2020),lastDate:DateTime.now(),initialDateRange:custom);
              if(!mounted || range == null)return; custom=range;
            } setState(()=>period=v); })),
        Expanded(child:records.isEmpty ? const Center(child:Text('No records for this period.'))
          : ListView.builder(itemCount:records.length,itemBuilder:(context,i) {
            final r=records[i];return Card(child:ListTile(
              title:Text('${r['reference'] ?? ''}'),
              subtitle: DeliveryRecordCover(record: r),
              trailing:const Icon(Icons.chevron_right),
              onTap:() async {
                if(widget.pending) {
                  await Navigator.push(context,MaterialPageRoute(builder:(_)=>RiderDemo(savedPreview:r)));
                } else {
                  await Navigator.push(context,MaterialPageRoute(builder:(_)=>DeliveryRecordDetails(record:r)));
                }
                if(mounted)setState(refresh);
              },
            ));
          })),
      ]);
    }),
  );
}

class DispatchPreviewPage extends StatefulWidget {
  const DispatchPreviewPage({super.key, this.embedded = false});
  /// True when shown as a tab inside SmileYobu Dispatch (no own app bar).
  final bool embedded;
  @override State<DispatchPreviewPage> createState() => _DispatchPreviewPageState();
}

class _DispatchPreviewPageState extends State<DispatchPreviewPage> {
  String period = 'Today';
  DateTimeRange? custom;
  late Future<List<Map<String, dynamic>>> recordsFuture;
  @override void initState() { super.initState(); reload(); LocalRequestService.changes.addListener(_changed); }
  void reload() => recordsFuture = LocalRequestService.recent();
  void _changed() { if(mounted) setState(reload); }
  @override void dispose() { LocalRequestService.changes.removeListener(_changed); super.dispose(); }

  @override Widget build(BuildContext context) {
    final page = _page(context);
    return widget.embedded ? page.body! : page;
  }

  Scaffold _page(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Dispatch overview'), actions: [
      IconButton(tooltip: tr('Refresh local records'), icon: const Icon(Icons.refresh),
        onPressed: () => setState(reload)),
    ]),
    body: FutureBuilder<List<Map<String, dynamic>>>(
      future: recordsFuture,
      builder: (context, snapshot) {
        if (snapshot.hasError) return Center(child: Text('Could not read saved previews: ${snapshot.error}'));
        if (!snapshot.hasData) return const Center(child: CircularProgressIndicator());
        final records = snapshot.data!;
        final groups = <List<Map<String, dynamic>>>[
          records.where((r) => r['stageIssue'] == null && r['cancelled'] != true &&
            (r['status'] ?? LocalRequestService.stages.first) == LocalRequestService.stages.first && r['offerDecision'] == null).toList(),
          records.where((r) => r['stageIssue'] == null &&
            (r['status'] ?? LocalRequestService.stages.first) != LocalRequestService.stages.first &&
            r['status'] != LocalRequestService.stages.last && r['riderReleased'] != true).toList(),
          records.where((r) => r['offerDecision'] == 'rejected').toList(),
          records.where((r) => r['stageIssue'] != null && r['riderReleased'] != true).toList(),
          records.where((r) => r['stageIssue'] == null && r['status'] == LocalRequestService.stages.last).toList(),
        ];
        bool within(Map<String,dynamic> r, int group) {
          if (group == 0 || group == 1) return true;
          final raw = group == 2 ? r['rejectedAt'] :
            group == 3 && r['stageIssue'] is Map ? (r['stageIssue'] as Map)['reportedAt'] :
            (r['completedAt'] ?? r['createdAt']);
          return deliveryInPeriod(DateTime.tryParse('${raw ?? ''}')?.toLocal(),period,custom);
        }
        final displayed = List.generate(5,(i)=>groups[i].where((r)=>within(r,i)).toList());
        const names = ['New Requests', 'Active Deliveries', 'Rejected Offers', 'Reported Issues', 'Completed'];
        const colors = [Color(0xFF806000), Color(0xFF1656A0), Color(0xFFA34A16), Color(0xFFB42318), Color(0xFF187344)];
        const backgrounds = [Color(0xFFFFF1B8), Color(0xFFDCEBFF), Color(0xFFFFE4D0), Color(0xFFFFE1E1), Color(0xFFD9F3E3)];
        const icons = [Icons.inbox_outlined, Icons.local_shipping_outlined, Icons.cancel_outlined, Icons.warning_amber_rounded, Icons.check_circle_outline];
        return ListView(padding: const EdgeInsets.all(16), children: [
          const InfoHeading('Overview', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            info: 'New Requests and Active Deliveries always show the current queue. The period filters Rejected Offers, '
                'Reported Issues and Completed. Tap a reported issue to review a rider-release action. '
                'Counts come from records on this phone.'),
          DropdownButton<String>(isExpanded: true, value: period,
            items: deliveryPeriodOptions.map((p)=>DropdownMenuItem(value:p,child:Text(p))).toList(),
            onChanged: (v) async {
              if (v == null) return;
              if (v == 'Custom') {
                final range = await showDateRangePicker(context:context,firstDate:DateTime(2020),
                  lastDate:DateTime.now(),initialDateRange:custom);
                if (!mounted || range == null) return;
                custom=range;
              }
              setState(()=>period=v);
            }),
          const SizedBox(height: 12),
          GridView.builder(
            shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: 2, crossAxisSpacing: 8, mainAxisSpacing: 8, mainAxisExtent: spectrumTileHeight(context)),
            itemCount: 5,
            itemBuilder: (context, i) => Card(
              color: backgrounds[i],
              child: InkWell(
                borderRadius: BorderRadius.circular(12),
                onTap: () async {
                  if (i != 3) {
                    await Navigator.push(context, MaterialPageRoute(builder: (_) => RiderRecordsPage(title: names[i], records: groups[i], pending: i == 0 || i == 1)));
                    if (mounted) setState(reload);
                    return;
                  }
                  await Navigator.push(context, MaterialPageRoute(
                  builder: (_) => Scaffold(
                    appBar: AppBar(title: Text(names[i])),
                    body: displayed[i].isEmpty
                      ? const Center(child: Text('No saved previews in this category.'))
                      : ListView.builder(
                          itemCount: displayed[i].length,
                          itemBuilder: (context, j) {
                            final r = displayed[i][j];
                            return ListTile(
                              leading: Icon(icons[i], color: colors[i]),
                              title: Text('${r['reference'] ?? 'Unknown reference'}'),
                              subtitle: DeliveryRecordCover(record: r),
                              onTap: () async {
                                final messenger = ScaffoldMessenger.of(context);
                                await Navigator.push(context, MaterialPageRoute(builder: (_) => DeliveryRecordDetails(record:r)));
                                if (i != 3) return;
                                if (!context.mounted) return;
                                final ref = r['reference'] as String?;
                                if (ref == null) return;
                                final custody = LocalRequestService.stages.indexOf('${r['status']}') >= 3;
                                final confirmed = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
                                  title: const Text('Release rider?'),
                                  content: Text(custody
                                    ? 'Package collection has already been recorded. Confirm verified custody transfer or return outside this prototype BEFORE releasing the rider. This local action does not transfer the package or notify anyone.'
                                    : 'Only release after confirming this issue requires reassignment. This is a local simulation; no rider is contacted.'),
                                  actions: [TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                                    FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Confirm local release'))],
                                ));
                                if (confirmed != true) return;
                                try { await LocalRequestService.releaseAfterIssue(ref); if (context.mounted) {
                                  Navigator.pop(context); setState(reload);
                                }} catch (e) { if (context.mounted) messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e)))); }
                              },
                            );
                          },
                        ),
                  ),
                )); if(mounted) setState(reload); },
                child: Padding(padding: const EdgeInsets.all(12), child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    Icon(icons[i], color: colors[i], size: 24),
                    Text('${displayed[i].length}', style: TextStyle(color: colors[i], fontSize: 25, fontWeight: FontWeight.bold)),
                    Text(names[i], maxLines: 1, overflow: TextOverflow.ellipsis, style: TextStyle(color: colors[i], fontWeight: FontWeight.bold, fontSize: 14)),
                  ],
                )),
              ),
            ),
          ),
        ]);
      },
    ),
  );
}

class RiderDemo extends StatefulWidget {
  const RiderDemo({super.key, this.savedPreview});
  final Map<String, dynamic>? savedPreview;
  @override
  State<RiderDemo> createState() => _RiderDemoState();
}

class _RiderDemoState extends State<RiderDemo> {
  static const rejectionReasons = <String>[
    'Too far from pickup',
    'Motorcycle problem',
    'Package too large for motorcycle',
    'Not available for this delivery',
    'Other',
  ];

  int riderIndex = 0;
  String status = 'offered';
  String? selectedReason;
  bool showingRejection = false;
  final otherReasonController = TextEditingController();
  final history = <String>[];
  String? savedStatus;
  bool savingStatus = false;
  String? statusError;
  Map<String, dynamic>? stageIssue;
  final issueController = TextEditingController();

  @override void initState() {
    super.initState();
    savedStatus = widget.savedPreview?['status'] as String? ?? LocalRequestService.stages.first;
    if (widget.savedPreview?['offerDecision'] == 'rejected') {
      status = 'rejected';
    } else if (savedStatus != LocalRequestService.stages.first) {
      status = 'accepted';
    }
    stageIssue = widget.savedPreview?['stageIssue'] is Map ? Map<String, dynamic>.from(widget.savedPreview!['stageIssue'] as Map) : null;
    loadCurrentStatus();
  }

  Future<void> loadCurrentStatus() async {
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference == null) return;
    final record = await LocalRequestService.byReference(reference);
    if (mounted) setState(() { savedStatus = record?['status'] as String? ?? LocalRequestService.stages.first; stageIssue = record?['stageIssue'] is Map ? Map<String, dynamic>.from(record!['stageIssue'] as Map) : null; if (savedStatus != LocalRequestService.stages.first) status = 'accepted'; });
  }

  Future<void> progressTo(String next) async {
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference == null || savingStatus) return;
    setState(() { savingStatus = true; statusError = null; });
    try {
      await LocalRequestService.advance(reference, savedStatus!, next);
      if (!mounted) return;
      setState(() { savedStatus = next; status = 'accepted'; history.add('Local preview: $next'); });
    } catch (e) {
      if (mounted) setState(() => statusError = DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => savingStatus = false);
    }
  }

  static const stageActions = <String>[
    '',
    '',
    'Start journey to pickup',
    'Confirm package collected',
    'Start delivery journey',
    'Confirm package delivered',
  ];

  static const stageInstructions = <String>[
    '', '',
    'Confirm that you are starting your journey towards the sender. Do not confirm until you are ready to depart.',
    'Confirm only after you have physically received the package from the sender.',
    'Confirm that the package is with you and you are starting the journey to the receiver.',
    'Confirm only after you have handed the package to the receiver. This marks the delivery as completed in this simulation.',
  ];

  Future<void> confirmNextStage() async {
    if (savingStatus || status != 'accepted' || stageIssue != null) return;
    final current = LocalRequestService.stages.indexOf(savedStatus ?? '');
    if (current < 0 || current >= LocalRequestService.stages.length - 1) return;
    final nextIndex = current + 1;
    final next = LocalRequestService.stages[nextIndex];
    // Payment timing is enforced separately from the payment method.
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference != null) {
      final fresh = await LocalRequestService.byReference(reference);
      if (!mounted) return;
      final isHandover = nextIndex == LocalRequestService.stages.length - 1;
      // At handover the final price is settled first, then payment is checked.
      final blocked = fresh == null || isHandover ? null : PaymentRules.blockingReason(fresh, nextIndex);
      if (blocked != null) {
        setState(() => statusError = blocked);
        return;
      }
      if (fresh?['cancelled'] == true) {
        setState(() => statusError = 'This delivery was cancelled by the customer. Do not continue.');
        return;
      }
      if (isHandover && fresh != null && FareAdjustment.isAwaiting(fresh)) {
        final a = FareAdjustment.of(fresh)!;
        setState(() => statusError = 'Waiting for the customer to approve the new price '
            '(D${(a['finalFee'] as num).toStringAsFixed(0)}, booked D${(a['bookedFee'] as num).toStringAsFixed(0)}). '
            'Ask them to open the SmileYobu app.');
        return;
      }
      setState(() => statusError = null);
      if (isHandover && fresh != null) {
        if (fresh['returnStarted'] != null) {
          setState(() => statusError = 'This package is being returned to the sender. Use "Confirm package returned to sender".');
          return;
        }
        // 1. Who received it (someone else only with the recipient's agreement).
        final handover = await askHandover(context);
        if (!mounted || handover == null) return;
        // 2. Is the rider near the drop-off pin?
        final check = await checkDropoffLocation(context, fresh);
        if (!mounted || check == null) return;
        // 3. Final price: only if the rider really is elsewhere (not a GPS problem).
        final far = (check['distanceM'] as num?) != null &&
            (check['distanceM'] as num) > DeliveryRules.dropoffToleranceMeters &&
            check['reason'] != 'Bad GPS signal';
        final pickupPin = DispatchService.pickupPoint(fresh);
        final decided = FareAdjustment.of(fresh) != null;
        if (far && decided && FareAdjustment.status(fresh) == FareAdjustment.declined) {
          setState(() => statusError = 'The customer declined the new price. Deliver to the booked location.');
          return;
        }
        if (far && !decided && pickupPin != null && check['lat'] is num && fresh['estimatedKm'] is num) {
          double? actualKm;
          try {
            actualKm = await RoutingService.roadDistanceKm(pickupPin,
              LatLng((check['lat'] as num).toDouble(), (check['lng'] as num).toDouble()));
          } catch (_) {
            actualKm = null; // No route: keep the booked price; Dispatch can review the location check.
          }
          if (!mounted) return;
          final adjustment = actualKm == null ? null : FareAdjustment.evaluate(
            bookedKm: (fresh['estimatedKm'] as num).toDouble(), actualKm: actualKm, bookedFee: PaymentRules.fee(fresh));
          if (adjustment != null) {
            await FareAdjustment.propose(reference, adjustment);
            if (!mounted) return;
            if (adjustment['status'] == FareAdjustment.awaitingCustomer) {
              setState(() => statusError = 'This location is ${adjustment['actualKm']} km by road from the pickup '
                  '(booked ${adjustment['bookedKm']} km). The new price is D${(adjustment['finalFee'] as num).toStringAsFixed(0)} '
                  '(booked D${(adjustment['bookedFee'] as num).toStringAsFixed(0)}). The customer must approve it in the app '
                  'before you hand over the package.');
              return;
            }
          }
        }
        await LocalRequestService.setFields(reference, {'handover': handover, 'dropoffCheck': check},
          history: handover['type'] == 'someone_else'
              ? 'Handed to ${handover['name']} (${handover['relationship']}), agreed by receiver via ${handover['agreedBy']}'
              : 'Handed to the receiver');
        if (!mounted) return;
        // 4. Payment of the final price must be complete before handover.
        final latest = await LocalRequestService.byReference(reference);
        if (!mounted) return;
        final unpaid = latest == null ? null : PaymentRules.blockingReason(latest, nextIndex);
        if (unpaid != null) {
          setState(() => statusError = unpaid);
          return;
        }
      }
      // 5. Proof of delivery: a photo of the parcel at handover is required.
      if (isHandover && '${fresh?['deliveryPhotoPath'] ?? ''}'.isEmpty) {
        final take = await photoGuidance(context);
        if (!mounted || !take) return;
        String? photo;
        try {
          photo = await SpectrumPhotos.takePhoto('delivery_$reference');
        } catch (e) {
          if (mounted) setState(() => statusError = 'Could not open the camera. Please try again.');
          return;
        }
        if (!mounted) return;
        if (photo == null) {
          setState(() => statusError = 'A photo of the package at handover is required before confirming delivery.');
          return;
        }
        await LocalRequestService.setFields(reference, {'deliveryPhotoPath': photo}, history: 'Proof-of-delivery photo taken');
        if (!mounted) return;
      }
    }
    if (!mounted) return;
    final approved = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: Text(stageActions[nextIndex]),
        content: Text(stageInstructions[nextIndex]),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(nextIndex == 5 ? 'Yes, package handed over' : 'Confirm this stage')),
        ],
      ),
    );
    if (!mounted || approved != true) return;
    // Recheck state after the confirmation dialog to avoid a stale transition.
    if (LocalRequestService.stages.indexOf(savedStatus ?? '') != current) return;
    await progressTo(next);
    if (mounted && reference != null && savedStatus == LocalRequestService.stages.last) {
      await showDeliveryCompleteSummary(context, reference);
    }
  }

  static const issueReasons = <int, List<String>>{
    2: ['Motorcycle problem', 'Personal emergency', 'Unable to reach pickup', 'Safety concern', 'Other – Specify'],
    3: ['Sender unavailable', 'Package not ready', 'Package differs from description', 'Unable to locate sender', 'Safety concern', 'Other – Specify'],
    4: ['Motorcycle problem', 'Package damaged', 'Safety concern', 'Personal emergency', 'Other – Specify'],
    5: ['Receiver unavailable', 'Incorrect address', 'Receiver refused package', 'Unable to contact receiver', 'Safety concern', 'Other – Specify'],
  };

  static const assistanceReasons = <String>{
    'Personal emergency', 'Safety concern', 'Package differs from description',
    'Package damaged', 'Receiver refused package',
  };

  Future<void> reportStageIssue() async {
    if (savingStatus || status != 'accepted' || stageIssue != null) return;
    final current = LocalRequestService.stages.indexOf(savedStatus ?? '');
    if (current < 1 || current >= LocalRequestService.stages.length - 1) return;
    final nextIndex = current + 1;
    String? selection;
    issueController.clear();
    final reasons = issueReasons[nextIndex] ?? ['Other – Specify'];
    final report = await showDialog<Map<String, String>>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => StatefulBuilder(
        builder: (dialogContext, updateDialog) => AlertDialog(
          title: Text('Unable to proceed: ${stageActions[nextIndex]}'),
          content: SingleChildScrollView(child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Select the reason. The delivery will pause at its current stage; nothing will be deleted.'),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                isExpanded: true,
                initialValue: selection,
                decoration: const InputDecoration(labelText: 'Reason *', border: OutlineInputBorder()),
                items: reasons.map((reason) => DropdownMenuItem(
                  value: reason, child: Text(reason, overflow: TextOverflow.ellipsis))).toList(),
                onChanged: (value) => updateDialog(() => selection = value),
              ),
              if (selection == 'Other – Specify') ...[
                const SizedBox(height: 12),
                TextField(
                  controller: issueController,
                  maxLength: 200,
                  minLines: 1, maxLines: 4,
                  onChanged: (_) => updateDialog(() {}),
                  decoration: const InputDecoration(labelText: 'Specify reason *', border: OutlineInputBorder()),
                ),
              ],
            ],
          )),
          actions: [
            TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Cancel')),
            FilledButton(
              onPressed: selection == null ||
                  (selection == 'Other – Specify' && issueController.text.trim().isEmpty)
                ? null
                : () => Navigator.pop(dialogContext, {
                    'category': selection!,
                    'reason': selection == 'Other – Specify'
                      ? issueController.text.trim() : selection!,
                  }),
              child: const Text('Review report'),
            ),
          ],
        ),
      ),
    );
    if (!mounted || report == null) return;
    final category = report['category']!;
    final reason = report['reason']!;
    final serious = assistanceReasons.contains(category);
    final approved = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Confirm unable to proceed'),
        content: Text(
          'You are reporting: $reason.\n\n'
          'Current stage: Stage ${current + 1} — $savedStatus.\n'
          'Next action: Stage ${nextIndex + 1} — ${stageActions[nextIndex]}.\n\n'
          'Confirming will pause this delivery and save the reason on this device. '
          '${serious ? 'This issue may require dispatch intervention. ' : ''}'
          'No real dispatch notification will be sent.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirm report')),
        ],
      ),
    );
    if (!mounted || approved != true || status != 'accepted' ||
        stageIssue != null || LocalRequestService.stages.indexOf(savedStatus ?? '') != current) {
      return;
    }
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference == null) return;
    setState(() { savingStatus = true; statusError = null; });
    try {
      await LocalRequestService.setStageIssue(reference, savedStatus!, reason,
        category: category, requiresAssistance: serious);
      if (!mounted) return;
      await loadCurrentStatus();
    } catch (e) {
      if (mounted) setState(() => statusError = DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => savingStatus = false);
    }
  }

  Future<void> requestDispatchAssistance() async {
    if (savingStatus || stageIssue == null) return;
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference == null) return;
    final approved = await showDialog<bool>(
      context: context, barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Record request for dispatch assistance?'),
        content: const Text('This records a request on this device only. It does not contact a dispatcher, reassign the rider, cancel the delivery, or confirm help is on the way.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Record request')),
        ],
      ),
    );
    if (!mounted || approved != true) return;
    setState(() { savingStatus = true; statusError = null; });
    try {
      await LocalRequestService.requestAssistance(reference, savedStatus!);
      if (!mounted) return;
      await loadCurrentStatus();
    } catch (e) {
      if (mounted) setState(() => statusError = DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => savingStatus = false);
    }
  }

  Future<void> clearStageIssue() async {
    if (savingStatus || stageIssue == null) return;
    final approved = await showDialog<bool>(context: context, barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Resolve reported issue?'),
        content: const Text('Only confirm if the obstacle has been resolved. The delivery will remain at its current stage.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Confirm issue resolved')),
        ],
      ));
    if (!mounted || approved != true) return;
    final reference = widget.savedPreview?['reference'] as String?;
    if (reference == null) return;
    setState(() { savingStatus = true; statusError = null; });
    try {
      await LocalRequestService.setStageIssue(reference, savedStatus!, null);
      if (mounted) setState(() => stageIssue = null);
    } catch (e) {
      if (mounted) setState(() => statusError = DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => savingStatus = false);
    }
  }

  @override
  void dispose() {
    otherReasonController.dispose();
    issueController.dispose();
    super.dispose();
  }

  String get riderName => 'Rider ${String.fromCharCode(65 + riderIndex)}';

  Future<void> rejectAndReassign(String reason) async {
    if (widget.savedPreview != null) {
      try {
        await LocalRequestService.decideOffer(widget.savedPreview!['reference'] as String, accept: false, reason: reason);
      } catch (e) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
        return;
      }
    }
    if (!mounted) return;
    setState(() {
      history.add('$riderName declined: $reason');
      showingRejection = false;
      selectedReason = null;
      otherReasonController.clear();
      status = 'rejected';
    });
  }

  void confirmRejection() {
    if (selectedReason == null) return;
    final detail = otherReasonController.text.trim();
    if (selectedReason == 'Other' && detail.isEmpty) return;
    rejectAndReassign(selectedReason == 'Other' ? 'Other: $detail' : selectedReason!);
  }

  void reset() => setState(() {
    riderIndex = 0;
    status = 'offered';
    showingRejection = false;
    selectedReason = null;
    otherReasonController.clear();
    history.clear();
    // Reset only the offer demonstration; saved delivery progress is never erased.
    if (savedStatus != LocalRequestService.stages.first) status = 'accepted';
  });

  // Standalone demonstration only. This is NOT a routed Tallinding–Brikama quote.
  // A real assignment must use the same verified quote as the customer booking.
  static const double sampleDistanceKm = 23.1;
  double get sampleFee => Pricing.fare(sampleDistanceKm);

  Widget _detailsCard() => DeliveryDetailsCard(
          pickup: widget.savedPreview == null ? 'Tallinding (Kanifing Municipality)' : '${widget.savedPreview!['pickup'] ?? 'Not provided'}',
          destination: widget.savedPreview == null ? 'Brikama (West Coast Region)' : '${widget.savedPreview!['destination'] ?? 'Not provided'}',
          parcel: widget.savedPreview == null
              ? 'Documents · Small · Fragile status not specified'
              : [
                  if ('${widget.savedPreview!['parcelCategory'] ?? ''}'.isNotEmpty) '${widget.savedPreview!['parcelCategory']}' else 'Package',
                  '${widget.savedPreview!['size'] ?? 'Not specified'}',
                  switch ('${widget.savedPreview!['fragile'] ?? ''}'.toLowerCase()) {
                    'yes' => 'Fragile',
                    'no' => 'Not fragile',
                    _ => 'Fragile status not specified',
                  },
                ].join(' · '),
          distance: widget.savedPreview == null
              ? '${sampleDistanceKm.toStringAsFixed(1)} km (sample)'
              : '${(widget.savedPreview!['estimatedKm'] as num?)?.toStringAsFixed(1) ?? 'Unavailable'} km',
          fee: widget.savedPreview == null
              ? 'D${sampleFee.toStringAsFixed(0)} (sample)'
              : 'D${(widget.savedPreview!['estimatedGmd'] as num?)?.toStringAsFixed(0) ?? 'Unavailable'}',
          note: widget.savedPreview == null
              ? 'Sample quotation for layout testing only. These figures are illustrative, not a verified route or a live customer booking.'
              : widget.savedPreview!['provisional'] == true
                  ? 'Saved provisional customer estimate. Any revised fare requires customer approval. No booking or payment has been made.'
                  : 'Saved customer estimate for simulation only. No booking or payment has been made.',
        );

  Widget _trackingCard(BuildContext context) =>
          Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              // Only the current stage is presented as an actionable task.
              Builder(builder: (context) {
                final current = LocalRequestService.stages.indexOf(savedStatus ?? '');
                final hasIssue = stageIssue != null;
                final stageColor = hasIssue ? const Color(0xFFB42318) : DeliveryStageVisual.colors[DeliveryStageVisual.indexOf(savedStatus)];
                final stageBackground = hasIssue ? const Color(0xFFFFE1E1) : DeliveryStageVisual.backgrounds[DeliveryStageVisual.indexOf(savedStatus)];
                return Container(
                  padding: const EdgeInsets.all(14),
                  decoration: BoxDecoration(
                    color: stageBackground,
                    border: Border.all(color: stageColor, width: 2),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Row(children: [
                    Icon(hasIssue ? Icons.warning_amber_rounded
                      : DeliveryStageVisual.icons[DeliveryStageVisual.indexOf(savedStatus)],
                      color: stageColor, size: 30),
                    const SizedBox(width: 12),
                    Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Text(hasIssue ? 'DELIVERY PAUSED — ISSUE REPORTED'
                          : savedStatus == LocalRequestService.stages.last ? 'COMPLETED' : 'CURRENT TASK',
                        style: Theme.of(context).textTheme.labelLarge?.copyWith(color: stageColor, fontWeight: FontWeight.bold)),
                      const SizedBox(height: 4),
                      Text(current < 0 ? 'Status unavailable' : 'Stage ${current + 1} of ${LocalRequestService.stages.length}: ${LocalRequestService.stages[current]}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold, color: stageColor)),
                    ])),
                  ]),
                );
              }),
              if (LocalRequestService.stages.indexOf(savedStatus ?? '') > 0)
                ExpansionTile(
                  key: ValueKey('completed-$savedStatus'),
                  initiallyExpanded: false,
                  title: const Text('View completed stages'),
                  children: [
                    for (var i = 0; i < LocalRequestService.stages.indexOf(savedStatus ?? ''); i++)
                      ListTile(
                        dense: true,
                        leading: Icon(DeliveryStageVisual.icons[i], color: DeliveryStageVisual.colors[i]),
                        title: Text('Stage ${i + 1}: ${LocalRequestService.stages[i]}',
                          style: TextStyle(color: DeliveryStageVisual.colors[i], fontWeight: FontWeight.w600)),
                        subtitle: const Text('Completed'),
                      ),
                  ],
                ),
              if (statusError != null) Text(statusError!, style: const TextStyle(color: Colors.red)),
              if (stageIssue != null) ...[
                const SizedBox(height: 12),
                Card(color: Theme.of(context).colorScheme.errorContainer, child: Padding(
                  padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                    const Text('PROGRESS PAUSED — RIDER REPORTED AN ISSUE', style: TextStyle(fontWeight: FontWeight.bold)),
                    const SizedBox(height: 6),
                    Text('${stageIssue!['reason'] ?? 'Reason unavailable'}'),
                    const SizedBox(height: 6),
                    Text(stageIssue!['requiresAssistance'] == true
                      ? 'May require dispatch intervention. No live dispatcher is connected.'
                      : 'Temporary issue: resume only after it has actually been resolved.'),
                    if (LocalRequestService.stages.indexOf(savedStatus ?? '') >= 3)
                      const Padding(
                        padding: EdgeInsets.only(top: 6),
                        child: Text('Package custody must remain traceable. Do not abandon or delete this request.'),
                      ),
                    const SizedBox(height: 8),
                    if (stageIssue!['assistanceRequested'] == true)
                      const Text('Dispatch assistance request recorded locally — NOT SENT.',
                        style: TextStyle(fontWeight: FontWeight.bold))
                    else
                      OutlinedButton(
                        onPressed: savingStatus ? null : requestDispatchAssistance,
                        child: const Text('Record request for dispatch assistance (demo only)'),
                      ),
                    const SizedBox(height: 8),
                    OutlinedButton(onPressed: savingStatus ? null : clearStageIssue,
                      child: const Text('Issue resolved — request confirmation')),
                  ]))),
              ],
              if (status == 'accepted' && stageIssue == null &&
                 LocalRequestService.stages.contains(savedStatus ?? '') &&
                  savedStatus != LocalRequestService.stages.last) ...[
                const SizedBox(height: 12),
                Builder(builder: (context) {
                  final next = LocalRequestService.stages.indexOf(savedStatus!) + 1;
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: DeliveryStageVisual.backgrounds[next],
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: DeliveryStageVisual.colors[next]),
                    ),
                    child: Row(children: [
                      Icon(DeliveryStageVisual.icons[next], color: DeliveryStageVisual.colors[next], size: 28),
                      const SizedBox(width: 10),
                      Expanded(child: Text(
                        'YOUR NEXT ACTION — STAGE ${next + 1}: ${stageActions[next]}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                          fontWeight: FontWeight.bold, color: DeliveryStageVisual.colors[next]),
                      )),
                    ]),
                  );
                }),
                const SizedBox(height: 6),
                Text(stageInstructions[LocalRequestService.stages.indexOf(savedStatus!) + 1]),
                const SizedBox(height: 12),
                Row(children: [
                  Expanded(child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
                    onPressed: savingStatus ? null : confirmNextStage,
                    icon: const Icon(Icons.check_circle_outline),
                    label: Text(savingStatus ? 'Saving…' : stageActions[LocalRequestService.stages.indexOf(savedStatus!) + 1],
                      textAlign: TextAlign.center),
                  )),
                  const SizedBox(width: 8),
                  Expanded(child: FilledButton.icon(
                    style: FilledButton.styleFrom(backgroundColor: Theme.of(context).colorScheme.error,
                      foregroundColor: Theme.of(context).colorScheme.onError),
                    onPressed: savingStatus ? null : reportStageIssue,
                    icon: const Icon(Icons.report_problem_outlined),
                    label: const Text('Unable to proceed', textAlign: TextAlign.center),
                  )),
                ]),
              ],
              if (savedStatus == LocalRequestService.stages.last)
                const Text('Delivery completed (simulation).'),
            ],
          )));

  List<String> _phones(Map<String, dynamic> r, String key) {
    final value = r[key];
    return value is List ? value.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : const [];
  }

  /// Accepted delivery: three tabs so the rider sees only what is needed now.
  Widget _deliveryTabs(BuildContext context, Map<String, dynamic> r) {
    final reference = '${r['reference']}';
    final stage = LocalRequestService.stages.indexOf(savedStatus ?? '');
    final toPickup = stage < 3;
    final done = savedStatus == LocalRequestService.stages.last;
    final pickup = DispatchService.pickupPoint(r), drop = DispatchService.dropPoint(r);
    final contact = toPickup ? '${r['senderName'] ?? 'the sender'}' : '${r['recipientName'] ?? 'the receiver'}';
    final phones = _phones(r, toPickup ? 'senderPhones' : 'recipientPhones');
    final expected = DeliveryOutcomes.expectedBy(r);
    Widget person(String role, String name, List<String> numbers) => ListTile(
      contentPadding: EdgeInsets.zero,
      leading: const Icon(Icons.person_outline),
      title: Text(name),
      subtitle: Text(role),
      trailing: numbers.isEmpty ? null : IconButton(tooltip: tr('Call'), icon: const Icon(Icons.call),
        onPressed: () => callNumber(context, numbers.first)),
    );
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          // Full reference; shrinks to fit if an older, longer reference is shown.
          title: FittedBox(fit: BoxFit.scaleDown, alignment: Alignment.centerLeft, child: Text(reference)),
          bottom: const TabBar(tabs: [Tab(text: 'Task'), Tab(text: 'Details'), Tab(text: 'Payment')]),
        ),
        body: TabBarView(children: [
          // TASK: where to go now and the one next action.
          ListView(padding: const EdgeInsets.all(16), children: [
            Text(done ? 'Delivery completed' : toPickup ? 'Pick up from $contact' : 'Deliver to $contact',
              style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold)),
            if (!done) Text('${toPickup ? r['pickup'] : r['destination']}'),
            if (!done && expected != null) Text('Deliver by ${DeliveryOutcomes.clock(expected)}',
              style: const TextStyle(fontWeight: FontWeight.w600)),
            if (pickup != null && drop != null) ...[
              const SizedBox(height: 10),
              OfferRouteMap(pickup: pickup, drop: drop),
            ],
            const SizedBox(height: 12),
            _trackingCard(context),
            const SizedBox(height: 8),
            RecipientAbsentPanel(reference: reference, onChanged: loadCurrentStatus),
            const SizedBox(height: 8),
            Row(children: [
              if (phones.isNotEmpty && !done) ...[
                Expanded(child: OutlinedButton.icon(
                  icon: const Icon(Icons.call),
                  label: Text(toPickup ? 'Call sender' : 'Call receiver'),
                  onPressed: () => callNumber(context, phones.first),
                )),
                const SizedBox(width: 8),
              ],
              Expanded(child: ChatButton(record: r, role: ChatService.rider)),
            ]),
          ]),
          // DETAILS: places, people, parcel.
          ListView(padding: const EdgeInsets.all(16), children: [
            _detailsCard(),
            const SizedBox(height: 8),
            Card(child: Padding(padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4), child: Column(children: [
              person('Sender', '${r['senderName'] ?? 'Not recorded'}', _phones(r, 'senderPhones')),
              person('Receiver', '${r['recipientName'] ?? 'Not recorded'}', _phones(r, 'recipientPhones')),
            ]))),
            const SizedBox(height: 8),
            ParcelInfoCard(record: r),
            ExpansionTile(title: Text('History (${history.length})'),
              children: history.isEmpty ? [const ListTile(title: Text('No events yet'))]
                : history.map((entry) => ListTile(dense: true, title: Text(entry))).toList()),
          ]),
          // PAYMENT
          ListView(padding: const EdgeInsets.all(16), children: [
            RiderPaymentPanel(reference: reference),
          ]),
        ]),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final preview = widget.savedPreview;
    if (status == 'accepted' && preview != null) return _deliveryTabs(context, preview);
    return _legacyPage(context);
  }

  Widget _legacyPage(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('SmileYobu Rider demo')),
    body: SingleChildScrollView(
      padding: const EdgeInsets.all(20),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text(status == 'accepted' ? 'Delivery Assignment' : 'New Delivery Assignment',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 6),
        Text('Offered to $riderName  •  Status: $status'),
        const SizedBox(height: 16),
        if (widget.savedPreview != null && status != 'rejected') ...[
          Text('Saved preview: ${widget.savedPreview!['reference'] ?? 'Unknown reference'}',
            style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 12),
        ],
        if (status != 'rejected') _detailsCard(),
        const SizedBox(height: 16),
        if (status == 'offered' && widget.savedPreview?['dispatch'] != null) const Card(child: Padding(padding: EdgeInsets.all(16),
          child: Text('This request is being offered automatically to one rider at a time. Riders answer it in the SmileYobu Rider hub, where the 2-minute countdown is shown.'))),
        if (status == 'offered' && !showingRejection && widget.savedPreview?['dispatch'] == null) ...[
          FilledButton(onPressed: savingStatus ? null : () async {
            final messenger = ScaffoldMessenger.of(context);
            if (widget.savedPreview != null && savedStatus == LocalRequestService.stages.first) {
              try {
                await LocalRequestService.decideOffer(widget.savedPreview!['reference'] as String, accept: true);
                if (mounted) setState(() { savedStatus = LocalRequestService.stages[1]; status = 'accepted'; });
              } catch (e) {
                if (!mounted) return;
                messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
              }
            } else if (widget.savedPreview == null) {
              setState(() => status = 'accepted');
            } else {
              setState(() => status = 'accepted');
            }
          }, child: const Text('Accept delivery')),
          OutlinedButton(onPressed: () => setState(() => showingRejection = true), child: const Text('Reject delivery')),
          TextButton(onPressed: () => rejectAndReassign('Offer timed out'), child: const Text('Simulate timeout')),
        ],
        if (status == 'offered' && showingRejection) ...[
          const Text('Why are you rejecting this delivery?', style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          DropdownButtonFormField<String>(
            key: ValueKey(riderIndex), initialValue: selectedReason,
            hint: const Text('Select a reason'), isExpanded: true,
            decoration: const InputDecoration(labelText: 'Reason for rejection', border: OutlineInputBorder()),
            items: rejectionReasons.map((reason) => DropdownMenuItem(value: reason,
              child: Text(reason, overflow: TextOverflow.ellipsis))).toList(),
            onChanged: (reason) => setState(() => selectedReason = reason),
          ),
          if (selectedReason == 'Other') ...[
            const SizedBox(height: 12),
            TextField(controller: otherReasonController, minLines: 1, maxLines: 4, maxLength: 200,
              onChanged: (_) => setState(() {}),
              decoration: const InputDecoration(labelText: 'Please specify the reason *',
                hintText: 'Briefly explain why you cannot accept', border: OutlineInputBorder())),
          ],
          const SizedBox(height: 12),
          FilledButton(onPressed: selectedReason == null ||
            (selectedReason == 'Other' && otherReasonController.text.trim().isEmpty)
              ? null : confirmRejection, child: const Text('Confirm rejection')),
          TextButton(onPressed: () => setState(() {
            showingRejection = false; selectedReason = null; otherReasonController.clear();
          }), child: const Text('Back to delivery offer')),
          const Text('After confirmation, this offer will disappear from the rider screen. The saved customer preview will not be deleted.'),
        ],
        if (status == 'rejected') const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('Offer declined. This assignment is no longer visible to this rider. The saved customer preview remains on this device.'))),
        if (status == 'accepted' && widget.savedPreview != null) ...[
          const SizedBox(height: 16),
          Text('Delivery Status Tracking', style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          _trackingCard(context),
          const SizedBox(height: 12),
          RecipientAbsentPanel(reference: '${widget.savedPreview!['reference']}', onChanged: loadCurrentStatus),
          const SizedBox(height: 8),
          RiderPaymentPanel(reference: '${widget.savedPreview!['reference']}'),
          const SizedBox(height: 8),
          ParcelInfoCard(record: widget.savedPreview!),
          const SizedBox(height: 8),
          ChatButton(record: widget.savedPreview!, role: ChatService.rider),
        ],
        if (status == 'accepted') ...[
        const SizedBox(height: 22),
        Text(
          LocalRequestService.stages.indexOf(savedStatus ?? '') >= 3 && widget.savedPreview != null
            ? 'Delivery Details' : 'Pickup Details',
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(fontWeight: FontWeight.bold)),
        const SizedBox(height: 12),
        Card(child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(LocalRequestService.stages.indexOf(savedStatus ?? '') >= 3 && widget.savedPreview != null
              ? 'DELIVERY PROGRESS' : 'ESTIMATED TIME TO PICKUP',
              style: Theme.of(context).textTheme.labelLarge),
            const SizedBox(height: 8),
            Text(
              widget.savedPreview != null && savedStatus == LocalRequestService.stages.last
                ? 'Delivery completed in this simulation'
                : widget.savedPreview != null && LocalRequestService.stages.indexOf(savedStatus ?? '') >= 4
                  ? 'Package is on the way to the receiver (simulation)'
                  : widget.savedPreview != null && LocalRequestService.stages.indexOf(savedStatus ?? '') >= 3
                    ? 'Package collected; awaiting delivery journey (simulation)'
                    : status == 'accepted' ? 'Pending live rider-to-pickup routing'
                    : 'Available after acceptance and live routing',
              style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600)),
            if (status == 'accepted') ...[
              const Divider(height: 28),
              Text('CURRENT STATUS', style: Theme.of(context).textTheme.labelLarge),
              const SizedBox(height: 8),
              Text(widget.savedPreview == null
                ? 'Accepted in this simulation only. Live navigation is not connected.'
                : savedStatus == LocalRequestService.stages.last
                  ? 'Delivered (simulation). No real delivery confirmation has been sent.'
                  : '${savedStatus ?? 'Unknown'}. This is a device-only simulation.'),
              const SizedBox(height: 8),
              const Text('Demo only: no live rider dispatch or navigation is connected.'),
            ],
          ]),
        )),
        ],
        const SizedBox(height: 16),
        if (status == 'Dispatch escalation') const Text('No further candidate rider in this demo. Manual dispatch needed.'),
        const SizedBox(height: 12),
        if (status != 'rejected') ExpansionTile(title: Text('Simulation history (${history.length})'),
          children: history.isEmpty ? [const ListTile(title: Text('No events yet'))]
            : history.map((entry) => ListTile(dense: true, title: Text(entry))).toList()),
        const SizedBox(height: 12),
        if (status != 'rejected' && widget.savedPreview == null) OutlinedButton(onPressed: reset, child: const Text('Reset demo')),
      ]),
    ),
  );
}


/// Search-as-you-type with a short debounce. Local CSV results remain available
/// if the prototype Photon endpoint is unavailable. A typed, unselected name
/// never inherits a stale coordinate from a previous selection.
class LiveSettlementPicker extends StatefulWidget {
  const LiveSettlementPicker({super.key, required this.initial, required this.onSelected, required this.onChanged,
    this.label = 'Settlement / Town / Village *', this.hint = 'Search online and offline settlements'});
  final String initial;
  final String label;
  final String hint;
  final ValueChanged<SettlementSuggestion> onSelected;
  final ValueChanged<String> onChanged;
  @override State<LiveSettlementPicker> createState() => _LiveSettlementPickerState();
}
class _LiveSettlementPickerState extends State<LiveSettlementPicker> {
  late final TextEditingController controller;
  Timer? debounce;
  int request = 0;
  bool loading = false;
  List<SettlementSuggestion> options = [];
  @override void initState() { super.initState(); controller = TextEditingController(text: widget.initial); }
  @override void dispose() { debounce?.cancel(); controller.dispose(); super.dispose(); }
  void search(String value) {
    widget.onChanged(value);
    debounce?.cancel();
    final id = ++request;
    setState(() { options = []; loading = value.trim().length >= 3; });
    if (value.trim().length < 3) return;
    debounce = Timer(const Duration(milliseconds: 450), () async {
      final results = await LiveSettlementService.search(value);
      if (!mounted || id != request) return;
      setState(() { options = results; loading = false; });
    });
  }
  @override Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
    TextField(controller: controller, onChanged: search,
      decoration: InputDecoration(labelText: widget.label, hintText: widget.hint,
        prefixIcon: const Icon(Icons.search), border: const OutlineInputBorder())),
    if (loading) const LinearProgressIndicator(),
    if (options.isNotEmpty) ConstrainedBox(constraints: const BoxConstraints(maxHeight: 220),
      child: ListView.builder(shrinkWrap: true, itemCount: options.length, itemBuilder: (context, i) {
        final r = options[i];
        return ListTile(dense: true, title: Text(r.label), subtitle: Text(r.source),
          onTap: () async { debounce?.cancel(); ++request; controller.text = r.name;
            setState(() { options = []; loading = r.point == null; });
            FocusScope.of(this.context).unfocus();
            final chosen = await r.resolve();
            if (!mounted) return;
            setState(() => loading = false);
            if (chosen == null) {
              ScaffoldMessenger.of(this.context).showSnackBar(const SnackBar(
                content: Text('Could not find that place on the map. Try again or choose it on the map.')));
              return;
            }
            widget.onSelected(chosen); });
      })),
    Row(children: [
      Text(GoogleMapsService.available ? 'Search by Google' : '© OpenStreetMap contributors',
        style: Theme.of(context).textTheme.bodySmall),
      const InfoButton('Search results are approximate reference points. Confirm the exact location on the map if you can.',
        title: 'Search results'),
    ]),
  ]);
}

/// A pickup or destination this account used before (from its deliveries on
/// this phone), grouped by place, most used first.
class RecentPlace {
  RecentPlace(this.point, this.label, this.landmarks, this.lastUsed);
  final LatLng point;
  final String label;
  final String landmarks;
  DateTime lastUsed;
  int uses = 1;

  /// The pickup of the booking that is being made.
  static LatLng? pickup;

  /// About 10 m: the same place even if the pin moved a little.
  static String keyOf(LatLng p) => '${p.latitude.toStringAsFixed(4)},${p.longitude.toStringAsFixed(4)}';
  String get key => keyOf(point);

  /// Removed places of this account on this phone: "key|time".
  static String get _hiddenKey => 'spectrum_hidden_places_v1_${DeliveryServer.currentUserId ?? 'guest'}';

  Future<void> hide() async {
    final prefs = await SharedPreferences.getInstance();
    final list = (prefs.getStringList(_hiddenKey) ?? const <String>[]).where((x) => !x.startsWith('$key|')).toList();
    await prefs.setStringList(_hiddenKey, [...list, '$key|${DateTime.now().toIso8601String()}']);
  }

  static Future<List<RecentPlace>> load({int limit = 9}) async {
    final hidden = <String, DateTime>{};
    for (final x in (await SharedPreferences.getInstance()).getStringList(_hiddenKey) ?? const <String>[]) {
      final parts = x.split('|');
      hidden[parts.first] = DateTime.tryParse(parts.last) ?? DateTime(2000);
    }
    // A booking for a customer shows the places of other such bookings, never the private ones.
    final records = (await LocalRequestService.recent()).where(DeliveryServer.isMine)
        .where((r) => DeliveryServer.isDesk(r) == DeliveryServer.deskOpen);
    final byPlace = <String, RecentPlace>{};
    for (final r in records) {
      final when = DateTime.tryParse('${r['createdAt'] ?? ''}') ?? DateTime(2000);
      for (final side in const [('pickup', 'pickupLat', 'pickupLng', 'pickupLandmarks'),
                                ('destination', 'dropLat', 'dropLng', 'destinationLandmarks')]) {
        if (side.$1 == 'pickup' && TripRules.isFollower(r)) continue; // one pickup per trip
        final lat = r[side.$2], lng = r[side.$3];
        final label = '${r[side.$1] ?? ''}'.trim();
        if (lat is! num || lng is! num || label.isEmpty) continue;
        final key = keyOf(LatLng(lat.toDouble(), lng.toDouble()));
        final known = byPlace[key];
        if (known == null) {
          byPlace[key] = RecentPlace(LatLng(lat.toDouble(), lng.toDouble()), label,
            '${r[side.$4] ?? ''}'.trim().replaceAll('null', ''), when);
        } else {
          known.uses++;
          if (when.isAfter(known.lastUsed)) known.lastUsed = when;
        }
      }
    }
    // A removed place comes back only when it is used again.
    final list = byPlace.values.where((p) => hidden[p.key] == null || p.lastUsed.isAfter(hidden[p.key]!)).toList()
      ..sort((a, b) {
        final byUses = b.uses.compareTo(a.uses);
        return byUses != 0 ? byUses : b.lastUsed.compareTo(a.lastUsed);
      });
    return list.take(limit).toList();
  }
}
