import 'dart:async';

import 'i18n/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'finance_widgets.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';

/// Opens the Modem Pay page for a delivery (booking, "Pay now" buttons, payment change).
class OnlinePay {
  static Future<bool> open(BuildContext context, String deliveryId, {bool secondTry = false}) async {
    try {
      final r = await DispatchServer.startPayment(deliveryId, secondTry: secondTry);
      await launchUrl(Uri.parse('${r['link']}'), mode: LaunchMode.inAppBrowserView);
      return true;
    } catch (e) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
      }
      return false;
    }
  }
}

/// Several drop-offs: the whole trip is paid on drop-off 1 (the server says which one that is).
String tripPaymentId(Map<String, dynamic>? payment, String deliveryId) {
  final trip = payment?['trip'];
  return trip is Map && trip['lead_id'] != null ? '${trip['lead_id']}' : deliveryId;
}

/// Big, always-visible reminder while an online payment is still to be made:
/// "Pay D640 now". Hidden for cash, when paid, cancelled, delivered or a new price awaits approval.
class PayNowBar extends StatefulWidget {
  const PayNowBar({super.key, required this.deliveryId, this.compact = false});
  final String deliveryId;
  final bool compact;
  @override
  State<PayNowBar> createState() => _PayNowBarState();
}

class _PayNowBarState extends State<PayNowBar> with WidgetsBindingObserver {
  Map<String, dynamic>? p;
  String get _payId => tripPaymentId(p, widget.deliveryId);
  bool busy = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    timer = Timer.periodic(const Duration(seconds: 12), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    try {
      final r = await DispatchServer.customerPayment(widget.deliveryId);
      if (mounted) setState(() => p = r);
    } catch (_) {}
  }

  @override
  Widget build(BuildContext context) {
    final r = p;
    if (r == null) return const SizedBox.shrink();
    final method = '${r['method'] ?? ''}';
    final amount = (r['amount'] as num?) ?? 0;
    final fare = r['fare'] is Map ? r['fare'] as Map : const {};
    final show = method.isNotEmpty && method != 'Cash' && r['payment_status'] != 'paid' && amount > 0 &&
        r['status'] != 'cancelled' && r['status'] != 'delivered' && r['refund_status'] == null &&
        fare['status'] != 'awaiting_customer';
    if (!show) return const SizedBox.shrink();
    final attempt = r['attempt'] is Map ? r['attempt'] as Map : const {};
    final pending = attempt['status'] == 'pending';
    return Padding(
      padding: EdgeInsets.symmetric(vertical: widget.compact ? 0 : 8),
      child: SizedBox(
        height: widget.compact ? 46 : 54,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(
            backgroundColor: const Color(0xFFF59E0B), foregroundColor: const Color(0xFF1B2A4A),
            textStyle: TextStyle(fontSize: widget.compact ? 16 : 18, fontWeight: FontWeight.w800),
            shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(widget.compact ? 0 : 14))),
          onPressed: busy ? null : () async {
            setState(() => busy = true);
            await OnlinePay.open(context, _payId);
            if (mounted) setState(() => busy = false);
          },
          icon: const Icon(Icons.lock_outline),
          label: Text(busy ? 'Opening the payment page…'
              : pending ? 'Finish paying ${gmd(amount)}' : 'Pay ${gmd(amount)} now'),
        ),
      ),
    );
  }
}

/// Customer: pay a Mobile Money / Bank Card delivery through Modem Pay, see it marked
/// paid automatically, and see the refund after a cancellation. Hidden for cash.
class PayOnlineCard extends StatefulWidget {
  const PayOnlineCard({super.key, required this.deliveryId});
  final String deliveryId;
  @override
  State<PayOnlineCard> createState() => _PayOnlineCardState();
}

class _PayOnlineCardState extends State<PayOnlineCard> with WidgetsBindingObserver {
  Map<String, dynamic>? p;
  String get _payId => tripPaymentId(p, widget.deliveryId);
  bool busy = false, waiting = false;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _load();
    // Every 6 s while waiting for Modem Pay, otherwise every 18 s (e.g. after a payment change).
    var tick = 0;
    timer = Timer.periodic(const Duration(seconds: 6), (_) { if (waiting || ++tick % 3 == 0) _load(); });
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Back from the checkout page: look again straight away.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _load();
  }

  Future<void> _load() async {
    // While waiting, ask the server to check with Modem Pay too (in case the webhook is late).
    if (waiting && p?['payment_status'] != 'paid' && p?['refund_status'] == null) {
      await DispatchServer.checkPayment(_payId);
    }
    try {
      final r = await DispatchServer.customerPayment(widget.deliveryId);
      if (!mounted) return;
      final nowPaid = r['payment_status'] == 'paid' && p?['payment_status'] != 'paid' && waiting;
      if (nowPaid) {
        try { await closeInAppWebView(); } catch (_) {}
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Payment confirmed. Thank you!')));
        }
        if (!mounted) return;
      }
      setState(() {
        p = r;
        final attempt = r['attempt'];
        waiting = (r['payment_status'] != 'paid' && attempt is Map && attempt['status'] == 'pending')
            || r['refund_status'] == 'requested';
      });
    } catch (_) {}
  }

  Future<void> _pay() async {
    setState(() => busy = true);
    final opened = await OnlinePay.open(context, _payId);
    if (mounted) setState(() { busy = false; if (opened) waiting = true; });
  }

  static String _hhmm(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    return t == null ? '' : ' · ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }

  Widget _box(Color bg, Color fg, IconData icon, String title, [String? sub, Widget? action]) => Container(
    margin: const EdgeInsets.only(bottom: 10),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(10)),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        Icon(icon, color: fg),
        const SizedBox(width: 8),
        Expanded(child: Text(title, style: TextStyle(fontWeight: FontWeight.bold, color: fg))),
      ]),
      if (sub != null) Padding(padding: const EdgeInsets.only(top: 4), child: Text(sub, style: TextStyle(color: fg))),
      if (action != null) Padding(padding: const EdgeInsets.only(top: 10), child: action),
    ]),
  );

  Future<void> _decideFare(bool approve) async {
    setState(() => busy = true);
    try {
      final res = await SpectrumSupabase.client.rpc('customer_decide_fare',
          params: {'p_delivery': widget.deliveryId, 'p_approve': approve});
      if (mounted && res is Map) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${res['message'] ?? 'Saved'}')));
      }
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
      await _load();
    }
  }

  /// The recipient asked for another drop-off and the price went up: approve or decline.
  Widget? _fareQuestion(Map<String, dynamic> r) {
    final f = r['fare'] is Map ? Map<String, dynamic>.from(r['fare'] as Map) : null;
    if (f == null || f['status'] != 'awaiting_customer') return null;
    final where = f['kind'] == 'pickup' ? 'pickup' : 'drop-off';
    final moved = f['moved_km'] is num ? ' The right place is about ${f['moved_km']} km from the booked one.' : '';
    final why = f['reason'] == 'recipient_request' ? 'The receiver asked for another place.'
        : f['reason'] == 'sender_request' ? 'The sender asked for another pickup place.'
        : 'The booked $where address was not correct.';
    return _box(const Color(0xFFFFF1B8), const Color(0xFF2B2100), Icons.alt_route,
      '${where[0].toUpperCase()}${where.substring(1)} address changed – new price ${gmd((f['new_fee'] as num?) ?? 0)}',
      '$why$moved '
      'The price changes from ${gmd((f['old_fee'] as num?) ?? 0)} to ${gmd((f['new_fee'] as num?) ?? 0)}. '
      'If you decline, the rider uses the place you booked, at the booked price.',
      Row(children: [
        Expanded(child: OutlinedButton(
          style: OutlinedButton.styleFrom(foregroundColor: const Color(0xFF2B2100), side: const BorderSide(color: Color(0xFF2B2100))),
          onPressed: busy ? null : () => _decideFare(false), child: const Text('Decline'))),
        const SizedBox(width: 10),
        Expanded(child: FilledButton(onPressed: busy ? null : () => _decideFare(true), child: const Text('Approve'))),
      ]));
  }

  @override
  Widget build(BuildContext context) {
    final r = p;
    if (r == null) return const SizedBox.shrink();
    final method = '${r['method'] ?? ''}';
    if (method.isEmpty) return const SizedBox.shrink();
    final fareQuestion = _fareQuestion(r);
    if (fareQuestion != null) return fareQuestion;
    final amount = r['amount'] is num ? gmd(r['amount'] as num) : '';          // still to pay
    final total = r['total'] is num ? gmd(r['total'] as num) : amount;          // the delivery price
    final paidSoFar = (r['paid_so_far'] as num?) ?? 0;
    final changeDue = (r['change_due'] as num?) ?? 0;
    final changeNote = changeDue > 0 ? 'The price went down: SmileYobu will return the extra ${gmd(changeDue)} to you.' : null;
    if (method == 'Cash') {
      // Cash: remind the customer to have the money ready (no tips – exact amount helps the rider).
      if (r['payment_status'] == 'paid') {
        return _box(const Color(0xFFE5F4E4), const Color(0xFF187344), Icons.check_circle,
          'Cash received · $total${_hhmm(r['paid_at'])}', changeNote);
      }
      if (r['status'] == 'cancelled' || r['status'] == 'delivered') return const SizedBox.shrink();
      if (paidSoFar > 0) {
        return _box(const Color(0xFFFFF1B8), const Color(0xFF3D2E00), Icons.payments_outlined,
          'Balance to pay – $amount',
          'New price $total, already paid ${gmd(paidSoFar)}. Pay the balance to the rider at drop-off.');
      }
      final atDrop = '${r['timing']}' == 'Pay at delivery';
      return _box(const Color(0xFFFFF1B8), const Color(0xFF3D2E00), Icons.payments_outlined,
        'Cash order – prepare $amount',
        atDrop ? 'Pay the rider at drop-off, before the package is handed over. Please have the exact amount if you can.'
               : 'Pay the rider at the pickup. Please have the exact amount if you can.');
    }
    final attempt = r['attempt'] is Map ? Map<String, dynamic>.from(r['attempt'] as Map) : const <String, dynamic>{};
    final test = attempt['test_mode'] == true || '${r['paid_via'] ?? ''}'.endsWith('_test');
    final tag = test ? ' (TEST – no real money)' : '';

    final refund = '${r['refund_status'] ?? ''}';
    if (refund == 'refunded') {
      return _box(const Color(0xFFE5F4E4), const Color(0xFF187344), Icons.undo,
        'Refunded · $total${_hhmm(r['refunded_at'])}$tag', 'The money went back to the account you paid from.');
    }
    if (refund == 'requested') {
      return _box(const Color(0xFFE7EAF6), const Color(0xFF1B2A4A), Icons.hourglass_bottom,
        'Refund on its way · $total$tag', 'The delivery was cancelled, so your payment is being returned.');
    }
    if (refund == 'failed') {
      return _box(const Color(0xFFFFE8D6), const Color(0xFF7A2E0E), Icons.support_agent,
        'Refund being handled by SmileYobu', 'Our team will return your money. Message Dispatch if you have questions.');
    }
    if (r['payment_status'] == 'paid') {
      final via = '${attempt['paid_with'] ?? ''}';
      final partNote = refund == 'part_requested'
          ? 'The price went down: the difference is on its way back to the account you paid from.'
          : refund == 'part_refunded' ? 'The price went down: the difference was refunded to the account you paid from.' : null;
      return _box(const Color(0xFFE5F4E4), const Color(0xFF187344), Icons.check_circle,
        'Paid · $total${via.isEmpty ? '' : ' by ${via[0].toUpperCase()}${via.substring(1)}'}${_hhmm(r['paid_at'])}$tag',
        partNote ?? changeNote);
    }
    if (r['status'] == 'cancelled' || r['status'] == 'delivered') return const SizedBox.shrink();

    final timing = '${r['timing'] ?? ''}';
    final when = paidSoFar > 0 ? 'before the package is handed over'
        : timing == 'Pay at pickup' ? 'before the rider collects the package'
        : timing == 'Pay at delivery' ? 'before the package is handed over at drop-off' : 'now';
    return _box(const Color(0xFFFFF1B8), const Color(0xFF3D2E00), Icons.account_balance_wallet_outlined,
      paidSoFar > 0 ? 'Pay the balance $amount' : 'Pay $amount by ${method == 'Mobile Money' ? 'mobile money' : method}', waiting
          ? 'Waiting for confirmation from Modem Pay… This updates by itself once you have paid.'
          : '${paidSoFar > 0 ? 'New price $total, already paid ${gmd(paidSoFar)}. ' : ''}'
            'Pay $when ${method == 'Bank Card' ? 'with a Visa or Mastercard card' : 'with Wave, Yonna, APS, Afrimoney and more'}. '
            'It is confirmed automatically.',
      SizedBox(height: 46, child: FilledButton.icon(
        style: FilledButton.styleFrom(backgroundColor: const Color(0xFF806000), foregroundColor: Colors.white),
        onPressed: busy ? null : _pay,
        icon: const Icon(Icons.lock_outline),
        label: Text(busy ? 'Opening the payment page…' : waiting ? 'Open the payment page again' : 'Pay $amount securely'),
      )));
  }
}
