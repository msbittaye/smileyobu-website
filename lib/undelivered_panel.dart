import 'dart:async';

import 'i18n/material.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'finance_widgets.dart' show gmd;
import 'location_services.dart' show RoutingService;
import 'pay_online_card.dart' show OnlinePay;
import 'supabase/dispatch_server.dart';

/// Sender: a parcel that could not be delivered. After the other stops are finished:
/// "Return it to me (full name)" or "Try again"; when it is back: "Do you have your parcel?".
class UndeliveredPanel extends StatefulWidget {
  const UndeliveredPanel({super.key, required this.stop, required this.supportPhone, this.senderName = '',
      this.senderIsMe = true, this.onChanged});
  final Map<String, dynamic> stop;
  final String supportPhone;
  /// Full name of the sender, shown in "Return it to me (…)". When somebody else is the sender of this
  /// booking the texts name that person instead of "me" / "you".
  final String senderName;
  final bool senderIsMe;
  final VoidCallback? onChanged;

  /// Is there something for the sender to do or decide about this stop?
  static bool needed(Map<String, dynamic> s) => s['can_try_again'] == true || s['phase'] == 'handed_back';

  @override
  State<UndeliveredPanel> createState() => _UndeliveredPanelState();
}

class _UndeliveredPanelState extends State<UndeliveredPanel> {
  static const ink = Color(0xFF2B2100);
  Map<String, dynamic>? quote;
  String? problem;
  bool busy = false;
  /// Went to the payment page: look with Modem Pay until it is confirmed.
  bool paying = false;
  bool chooseAgain = false;
  Timer? timer;
  int tick = 0;
  DateTime? until;

  Map<String, dynamic> get s => widget.stop;
  String get id => '${s['delivery_id']}';
  String get name => '${s['recipient_name'] ?? 'the receiver'}';
  String get _sender => widget.senderName.trim();
  /// Where the parcel goes back to: "you", or the name of the sender.
  String get _backTo => widget.senderIsMe ? 'you' : _sender.isEmpty ? 'the sender' : _sender;
  String get _returnTitle => 'Return it to ${widget.senderIsMe ? 'me' : 'sender'}${_sender.isEmpty ? '' : ' ($_sender)'}';
  bool get returning => s['phase'] == 'returning';
  bool get waitingForPayment => s['retry_method'] == 'online' && s['retry_paid'] != true && !chooseAgain;

  @override
  void initState() {
    super.initState();
    _clock();
    if (s['can_try_again'] == true) _price();
    timer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) return;
      if (paying && ++tick % 6 == 0) {
        DispatchServer.checkPayment(id).then((paid) { if (paid) widget.onChanged?.call(); });
      }
      if (until != null) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant UndeliveredPanel old) {
    super.didUpdateWidget(old);
    _clock();
    // The rider has started riding back: the price now starts from where the rider is.
    if (old.stop['phase'] != s['phase'] && s['can_try_again'] == true) _price();
  }

  @override
  void dispose() {
    timer?.cancel();
    // Paid (the card is gone): close the payment page if it is still open.
    if (paying) closeInAppWebView().catchError((Object _) {});
    super.dispose();
  }

  void _clock() {
    final left = (s['seconds_left'] as num?)?.toInt();
    until = left == null ? null : DateTime.now().add(Duration(seconds: left));
  }

  /// The server says from where to where; the road distance gives the price.
  Future<void> _price() async {
    try {
      var q = await DispatchServer.secondTryQuote(id);
      final a = q['from_lat'], b = q['from_lng'], c = q['to_lat'], d = q['to_lng'];
      if (a is num && b is num && c is num && d is num) {
        try {
          final km = await RoutingService.roadDistanceKm(
              LatLng(a.toDouble(), b.toDouble()), LatLng(c.toDouble(), d.toDouble()));
          q = await DispatchServer.secondTryQuote(id, km: km);
        } catch (_) {/* keep the server's estimate */}
      }
      if (mounted) setState(() { quote = q; problem = null; });
    } catch (e) {
      if (mounted) setState(() => problem = DispatchServer.friendly(e));
    }
  }

  void _snack(Object? text) {
    if (mounted && '${text ?? ''}'.isNotEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('$text')));
    }
  }

  Future<bool> _run(Future<Map<String, dynamic>> Function() action) async {
    if (busy) return false;
    setState(() => busy = true);
    try {
      final a = await action();
      _snack(a['message']);
      return true;
    } catch (e) {
      _snack(DispatchServer.friendly(e));
      if (s['can_try_again'] == true) _price();
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
      widget.onChanged?.call();
    }
  }

  Future<void> _tryAgain() async {
    final fee = (quote?['fee_gmd'] as num?) ?? 0;
    final how = await showModalBottomSheet<String>(context: context, showDragHandle: true, builder: (sheet) => SafeArea(child: Column(
      mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('Who pays the ${gmd(fee)} extra?',
          style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        ListTile(leading: const Icon(Icons.lock_outline), title: const Text('I pay now in the app'),
          subtitle: const Text('The rider goes as soon as it is paid'), onTap: () => Navigator.pop(sheet, 'online')),
        ListTile(leading: const Icon(Icons.payments_outlined), title: Text('$name pays cash'),
          subtitle: Text('The rider goes now and takes the cash before handing over the package. '
              'If it is not paid, the package goes back to $_backTo and you owe the extra charge.'),
          onTap: () => Navigator.pop(sheet, 'cash')),
        const SizedBox(height: 8),
      ])));
    if (how == null || !mounted) return;
    final saved = await _run(() => DispatchServer.secondTry(id, how, fee));
    if (saved && how == 'online' && mounted) await _pay();
  }

  Future<void> _pay() async {
    setState(() { busy = true; chooseAgain = false; });
    final opened = await OnlinePay.open(context, id, secondTry: true);
    if (mounted) setState(() { busy = false; paying = opened || paying; });
  }

  Future<void> _call() => launchUrl(Uri(scheme: 'tel', path: widget.supportPhone));

  Widget _box(List<Widget> children) => Container(
    margin: const EdgeInsets.only(top: 12),
    padding: const EdgeInsets.all(14),
    decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(14)),
    child: DefaultTextStyle.merge(style: const TextStyle(color: ink),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: children)),
  );

  static const _title = TextStyle(fontSize: 18, fontWeight: FontWeight.w800, color: ink);

  Widget _choice(String title, String text, VoidCallback? onTap, {bool main = false}) => Padding(
    padding: const EdgeInsets.only(top: 10),
    child: Material(
      color: Colors.white, borderRadius: BorderRadius.circular(12),
      child: InkWell(borderRadius: BorderRadius.circular(12), onTap: onTap, child: Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(borderRadius: BorderRadius.circular(12),
          border: Border.all(color: main ? const Color(0xFFF59E0B) : const Color(0xFFD0D5DD), width: main ? 2 : 1)),
        child: Row(children: [
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: ink)),
            const SizedBox(height: 2),
            Text(text, style: const TextStyle(color: ink)),
          ])),
          const Icon(Icons.chevron_right, color: ink),
        ]),
      )),
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (s['phase'] == 'handed_back') {
      return _box([
        Text(widget.senderIsMe ? 'Do you have your package for $name back?' : 'Does $_backTo have the package for $name back?', style: _title),
        Text('The rider says it is with $_backTo. Please confirm, so the delivery can be closed.'),
        const SizedBox(height: 10),
        SizedBox(height: 48, child: FilledButton(
          onPressed: busy ? null : () => _run(() => DispatchServer.confirmReturn(id)),
          child: Text(busy ? 'Saving…' : widget.senderIsMe ? 'Yes, I have it' : 'Yes, it is back', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)))),
        TextButton(onPressed: _call, child: const Text('No – call SmileYobu')),
      ]);
    }
    if (s['can_try_again'] != true) return const SizedBox.shrink();

    final left = until?.difference(DateTime.now());
    final clock = left == null || returning ? null
        : left.isNegative ? '0:00' : '${left.inMinutes}:${(left.inSeconds % 60).toString().padLeft(2, '0')}';
    final paid = (s['paid_fee_gmd'] as num?);
    final kept = paid != null ? 'The ${gmd(paid)} you paid is not refunded.'
        : 'The delivery charge of ${gmd((s['owes_gmd'] as num?) ?? 0)} still has to be paid.';

    if (waitingForPayment) {
      return _box([
        Text('Pay ${gmd((s['retry_fee_gmd'] as num?) ?? 0)} to try $name again', style: _title),
        Text(paying ? 'Waiting for the payment to be confirmed. This updates by itself.'
            : 'The rider goes there as soon as it is paid.${clock == null ? '' : ' Time left: $clock'}'),
        const SizedBox(height: 10),
        SizedBox(height: 48, child: FilledButton.icon(onPressed: busy ? null : _pay, icon: const Icon(Icons.lock_outline),
          label: Text(busy ? 'Opening the payment page…' : paying ? 'Open the payment page again' : 'Pay now'))),
        TextButton(onPressed: busy ? null : () => setState(() { chooseAgain = true; paying = false; }),
          child: const Text('Choose something else')),
      ]);
    }

    final q = quote;
    return _box([
      Text(returning ? '$name was not available. The package is on its way back to $_backTo.'
          : '$name was not available. What should we do with the package?', style: _title),
      if (clock != null) Text('Please answer within $clock. Without an answer it goes back to $_backTo.'),
      if (returning) Text('Returning it is free. $kept'),
      if (!returning) _choice(_returnTitle, 'No extra charge. $kept',
        busy ? null : () => _run(() => DispatchServer.chooseReturn(id))),
      if (q != null) _choice('Try $name again', '${gmd((q['fee_gmd'] as num?) ?? 0)} extra. $kept',
        busy ? null : _tryAgain, main: true)
      else if (problem != null) Padding(padding: const EdgeInsets.only(top: 10), child: Row(children: [
        Expanded(child: Text(problem!)), TextButton(onPressed: _price, child: const Text('Try again'))]))
      else const Padding(padding: EdgeInsets.only(top: 12), child: LinearProgressIndicator()),
    ]);
  }
}
