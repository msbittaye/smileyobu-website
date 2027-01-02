import 'dart:async';

import 'package:url_launcher/url_launcher.dart';

import 'chat_ticks.dart';
import 'i18n/material.dart';
import 'dispatch_inbox.dart';
import 'help_answers.dart';
import 'reading_help.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';
import 'service_hours.dart';
import 'whatsapp_help.dart';

/// Help chat between a person (customer or rider) and the SmileYobu team. The messages are on the server (SQL 056).
class SupportChat {
  static const customer = 'customer';
  static const spectrum = 'spectrum';

  static const quickTopics = <String>[
    'Question about my delivery',
    'My package is late',
    'Payment question',
    'I want to change or cancel my booking',
    'My package is lost or damaged',
    'I need help with my account',
    'Question about riding',
    'I want to report a problem',
  ];

  static Future<List<Map<String, dynamic>>> _messages(String function, [Map<String, dynamic>? params]) async {
    final r = await SpectrumSupabase.client.rpc(function, params: params);
    return DispatchServer.listOf(r is Map ? r['messages'] : null);
  }

  /// [user] = null: my own conversation. Otherwise the team opens the conversation of that person.
  static Future<List<Map<String, dynamic>>> load(String? user) =>
      user == null ? _messages('support_chat') : _messages('dispatch_support_chat', {'p_user': user});

  static Future<List<Map<String, dynamic>>> send(String? user, String body) => user == null
      ? _messages('support_send', {'p_body': body})
      : _messages('dispatch_support_send', {'p_user': user, 'p_body': body});

  /// New answers for a person, or people waiting for the team.
  static Future<int> unread(String role) async {
    final r = role == customer
        ? await SpectrumSupabase.client.rpc('support_unread')
        : (await SpectrumSupabase.client.rpc('dispatch_inbox_counts') as Map)['support'];
    return r is num ? r.toInt() : 0;
  }
}

/// Icon button with the number of new messages. A person opens the own chat, the team opens the list.
class SupportChatButton extends StatefulWidget {
  const SupportChatButton({super.key, required this.role});
  final String role;
  @override
  State<SupportChatButton> createState() => _SupportChatButtonState();
}

class _SupportChatButtonState extends State<SupportChatButton> {
  int unread = 0;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _count();
    timer = Timer.periodic(const Duration(seconds: 45), (_) => _count());
  }

  @override
  void didUpdateWidget(SupportChatButton old) {
    super.didUpdateWidget(old);
    if (old.role != widget.role) _count();
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _count() async {
    try {
      final value = await SupportChat.unread(widget.role);
      if (mounted && value != unread) setState(() => unread = value);
    } catch (_) {/* no connection: the last number stays */}
  }

  Future<void> _open() async {
    // A new answer opens straight away; otherwise the person chooses.
    if (widget.role == SupportChat.customer && unread == 0) {
      final how = await askHowToContact(context);
      if (how == null || !mounted) return;
      if (how == 'call') {
        await launchUrl(Uri(scheme: 'tel', path: ServiceHours.now.value.phone));
        return;
      }
    }
    await Navigator.push(context, MaterialPageRoute<void>(
      builder: (_) => widget.role == SupportChat.customer ? const SupportChatPage() : const SupportInboxPage()));
    await _count();
  }

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tr(widget.role == SupportChat.customer ? 'Help & support' : 'Support messages'),
    icon: Badge(isLabelVisible: unread > 0, label: Text('$unread'), child: const Icon(Icons.support_agent)),
    onPressed: _open,
  );
}

/// One conversation. Without [user] it is my own; with [user] the team answers that person.
class SupportChatPage extends StatefulWidget {
  const SupportChatPage({super.key, this.user, this.name = ''});
  final String? user;
  final String name;
  @override
  State<SupportChatPage> createState() => _SupportChatPageState();
}

class _SupportChatPageState extends State<SupportChatPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  List<Map<String, dynamic>> items = const [];
  bool loading = true, sending = false;
  String? error;
  Timer? timer;

  bool get team => widget.user != null;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 5), (_) { if (appInFront) _load(); });
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _show(List<Map<String, dynamic>> next) {
    if (!mounted) return;
    final grew = next.length != items.length;
    setState(() { items = next; loading = false; error = null; });
    if (!grew) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
    });
  }

  Future<void> _load() async {
    if (sending) return;
    try {
      _show(await SupportChat.load(widget.user));
    } catch (e) {
      if (mounted) setState(() { loading = false; error = DispatchServer.friendly(e); });
    }
  }

  Future<void> _send([String? topic]) async {
    final body = (topic ?? input.text).trim();
    if (sending || body.isEmpty) return;
    setState(() => sending = true);
    try {
      final next = await SupportChat.send(widget.user, body);
      if (topic == null) input.clear();
      _show(next);
    } catch (e) {
      // The text stays in the box, so nothing is lost.
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  static String _time(Object? iso) {
    final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (d == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    final now = DateTime.now();
    final clock = '${two(d.hour)}:${two(d.minute)}';
    return d.year == now.year && d.month == now.month && d.day == now.day ? clock : '${two(d.day)}/${two(d.month)} $clock';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: team ? PlainText(widget.name.isEmpty ? 'Support' : widget.name) : const Text('SmileYobu Support'), actions: [
        if (!team) TextButton.icon(icon: const Icon(Icons.quiz_outlined), label: const Text('Quick answers'),
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const HelpAnswersPage()))),
      ]),
      body: SafeArea(child: Column(children: [
        if (error != null) Padding(padding: const EdgeInsets.all(12),
          child: Text(error!, style: TextStyle(color: scheme.error))),
        Expanded(child: loading
          ? const Center(child: CircularProgressIndicator())
          : items.isEmpty
          ? (team ? const Center(child: Text('No messages yet.')) : const HelpAnswers(
              top: 'Hello! How can we help? Look for an answer here, or write to us below.'))
          : ListView.builder(
              controller: scroll,
              padding: const EdgeInsets.all(12),
              itemCount: items.length,
              itemBuilder: (context, i) {
                final m = items[i];
                final mine = m['mine'] == true;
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
                      if (!mine && !team) Text('SmileYobu Support', style: Theme.of(context).textTheme.bodySmall),
                      PlainText(chatText('${m['body'] ?? ''}'), style: TextStyle(color: mine ? scheme.onPrimaryContainer : scheme.onSurface)),
                      if (!mine) TranslateLink('${m['body'] ?? ''}'),
                      const SizedBox(height: 2),
                      if (mine) MessageTicks(time: _time(m['at']), tick: m['tick'])
                      else PlainText(_time(m['at']), style: Theme.of(context).textTheme.bodySmall),
                    ]),
                  ),
                );
              },
            )),
        if (!team) SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(children: [
            for (final topic in SupportChat.quickTopics) Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(label: Text(topic), onPressed: sending ? null : () => _send(topic)),
            ),
          ]),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 12, 12),
          child: Row(children: [
            Expanded(child: TextField(
              controller: input, minLines: 1, maxLines: 4, maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Type your message…', border: OutlineInputBorder(), counterText: ''),
            )),
            const SizedBox(width: 8),
            IconButton.filled(onPressed: sending ? null : () => _send(), icon: const Icon(Icons.send), tooltip: tr('Send')),
          ]),
        ),
      ])),
    );
  }
}
