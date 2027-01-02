import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'customer_deliveries.dart' show MyDeliveriesPage;
import 'finance_widgets.dart' show gmd;
import 'local_request_service.dart';
import 'main.dart' show Booking;
import 'online_status_line.dart' show trackingPage;
import 'phone_box.dart' show PhoneRule;
import 'request_sent_page.dart' show sendBookingAgain;
import 'supabase/delivery_server.dart';
import 'supabase/dispatch_server.dart';

/// How a customer without the app can reach us (column booked_through).
const deskChannels = {'whatsapp': 'WhatsApp', 'call': 'Phone call', 'sms': 'SMS', 'person': 'In person'};

/// " · Phone call" for a booking that Dispatch made, otherwise nothing.
String deskLabel(Map<String, dynamic> r) {
  final c = '${r['booked_through'] ?? ''}';
  return deskChannels[c] == null ? '' : ' · ${deskChannels[c]}';
}

/// Dispatch: the bookings this account made for customers, apart from its own deliveries.
class DeskBookingsPage extends StatelessWidget {
  const DeskBookingsPage({super.key});
  @override
  Widget build(BuildContext context) => const MyDeliveriesPage(desk: true);
}

/// Dispatch: book for a person who wrote or called.
class BookForCustomerButton extends StatelessWidget {
  const BookForCustomerButton({super.key});

  @override
  Widget build(BuildContext context) => SizedBox(width: double.infinity, height: 54, child: FilledButton.icon(
    onPressed: () async {
      await Navigator.push(context, MaterialPageRoute<void>(
        builder: (_) => const Booking(desk: true, accountHolderName: 'SmileYobu Dispatch')));
      DeliveryServer.deskOpen = false;
    },
    icon: const Icon(Icons.add_circle_outline),
    label: const Text('Book for a customer', style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600))));
}

/// One drop-off of the new booking.
class DeskStop {
  const DeskStop({required this.id, required this.reference, required this.name, required this.phone});
  /// Empty while the booking is still waiting for the internet.
  final String id;
  final String reference, name, phone;
}

/// After booking: send the code, the price and the live link to the sender and to each receiver.
class WhatsAppBookedPage extends StatefulWidget {
  const WhatsAppBookedPage({super.key, required this.senderName, required this.senderPhone, required this.stops,
      required this.price, required this.receiverPays, this.when, this.channel = 'whatsapp'});
  final String channel;
  final String senderName, senderPhone;
  final List<DeskStop> stops;
  final num price;
  final bool receiverPays;
  /// "Tue 29 Dec, 10:00" for a scheduled pickup.
  final String? when;
  @override
  State<WhatsAppBookedPage> createState() => _WhatsAppBookedPageState();
}

class _WhatsAppBookedPageState extends State<WhatsAppBookedPage> {
  bool busy = false;
  bool get saved => widget.stops.every((s) => s.id.isNotEmpty);
  bool get trip => widget.stops.length > 1;

  /// [stop] null = the message for the sender.
  Future<String> _text(DeskStop? stop) async {
    final answer = stop == null && trip
        ? await DispatchServer.shareTrip(widget.stops.first.id)
        : await DispatchServer.shareLink((stop ?? widget.stops.first).id);
    final url = '$trackingPage?t=${answer['token']}';
    final pickup = widget.when == null ? '' : ' Pickup: ${widget.when}.';
    if (stop != null) {
      return 'Hello ${stop.name}, ${widget.senderName} is sending you a package with SmileYobu. '
          'Delivery code: ${stop.reference}.$pickup'
          '${widget.receiverPays ? ' Please pay the rider ${gmd(widget.price)} in cash.' : ' You pay nothing.'} '
          'Follow the rider here: $url';
    }
    return 'Hello ${widget.senderName}, your SmileYobu delivery is booked. '
        '${trip ? 'Delivery codes' : 'Delivery code'}: ${widget.stops.map((s) => s.reference).join(', ')}.$pickup '
        '${widget.receiverPays ? 'The receiver pays the rider ${gmd(widget.price)} in cash.'
            : 'Please pay the rider ${gmd(widget.price)} in cash when he takes the package.'} '
        'Follow the rider here: $url';
  }

  Future<void> _again() async {
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    String? done;
    try { done = await sendBookingAgain(widget.stops.first.reference); } catch (_) {/* said below */}
    if (!mounted) return;
    setState(() => busy = false);
    if (done == null) {
      messenger.showSnackBar(const SnackBar(content: Text('Still no connection. Please check your internet.')));
      return;
    }
    final record = await LocalRequestService.byReference(done);
    if (!mounted) return;
    final old = widget.stops.first;
    Navigator.pushReplacement(context, MaterialPageRoute<void>(builder: (_) => WhatsAppBookedPage(
      senderName: widget.senderName, senderPhone: widget.senderPhone, price: widget.price, receiverPays: widget.receiverPays,
      when: widget.when, channel: widget.channel,
      stops: [DeskStop(id: '${record?['serverId'] ?? ''}', reference: done!, name: old.name, phone: old.phone)])));
  }

  Future<void> _send(DeskStop? stop, String how) async {
    if (busy) return;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final text = await _text(stop);
      if (how == 'copy') {
        await Clipboard.setData(ClipboardData(text: text));
        messenger.showSnackBar(const SnackBar(content: Text('Message copied')));
      } else {
        final phone = PhoneRule.dial(stop?.phone ?? widget.senderPhone);
        final opened = how == 'sms'
            ? await launchUrl(Uri.parse('sms:$phone?body=${Uri.encodeComponent(text)}'))
            : await launchUrl(Uri.parse('https://wa.me/${phone.replaceAll(RegExp(r'[^0-9]'), '')}?text=${Uri.encodeComponent(text)}'),
                mode: LaunchMode.externalApplication);
        if (!opened) messenger.showSnackBar(const SnackBar(content: Text('This could not be opened. Please use Copy.')));
      }
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _person(String role, String name, String phone, DeskStop? stop) => Card(child: Padding(
    padding: const EdgeInsets.all(14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('$role · $name', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      Text(phone),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 8, children: [
        // The way the customer used comes first.
        for (final how in widget.channel == 'whatsapp' ? const ['whatsapp', 'sms'] : const ['sms', 'whatsapp'])
          OutlinedButton.icon(onPressed: busy ? null : () => _send(stop, how),
            icon: Icon(how == 'sms' ? Icons.sms_outlined : Icons.chat), label: Text(how == 'sms' ? 'SMS' : 'WhatsApp')),
        OutlinedButton.icon(onPressed: busy ? null : () => _send(stop, 'copy'),
          icon: const Icon(Icons.copy), label: const Text('Copy')),
      ]),
    ])));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(saved ? 'Booked' : 'Not sent yet')),
    body: SafeArea(child: ListView(padding: const EdgeInsets.all(16), children: [
      Text(widget.stops.map((s) => s.reference).join('\n'), style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
      Text('${gmd(widget.price)} in cash · ${widget.receiverPays ? 'the receiver pays' : 'the sender pays'}'
          '${widget.when == null ? '' : '\nPickup: ${widget.when}'}'),
      const SizedBox(height: 12),
      if (!saved) const Card(color: Color(0xFFFFF1B8), child: Padding(padding: EdgeInsets.all(14), child: Text(
        'The booking could not be sent, so no rider is being looked for. It is kept on this phone. '
        'Tap "Try again". Do not book it a second time, and do not tell the customer yet that it is booked.',
        style: TextStyle(color: Color(0xFF2B2100))))),
      if (!saved) Padding(padding: const EdgeInsets.only(top: 8), child: FilledButton(
        onPressed: busy ? null : _again, child: Text(busy ? 'Sending…' : 'Try again'))),
      if (saved) ...[
        const Text('Send the code and the live link. WhatsApp or SMS opens with the text ready; you press Send. '
            'Does the person use another number? Then use Copy.'),
        const SizedBox(height: 8),
        _person('Sender', widget.senderName, widget.senderPhone, null),
        for (final s in widget.stops) _person('Receiver', s.name, s.phone, s),
      ],
      const SizedBox(height: 12),
      const Text('Questions about this delivery (for example "receiver not available") come to this Dispatch account, '
          'because it made the booking. Ask the customer and then choose under "Bookings made for customers".'),
      const SizedBox(height: 12),
      OutlinedButton(onPressed: () => Navigator.pushReplacement(context,
        MaterialPageRoute<void>(builder: (_) => const DeskBookingsPage())), child: const Text('Bookings made for customers')),
    ])),
  );
}
