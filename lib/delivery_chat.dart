import 'dart:convert';

import 'i18n/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

import 'local_request_service.dart';
import 'phone_box.dart' show PhoneRule;

/// Delivery-specific messages between the customer and the assigned rider.
/// Stored on this device only in the preview.
class ChatService {
  static const messagesKey = 'spectrum_delivery_messages_v1';
  static const readsKey = 'spectrum_delivery_message_reads_v1';
  static const customer = 'customer';
  static const rider = 'rider';
  static const openHoursAfterDelivery = 24;
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  /// Chat opens once a rider accepts and closes 24 hours after delivery.
  static bool available(Map<String, dynamic> r, [DateTime? now]) {
    if (r['offerDecision'] != 'accepted' || r['riderReleased'] == true) return false;
    final completed = DateTime.tryParse('${r['completedAt'] ?? ''}');
    if (completed == null) return true;
    return (now ?? DateTime.now()).difference(completed).inHours < openHoursAfterDelivery;
  }

  static List<Map<String, dynamic>> _all(SharedPreferences prefs) =>
      (prefs.getStringList(messagesKey) ?? <String>[])
          .map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map))
          .toList();

  static Future<List<Map<String, dynamic>>> messages(String reference) async {
    final prefs = await SharedPreferences.getInstance();
    return _all(prefs).where((m) => m['reference'] == reference).toList();
  }

  static Future<void> send(String reference, String from, String text) async {
    final body = text.trim();
    if (body.isEmpty) return;
    if (body.length > 500) throw ArgumentError('Messages are limited to 500 characters.');
    final record = await LocalRequestService.byReference(reference);
    if (record == null || !available(record)) {
      throw StateError('Chat is open only while a rider is assigned and for 24 hours after delivery.');
    }
    final prefs = await SharedPreferences.getInstance();
    final all = prefs.getStringList(messagesKey) ?? <String>[];
    final now = DateTime.now().toIso8601String();
    all.add(jsonEncode({'reference': reference, 'from': from, 'text': body, 'at': now}));
    await prefs.setStringList(messagesKey, all.length > 5000 ? all.sublist(all.length - 5000) : all);
    await _markRead(prefs, reference, from, now);
    changes.value++;
  }

  static Future<void> _markRead(SharedPreferences prefs, String reference, String reader, String at) async {
    final raw = prefs.getString(readsKey);
    final reads = raw == null ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    reads['$reference|$reader'] = at;
    await prefs.setString(readsKey, jsonEncode(reads));
  }

  static Future<void> markRead(String reference, String reader) async {
    final prefs = await SharedPreferences.getInstance();
    await _markRead(prefs, reference, reader, DateTime.now().toIso8601String());
    changes.value++;
  }

  /// Messages from the other party that [reader] has not opened yet.
  static Future<int> unread(String reference, String reader) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(readsKey);
    final reads = raw == null ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final last = DateTime.tryParse('${reads['$reference|$reader'] ?? ''}');
    return _all(prefs).where((m) {
      if (m['reference'] != reference || m['from'] == reader) return false;
      final at = DateTime.tryParse('${m['at'] ?? ''}');
      return last == null || (at != null && at.isAfter(last));
    }).length;
  }
}

Future<void> callNumber(BuildContext context, String number) async {
  final messenger = ScaffoldMessenger.of(context);
  final cleaned = number.replaceAll(RegExp(r'[^0-9+]'), '');
  if (cleaned.isEmpty) return;
  try {
    final launched = await launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(cleaned)));
    if (!launched) messenger.showSnackBar(SnackBar(content: Text('Could not open the phone app.')));
  } catch (_) {
    messenger.showSnackBar(SnackBar(content: Text('Could not open the phone app.')));
  }
}

/// Chat button with an unread-message count.
class ChatButton extends StatefulWidget {
  const ChatButton({super.key, required this.record, required this.role});
  final Map<String, dynamic> record;
  final String role;
  @override
  State<ChatButton> createState() => _ChatButtonState();
}

class _ChatButtonState extends State<ChatButton> {
  int unread = 0;

  String get reference => '${widget.record['reference']}';

  @override
  void initState() {
    super.initState();
    ChatService.changes.addListener(_count);
    _count();
  }

  @override
  void didUpdateWidget(covariant ChatButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.record['reference'] != widget.record['reference']) _count();
  }

  @override
  void dispose() {
    ChatService.changes.removeListener(_count);
    super.dispose();
  }

  Future<void> _count() async {
    final value = await ChatService.unread(reference, widget.role);
    if (mounted && value != unread) setState(() => unread = value);
  }

  @override
  Widget build(BuildContext context) {
    if (!ChatService.available(widget.record)) return const SizedBox.shrink();
    return OutlinedButton.icon(
      icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.chat_bubble_outline)),
      label: Text(widget.role == ChatService.rider ? 'Message customer' : 'Message rider'),
      onPressed: () => Navigator.push(context, MaterialPageRoute(
        builder: (_) => DeliveryChatPage(reference: reference, role: widget.role))),
    );
  }
}

class DeliveryChatPage extends StatefulWidget {
  const DeliveryChatPage({super.key, required this.reference, required this.role});
  final String reference;
  final String role;
  @override
  State<DeliveryChatPage> createState() => _DeliveryChatPageState();
}

class _DeliveryChatPageState extends State<DeliveryChatPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  List<Map<String, dynamic>> items = const [];
  Map<String, dynamic>? record;
  bool sending = false;
  String? error;

  @override
  void initState() {
    super.initState();
    ChatService.changes.addListener(_reload);
    LocalRequestService.changes.addListener(_reload);
    _reload();
    ChatService.markRead(widget.reference, widget.role);
  }

  @override
  void dispose() {
    ChatService.changes.removeListener(_reload);
    LocalRequestService.changes.removeListener(_reload);
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _reload() async {
    final messages = await ChatService.messages(widget.reference);
    final current = await LocalRequestService.byReference(widget.reference);
    if (!mounted) return;
    setState(() { items = messages; record = current; });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  Future<void> _send() async {
    if (sending || input.text.trim().isEmpty) return;
    setState(() { sending = true; error = null; });
    try {
      await ChatService.send(widget.reference, widget.role, input.text);
      input.clear();
    } catch (e) {
      if (mounted) setState(() => error = '$e');
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  List<String> _phones(String key) {
    final value = record?[key];
    if (value is List) return value.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList();
    return const [];
  }

  String _time(String? iso) {
    final d = DateTime.tryParse(iso ?? '')?.toLocal();
    if (d == null) return '';
    return '${d.hour.toString().padLeft(2, '0')}:${d.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final isRider = widget.role == ChatService.rider;
    final r = record;
    final open = r != null && ChatService.available(r);
    final scheme = Theme.of(context).colorScheme;
    final collected = r != null && LocalRequestService.stages.indexOf('${r['status']}') >= 3;
    final senderPhones = _phones('senderPhones');
    final recipientPhones = _phones('recipientPhones');
    return Scaffold(
      appBar: AppBar(title: Text(isRider ? 'Chat with customer' : 'Chat with ${r?['assignedRiderName'] ?? 'your rider'}')),
      body: SafeArea(child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
          child: Text('Delivery ${widget.reference}', style: Theme.of(context).textTheme.labelLarge),
        ),
        if (isRider && (senderPhones.isNotEmpty || recipientPhones.isNotEmpty))
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
            child: Wrap(spacing: 8, runSpacing: 4, children: [
              if (senderPhones.isNotEmpty) ActionChip(
                avatar: const Icon(Icons.call, size: 18),
                label: Text(collected ? 'Call sender' : 'Call sender (pickup)'),
                onPressed: () => callNumber(context, senderPhones.first)),
              if (recipientPhones.isNotEmpty) ActionChip(
                avatar: const Icon(Icons.call, size: 18),
                label: const Text('Call receiver'),
                onPressed: () => callNumber(context, recipientPhones.first)),
            ]),
          ),
        if (!isRider)
          const Padding(
            padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
            child: Text('Rider phone calls will be available once riders have live accounts.'),
          ),
        const Divider(height: 1),
        Expanded(
          child: items.isEmpty
              ? const Center(child: Padding(padding: EdgeInsets.all(24),
                  child: Text('No messages yet. Use chat to explain landmarks or arrange the handover.', textAlign: TextAlign.center)))
              : ListView.builder(
                  controller: scroll,
                  padding: const EdgeInsets.all(12),
                  itemCount: items.length,
                  itemBuilder: (context, i) {
                    final m = items[i];
                    final mine = m['from'] == widget.role;
                    return Align(
                      alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                      child: Container(
                        constraints: const BoxConstraints(maxWidth: 320),
                        margin: const EdgeInsets.symmetric(vertical: 4),
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: mine ? scheme.primaryContainer : scheme.surfaceContainerHighest,
                          borderRadius: BorderRadius.circular(14),
                        ),
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Text('${m['text'] ?? ''}', style: TextStyle(color: mine ? scheme.onPrimaryContainer : scheme.onSurface)),
                          const SizedBox(height: 2),
                          Text('${m['from'] == ChatService.rider ? 'Rider' : 'Customer'} · ${_time(m['at'] as String?)}',
                            style: Theme.of(context).textTheme.bodySmall),
                        ]),
                      ),
                    );
                  },
                ),
        ),
        if (error != null) Padding(padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Text(error!, style: TextStyle(color: scheme.error))),
        if (!open)
          const Padding(padding: EdgeInsets.all(16),
            child: Text('This chat is closed. Chat is open while a rider is assigned and for 24 hours after delivery.'))
        else
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
            child: Row(children: [
              Expanded(child: TextField(
                controller: input,
                minLines: 1, maxLines: 4, maxLength: 500,
                textCapitalization: TextCapitalization.sentences,
                decoration: const InputDecoration(hintText: 'Type a message…', border: OutlineInputBorder(), counterText: ''),
              )),
              const SizedBox(width: 8),
              IconButton.filled(onPressed: sending ? null : _send, icon: const Icon(Icons.send), tooltip: 'Send'),
            ]),
          ),
      ])),
    );
  }
}
