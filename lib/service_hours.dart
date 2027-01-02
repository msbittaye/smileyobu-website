import 'dart:async';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'i18n/material.dart';

/// Opening hours and phone number of SmileYobu (SQL 076). Dispatch can change the hours;
/// the times are those of The Gambia, wherever the phone is.
class ServiceHours {
  const ServiceHours({this.opens = 5 * 60, this.closes = 60, this.always = false, this.closedFrom, this.closedUntil,
    this.phone = '+220866536508', this.canCall = false});

  /// Minutes after midnight.
  final int opens, closes;
  final bool always, canCall;
  final DateTime? closedFrom, closedUntil;
  final String phone;

  static final ValueNotifier<ServiceHours> now = ValueNotifier(const ServiceHours());

  static int _minutes(Object? text, int fallback) {
    final p = '$text'.split(':');
    final h = int.tryParse(p.first), m = p.length > 1 ? int.tryParse(p[1]) : null;
    return h == null || m == null ? fallback : h * 60 + m;
  }

  static String clock(int minutes) => '${'${minutes ~/ 60}'.padLeft(2, '0')}:${'${minutes % 60}'.padLeft(2, '0')}';

  static ServiceHours read(Map<dynamic, dynamic> r) => ServiceHours(
    opens: _minutes(r['opens'], 5 * 60), closes: _minutes(r['closes'], 60), always: r['always'] == true,
    closedFrom: DateTime.tryParse('${r['closed_from']}')?.toUtc(), closedUntil: DateTime.tryParse('${r['closed_until']}')?.toUtc(),
    phone: '${r['phone'] ?? ''}'.startsWith('+') ? '${r['phone']}' : now.value.phone, canCall: r['can_call'] == true);

  /// Asks the server. Without a connection the last known hours stay.
  static Future<void> load() async {
    try {
      final r = await Supabase.instance.client.rpc('service_hours').timeout(const Duration(seconds: 6));
      if (r is! Map) return;
      now.value = read(r);
    } catch (_) {/* no connection */}
  }

  /// Open at [time]?
  bool isOpen([DateTime? time]) {
    final t = (time ?? DateTime.now()).toUtc(); // The Gambia has the time of UTC all year
    if (closedUntil != null && closedFrom != null && !t.isBefore(closedFrom!) && t.isBefore(closedUntil!)) return false;
    if (always || opens == closes) return true;
    final m = t.hour * 60 + t.minute;
    return opens < closes ? m >= opens && m < closes : m >= opens || m < closes;
  }

  /// The next moment we are open, from [time] on.
  DateTime nextOpen([DateTime? time]) {
    var t = (time ?? DateTime.now()).toUtc();
    for (var i = 0; i < 3 && !isOpen(t); i++) {
      if (closedUntil != null && closedFrom != null && !t.isBefore(closedFrom!) && t.isBefore(closedUntil!)) {
        t = closedUntil!;
        continue;
      }
      final today = DateTime.utc(t.year, t.month, t.day).add(Duration(minutes: opens));
      t = today.isAfter(t) ? today : today.add(const Duration(days: 1));
    }
    return t;
  }

  /// "05:00", or with the day when it is not within 24 hours.
  String whenOpen() {
    final at = nextOpen(), time = clock(at.hour * 60 + at.minute);
    return at.difference(DateTime.now().toUtc()).inHours < 24 ? time
        : '${'${at.day}'.padLeft(2, '0')}/${'${at.month}'.padLeft(2, '0')}/${at.year} $time';
  }

  bool get allDay => always || opens == closes;
  String get text => allDay ? 'Open day and night' : 'Every day ${clock(opens)} – ${clock(closes)}';
  String get phoneShown => phone.replaceFirstMapped(RegExp(r'^(\+220)(\d{3})(\d{3})(\d{3})$'), (m) => '${m[1]} ${m[2]} ${m[3]} ${m[4]}');
}

/// "Closed now · We open at 05:00": on Home and in the booking, only while we are closed.
class ClosedNotice extends StatefulWidget {
  const ClosedNotice({super.key, this.rider = false});
  final bool rider;
  @override
  State<ClosedNotice> createState() => _ClosedNoticeState();
}

class _ClosedNoticeState extends State<ClosedNotice> with WidgetsBindingObserver {
  Timer? timer;
  int _minutes = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    ServiceHours.load();
    // Every minute the clock, every ten minutes the server.
    timer = Timer.periodic(const Duration(minutes: 1), (_) {
      if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.paused || !mounted) return;
      if (++_minutes % 10 == 0) ServiceHours.load();
      setState(() {});
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) ServiceHours.load().then((_) { if (mounted) setState(() {}); });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<ServiceHours>(valueListenable: ServiceHours.now, builder: (_, hours, __) {
    if (hours.isOpen()) return const SizedBox.shrink();
    return Card(margin: const EdgeInsets.only(top: 10, bottom: 2), color: const Color(0xFF1B2A4A), child: ListTile(
      leading: const Icon(Icons.nightlight_round, color: Color(0xFFF59E0B), size: 32),
      title: Text('Closed now. We open at ${hours.whenOpen()}.',
        style: const TextStyle(color: Colors.white, fontSize: 17, fontWeight: FontWeight.bold)),
      subtitle: Text(widget.rider ? 'New deliveries start again then.' : 'You can already book for later.',
        style: const TextStyle(color: Color(0xFFD7DEEC)))));
  });
}
