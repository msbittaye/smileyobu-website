import 'dart:async';

import 'i18n/material.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'online_chat_page.dart';
import 'supabase/dispatch_server.dart';
import 'phone_box.dart' show PhoneRule;

String _hhmm(DateTime t) => '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
String _mmss(Duration d) =>
    '${d.inMinutes.toString().padLeft(2, '0')}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

/// Free waiting time after the rider arrives at the pickup (owner decision: 10 minutes, no charge).
const waitingMinutes = 10;

/// Reads arrival times from the server every 15 seconds and ticks a clock every second.
mixin _ArrivalClock<T extends StatefulWidget> on State<T> {
  String get deliveryId;
  DateTime? arrivedPickup, arrivedDrop;
  Duration _skew = Duration.zero; // server clock − phone clock
  Timer? _poll, _tick;

  DateTime get now => DateTime.now().add(_skew);

  /// Called after each server check (the rider screen uses it to unlock the next steps).
  void arrivalLoaded() {}

  void startClock() {
    _load();
    _poll = Timer.periodic(const Duration(seconds: 15), (_) => _load());
    _tick = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted) setState(() {}); });
  }

  Future<void> _load() async {
    try {
      final w = await DispatchServer.waiting(deliveryId);
      final serverNow = DateTime.tryParse('${w['now'] ?? ''}');
      if (!mounted) return;
      setState(() {
        if (serverNow != null) _skew = serverNow.difference(DateTime.now());
        arrivedPickup = DateTime.tryParse('${w['arrived_pickup_at'] ?? ''}')?.toLocal();
        arrivedDrop = DateTime.tryParse('${w['arrived_drop_at'] ?? ''}')?.toLocal();
      });
      arrivalLoaded();
    } catch (_) {/* keep the last values; try again in 15 s */}
  }

  @override
  void dispose() {
    _poll?.cancel();
    _tick?.cancel();
    super.dispose();
  }
}

/// Rider: "I have arrived" (only within 150 m); at the pickup then the 10-minute countdown and
/// "Sender didn't come – leave". There is no waiting time at a drop-off.
class RiderArrivalPanel extends StatefulWidget {
  const RiderArrivalPanel({super.key, required this.deliveryId, required this.atPickup, this.onChanged, this.target,
      this.onArrival});
  final String deliveryId;
  final bool atPickup;
  /// Where the rider is going: opens Google Maps navigation (live traffic, fastest road).
  final LatLng? target;
  /// Tells the rider screen when the rider has arrived (null = not yet).
  final ValueChanged<DateTime?>? onArrival;
  final VoidCallback? onChanged;
  @override
  State<RiderArrivalPanel> createState() => _RiderArrivalPanelState();
}

class _RiderArrivalPanelState extends State<RiderArrivalPanel> with _ArrivalClock<RiderArrivalPanel> {
  bool busy = false;
  /// The position is known; now the server is told.
  bool saving = false;
  @override
  String get deliveryId => widget.deliveryId;
  @override
  void initState() { super.initState(); startClock(); }
  @override
  void arrivalLoaded() => widget.onArrival?.call(widget.atPickup ? arrivedPickup : arrivedDrop);

  void _snack(String m) {
    if (mounted && m.isNotEmpty) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));
  }

  Future<void> _arrived() async {
    setState(() => busy = true);
    try {
      // Fresh GPS first; if that is slow (indoors), the last known position; the server decides.
      Position? pos;
      try {
        pos = await Geolocator.getCurrentPosition(
          locationSettings: const LocationSettings(accuracy: LocationAccuracy.high, timeLimit: Duration(seconds: 10)));
      } catch (_) {
        pos = await Geolocator.getLastKnownPosition();
      }
      if (mounted) setState(() => saving = true);
      final a = await DispatchServer.patiently(() => DispatchServer.riderArrivedAt(deliveryId, pos?.latitude, pos?.longitude));
      _snack('${a['message'] ?? ''}');
      await _load();
      widget.onChanged?.call();
    } catch (e) {
      _snack(e is TimeoutException ? 'Could not get your location. Go outside or wait a moment and try again.'
          : DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() { busy = false; saving = false; });
    }
  }

  Future<void> _noShow() async {
    final yes = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: const Text('Sender did not come?'),
      content: const Text('The booking will be cancelled free of charge and recorded as a no-show. '
          'You are then free for the next delivery.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d), child: const Text('Keep waiting')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Leave')),
      ],
    ));
    if (yes != true) return;
    setState(() => busy = true);
    try {
      final a = await DispatchServer.riderNoShow(deliveryId);
      _snack('${a['message'] ?? ''}');
      widget.onChanged?.call();
    } catch (e) {
      _snack(DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final at = widget.atPickup ? arrivedPickup : arrivedDrop;
    if (at == null) {
      final t = widget.target;
      return Padding(padding: const EdgeInsets.only(top: 10), child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          // Google Maps app: turn-by-turn with today's traffic, picks the fastest road (free for us).
          if (t != null) SizedBox(height: 44, child: FilledButton.tonalIcon(
            onPressed: () => launchUrl(
              Uri.parse('https://www.google.com/maps/dir/?api=1&destination=${t.latitude},${t.longitude}'
                  '&travelmode=two-wheeler&dir_action=navigate'),
              mode: LaunchMode.externalApplication),
            icon: const Icon(Icons.navigation_outlined),
            label: Text(widget.atPickup ? 'Navigate to the pickup' : 'Navigate to the destination'),
          )),
          if (t != null) const SizedBox(height: 8),
          // Same green as the other step buttons (Start, Parcel collected, Parcel delivered).
          SizedBox(height: 46, child: FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: Colors.green.shade700, foregroundColor: Colors.white),
            onPressed: busy ? null : _arrived,
            icon: const Icon(Icons.flag),
            label: Text(saving ? 'Saving…' : busy ? 'Checking your location…'
                : widget.atPickup ? 'I have arrived at the pickup' : 'I have arrived at the destination',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          )),
        ]));
    }
    final arrivedLine = Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(color: const Color(0xFFE5F4E4), borderRadius: BorderRadius.circular(10)),
      child: Row(children: [
        const Icon(Icons.check_circle, color: Color(0xFF187344)),
        const SizedBox(width: 8),
        Expanded(child: Text('Arrived at the ${widget.atPickup ? 'pickup' : 'destination'} · ${_hhmm(at)}',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF187344)))),
      ]),
    );
    if (!widget.atPickup) return arrivedLine;
    final until = at.add(const Duration(minutes: waitingMinutes));
    final left = until.difference(now);
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [arrivedLine, Container(
      margin: const EdgeInsets.only(top: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFE7EAF6), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          const Icon(Icons.hourglass_bottom, color: Color(0xFF1B2A4A)),
          const SizedBox(width: 8),
          Expanded(child: Text(left.isNegative
              ? 'Free waiting time is over (since ${_hhmm(until)})'
              : 'Waiting for the sender · ${_mmss(left)} left (until ${_hhmm(until)})',
            style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF1B2A4A)))),
        ]),
        if (left.isNegative) ...[
          const SizedBox(height: 8),
          OutlinedButton.icon(
            onPressed: busy ? null : _noShow,
            icon: const Icon(Icons.directions_run),
            label: const Text("Sender didn't come – leave"),
          ),
        ],
      ]),
    )]);
  }
}

/// Customer: rider arrived → quick replies for the person at that stop, otherwise who the rider is with; before arrival,
/// a warning when the rider does not seem to get closer, with "Find another rider".
class CustomerArrivalCard extends StatefulWidget {
  const CustomerArrivalCard({super.key, required this.deliveryId, required this.reference,
      required this.beforePickup, this.etaMinutes, this.arrivedAt, this.personName = '', this.personPhone = '',
      this.personIsMe = false});
  final String deliveryId, reference;
  /// When the rider arrived at the current stop (null = still on the way there).
  final DateTime? arrivedAt;
  /// Who the rider meets at the current stop, and whether that is the person using this phone.
  final String personName, personPhone;
  final bool personIsMe;
  /// Rider assigned / heading to the pickup (parcel not collected yet).
  final bool beforePickup;
  /// Current estimate to the pickup, used to spot a rider who is not getting closer.
  final int? etaMinutes;
  @override
  State<CustomerArrivalCard> createState() => _CustomerArrivalCardState();
}

class _CustomerArrivalCardState extends State<CustomerArrivalCard> with _ArrivalClock<CustomerArrivalCard> {
  int? _bestEta;
  DateTime? _bestAt;
  final note = TextEditingController();
  bool busy = false, dismissed = false;
  @override
  String get deliveryId => widget.deliveryId;
  @override
  void initState() { super.initState(); startClock(); _noteEta(); }
  @override
  void dispose() { note.dispose(); super.dispose(); }
  @override
  void didUpdateWidget(covariant CustomerArrivalCard old) { super.didUpdateWidget(old); _noteEta(); }

  /// Remembers when the estimate last got better.
  void _noteEta() {
    final e = widget.etaMinutes;
    if (e == null) return;
    if (_bestEta == null || e < _bestEta!) { _bestEta = e; _bestAt = DateTime.now(); }
  }

  bool get stuck => widget.beforePickup && widget.arrivedAt == null && !dismissed &&
      _bestAt != null && (_bestEta ?? 0) > 1 && DateTime.now().difference(_bestAt!) > const Duration(minutes: 3);

  Future<void> _reply(String text) async {
    try {
      await DispatchServer.chatSend(deliveryId, text);
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Sent: "$text"')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
  }

  Future<void> _newRider() async {
    setState(() => busy = true);
    try {
      final a = await DispatchServer.findAnotherRider(deliveryId, 'Rider not getting closer');
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${a['message'] ?? ''}')));
      setState(() => dismissed = true);
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// The person with the rider now.
  String get _person => widget.personName.trim().isEmpty ? (widget.beforePickup ? 'the sender' : 'the receiver') : widget.personName.trim();

  @override
  Widget build(BuildContext context) {
    final at = widget.arrivedAt;
    if (at != null) {
      final until = at.add(const Duration(minutes: waitingMinutes));
      final left = until.difference(now);
      final phone = widget.personPhone.trim();
      const white = TextStyle(color: Colors.white);
      void chat() => Navigator.push(context, MaterialPageRoute(builder: (_) => OnlineChatPage(
        deliveryId: deliveryId, title: 'Messages · ${widget.reference}')));
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFF3F46C8), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(widget.personIsMe
              ? (widget.beforePickup ? 'Please bring the package to the rider.' : 'Please come to the rider for your package.')
              : 'Your rider is with $_person', style: white.copyWith(fontSize: 17, fontWeight: FontWeight.bold)),
          // Free waiting time is only at the pickup.
          if (widget.beforePickup) Text(left.isNegative
              ? 'The free waiting time is over. The rider may leave and cancel free of charge.'
              : 'Free waiting time: ${_mmss(left)} (until ${_hhmm(until)})', style: white),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            // Quick answers make sense only for the person the rider is waiting for.
            if (widget.personIsMe) ...[
              for (final t in const ['On my way', 'Coming in 5 minutes', 'Please call me'])
                ActionChip(label: Text(t), onPressed: () => _reply(t)),
            ] else if (phone.isNotEmpty) ActionChip(
              avatar: const Icon(Icons.call, size: 18),
              label: Text('Call $_person'),
              onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone))),
            ),
            ActionChip(avatar: const Icon(Icons.chat_bubble_outline, size: 18), label: const Text('Message rider'), onPressed: chat),
          ]),
        ]),
      );
    }
    if (stuck) {
      return Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(12)),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const Text('Your rider seems delayed', style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Color(0xFF2B2100))),
          const Text('The arrival time has not improved for 3 minutes. You can wait, or we can find another rider (free).',
            style: TextStyle(fontSize: 15, color: Color(0xFF2B2100))),
          const SizedBox(height: 8),
          Row(children: [
            OutlinedButton(
              style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF2B2100), side: const BorderSide(color: Color(0xFF2B2100))),
              onPressed: () => setState(() => dismissed = true), child: const Text('Keep waiting')),
            const Spacer(),
            FilledButton(onPressed: busy ? null : _newRider, child: Text(busy ? 'Please wait…' : 'Find another rider')),
          ]),
        ]),
      );
    }
    if (widget.beforePickup) {
      // Like Bolt's "Any pickup notes?": goes to the rider as a chat message.
      return Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          controller: note,
          maxLength: 200,
          textCapitalization: TextCapitalization.sentences,
          decoration: InputDecoration(
            isDense: true, counterText: '',
            prefixIcon: const Icon(Icons.chat_bubble_outline),
            hintText: 'Any pickup notes? e.g. blue gate opposite the mosque',
            border: const OutlineInputBorder(),
            suffixIcon: IconButton(icon: const Icon(Icons.send), onPressed: () async {
              final text = note.text.trim();
              if (text.isEmpty) return;
              await _reply('Pickup note: $text');
              note.clear();
            }),
          ),
        ),
      );
    }
    return const SizedBox.shrink();
  }
}
