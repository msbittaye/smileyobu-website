import 'package:firebase_messaging/firebase_messaging.dart';
import 'i18n/material.dart';
import 'package:geolocator/geolocator.dart';

import 'push_service.dart';
import 'support_chat.dart' show SupportChatPage;

/// Profile: shows whether notifications and location are allowed, with a button that
/// opens the right settings page when one is off. Re-checks when the person comes back
/// to the app from Settings.
class PermissionsCard extends StatefulWidget {
  const PermissionsCard({super.key, this.rider = false, this.home = false});

  /// On Home: only shown when something is off, with a cross that hides it until the app starts again.
  final bool home;

  /// Riders need location to receive offers, so the wording is stronger for them.
  final bool rider;

  /// True while the yellow card is on Home: other yellow cards then wait (owner, 31 Dec 2026).
  static final ValueNotifier<bool> onHome = ValueNotifier(false);

  @override
  State<PermissionsCard> createState() => _PermissionsCardState();
}

enum _State { ok, ask, settings, serviceOff, unknown }

class _PermissionsCardState extends State<PermissionsCard> with WidgetsBindingObserver {
  _State notifications = _State.unknown;
  _State location = _State.unknown;
  bool checked = false;
  static bool _hidden = false;
  /// "Try again" did not help: then a person of SmileYobu has to look.
  static bool _tried = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    PushService.problem.addListener(_changed);
    _check();
  }

  @override
  void dispose() {
    PushService.problem.removeListener(_changed);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) return;
    _check();
    PushService.registerAgain();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  Future<void> _check() async {
    var n = _State.unknown;
    if (PushService.ready) {
      try {
        final s = await FirebaseMessaging.instance.getNotificationSettings();
        n = switch (s.authorizationStatus) {
          AuthorizationStatus.authorized || AuthorizationStatus.provisional => _State.ok,
          AuthorizationStatus.notDetermined => _State.ask,
          _ => _State.settings,
        };
      } catch (_) {}
    }
    var l = _State.unknown;
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        l = _State.serviceOff;
      } else {
        l = switch (await Geolocator.checkPermission()) {
          LocationPermission.always || LocationPermission.whileInUse => _State.ok,
          LocationPermission.denied => _State.ask,
          LocationPermission.deniedForever => _State.settings,
          _ => _State.unknown,
        };
      }
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      notifications = n;
      location = l;
      checked = true;
    });
  }

  Future<void> _fixNotifications() async {
    if (notifications == _State.ask) {
      await FirebaseMessaging.instance.requestPermission();
    } else {
      await Geolocator.openAppSettings();
    }
    await _check();
  }

  Future<void> _fixLocation() async {
    switch (location) {
      case _State.serviceOff:
        await Geolocator.openLocationSettings();
      case _State.ask:
        final p = await Geolocator.requestPermission();
        if (p == LocationPermission.deniedForever) await Geolocator.openAppSettings();
      default:
        await Geolocator.openAppSettings();
    }
    await _check();
  }

  @override
  Widget build(BuildContext context) {
    if (widget.home) {
      final shown = checked && !_hidden && (PushService.problem.value != null
        || [notifications, location].any((s) => s != _State.ok && s != _State.unknown));
      if (shown != PermissionsCard.onHome.value) {
        WidgetsBinding.instance.addPostFrameCallback((_) => PermissionsCard.onHome.value = shown);
      }
    }
    if (!checked || (widget.home && _hidden)) return const SizedBox.shrink();
    final rows = <Widget>[];
    if (notifications != _State.ok && notifications != _State.unknown) {
      rows.add(_row(Icons.notifications_off_outlined, 'Notifications are off',
        widget.rider
            ? 'You will miss delivery offers when the app is closed.'
            : 'You will not hear when your rider is coming or has arrived.',
        notifications == _State.ask ? 'Allow' : 'Turn on', _fixNotifications));
    }
    // Allowed, but this phone has no address for notifications: say it, instead of silence.
    final problem = PushService.problem.value;
    if (problem != null && (notifications == _State.ok || notifications == _State.unknown)) {
      rows.add(_tried
        ? _row(Icons.notifications_off_outlined, 'You do not get notifications yet.', 'Please write to us. We will help you.', 'Write to us',
            () async => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const SupportChatPage())))
        : _row(Icons.notifications_off_outlined, 'You do not get notifications yet.', 'Please tap the button.', 'Try again', () async {
            await PushService.register();
            if (PushService.problem.value != null) _tried = true;
            if (mounted) setState(() {});
          }));
    }
    if (location != _State.ok && location != _State.unknown) {
      rows.add(_row(Icons.location_off_outlined,
        location == _State.serviceOff ? 'Location is switched off' : 'Location is not allowed',
        widget.rider
            ? 'You need location to go online and receive offers.'
            : 'Needed to use your current position for pickup or drop-off.',
        location == _State.serviceOff ? 'Turn on' : (location == _State.ask ? 'Allow' : 'Settings'),
        _fixLocation));
    }
    if (rows.isEmpty && widget.home) return const SizedBox.shrink();
    if (rows.isEmpty) {
      // Everything allowed: one quiet line.
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
        child: Row(children: const [
          Icon(Icons.check_circle, size: 18, color: Color(0xFF187344)),
          SizedBox(width: 6),
          Expanded(child: Text('Notifications and location are on',
            style: TextStyle(color: Color(0xFF187344), fontWeight: FontWeight.w600))),
        ]),
      );
    }
    return Card(
      color: const Color(0xFFFFF1B8),
      child: Padding(padding: const EdgeInsets.fromLTRB(12, 8, 8, 8), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (widget.home) Row(children: [
            const Expanded(child: Text('Please keep notifications and location on while you use SmileYobu.',
              style: TextStyle(color: Color(0xFF806000), fontWeight: FontWeight.w600))),
            IconButton(tooltip: tr('Close'), color: const Color(0xFF806000), visualDensity: VisualDensity.compact,
              icon: const Icon(Icons.close, size: 20), onPressed: () => setState(() => _hidden = true)),
          ]),
          ...rows,
        ])),
    );
  }

  Widget _row(IconData icon, String title, String text, String action, Future<void> Function() onTap) {
    const fg = Color(0xFF806000);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(children: [
        Icon(icon, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: const TextStyle(fontWeight: FontWeight.bold, color: fg)),
          Text(text, style: const TextStyle(color: fg, fontSize: 13)),
        ])),
        const SizedBox(width: 8),
        FilledButton(
          style: FilledButton.styleFrom(backgroundColor: fg, foregroundColor: Colors.white,
            visualDensity: VisualDensity.compact),
          onPressed: onTap,
          child: Text(action),
        ),
      ]),
    );
  }
}
