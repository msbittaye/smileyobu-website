import 'customer_deliveries.dart' show MyDeliveriesPage;
import 'i18n/material.dart';
import 'local_request_service.dart';
import 'online_delivery_sync.dart';
import 'supabase/delivery_server.dart';

/// Sends a booking again that did not reach the server. First looks if it did arrive after all, so that
/// nothing is booked twice. Gives the code of the booking, or null when it still did not work.
Future<String?> sendBookingAgain(String reference) async {
  await OnlineDeliverySync.restore();
  if (OnlineDeliverySync.restoreFailed) return null; // no internet
  if (!await DeliveryServer.sync(reference)) return null;
  final code = DeliveryServer.renamed[reference] ?? reference;
  final r = await LocalRequestService.byReference(code);
  if (r != null && r['serverId'] != null && DeliveryServer.isDesk(r)) {
    await DeliveryServer.markDesk('${r['serverId']}', '${r['bookedThrough']}');
  }
  return code;
}

/// After "Request a rider": one clear page instead of a window with a long text.
class RequestSentPage extends StatefulWidget {
  const RequestSentPage({super.key, required this.reference, required this.route, required this.payment, this.goods, this.when, this.dropOffs = 1});
  /// The code of the booking (a trip: of drop-off 1).
  final String reference;
  /// "Tallinding → Lamin"
  final String route;
  /// "Pay the rider D160 in cash at the pickup."
  final String payment;
  /// "Bring it to me": what the customer still does about the money for the shop.
  final String? goods;
  /// "Tue 29 Dec, 10:00" for a scheduled pickup.
  final String? when;
  final int dropOffs;
  @override
  State<RequestSentPage> createState() => _RequestSentPageState();
}

class _RequestSentPageState extends State<RequestSentPage> {
  late String reference = widget.reference;
  /// null = being looked up.
  bool? sent;
  bool busy = false;
  /// Why the server did not take it; empty = no connection.
  String problem = '';

  @override
  void initState() {
    super.initState();
    _look();
  }

  Future<void> _look() async {
    final r = await LocalRequestService.byReference(reference);
    if (!mounted) return;
    final why = '${r?['serverSyncError'] ?? ''}';
    setState(() {
      sent = !DeliveryServer.signedIn || r?['serverId'] != null;
      problem = why == 'No internet connection' || why == 'Could not save online' ? '' : why;
    });
  }

  Future<void> _again() async {
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    String? done;
    try { done = await sendBookingAgain(reference); } catch (_) {/* said below */}
    if (!mounted) return;
    setState(() {
      busy = false;
      if (done != null) { reference = done; sent = true; }
    });
    if (done == null) {
      await _look();
      messenger.showSnackBar(SnackBar(content: Text(problem.isEmpty ? 'Still no connection. Please check your internet.' : problem)));
    }
  }

  void _home() => Navigator.of(context).popUntil((route) => route.isFirst);

  void _follow() => Navigator.pushReplacement(context,
    MaterialPageRoute<void>(builder: (_) => MyDeliveriesPage(openReference: reference)));

  Widget _row(IconData icon, String text) => Padding(padding: const EdgeInsets.symmetric(vertical: 7), child: Row(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      Icon(icon, size: 22, color: const Color(0xFFB45309)),
      const SizedBox(width: 12),
      Expanded(child: Text(text, style: const TextStyle(fontSize: 16))),
    ]));

  @override
  Widget build(BuildContext context) {
    final ok = sent;
    if (ok == null) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    final scheduled = widget.when != null;
    return PopScope(canPop: false, onPopInvokedWithResult: (popped, _) { if (!popped) _home(); }, child: Scaffold(
      body: SafeArea(child: Center(child: SingleChildScrollView(padding: const EdgeInsets.all(24), child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 460),
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Icon(ok ? Icons.check_circle : Icons.cloud_off, size: 92, color: ok ? const Color(0xFF187344) : const Color(0xFFB45309)),
          const SizedBox(height: 14),
          Text(!ok ? 'Not sent yet' : scheduled ? 'Your pickup is booked' : 'Request sent',
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          Text(!ok && problem.isNotEmpty ? problem
              : !ok ? 'There is no connection. Your booking is kept on this phone. Please tap "Try again".'
              : scheduled ? 'We look for a rider shortly before that time.' : 'We are looking for a rider near you.',
            textAlign: TextAlign.center, style: const TextStyle(fontSize: 17)),
          const SizedBox(height: 20),
          Card(margin: EdgeInsets.zero, child: Padding(padding: const EdgeInsets.fromLTRB(16, 10, 16, 10), child: Column(children: [
            if (widget.when != null) _row(Icons.event, 'Pickup: ${widget.when}'),
            _row(Icons.place_outlined, widget.route),
            if (widget.dropOffs > 1) _row(Icons.format_list_numbered, '${widget.dropOffs} drop-offs with one rider'),
            _row(Icons.payments_outlined, widget.payment),
            if (widget.goods case final g?) _row(Icons.storefront, g),
            if (ok) _row(Icons.confirmation_number_outlined, 'Code: $reference'),
          ]))),
          const SizedBox(height: 24),
          SizedBox(height: 54, child: ok
            ? FilledButton(onPressed: _follow, child: const Text('Follow my delivery', style: TextStyle(fontSize: 17)))
            : FilledButton(onPressed: busy ? null : _again,
                child: Text(busy ? 'Sending…' : 'Try again', style: const TextStyle(fontSize: 17)))),
          const SizedBox(height: 8),
          TextButton(onPressed: busy ? null : _home, child: const Text('Back to Home')),
        ]),
      )))),
    ));
  }
}
