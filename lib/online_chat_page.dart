import 'dart:async';

import 'chat_ticks.dart';
import 'i18n/material.dart';
import 'reading_help.dart';
import 'reason_dialog.dart';

import 'supabase/dispatch_server.dart';

/// In-app messages for one online delivery, between the customer, the rider
/// and Dispatch. Checks for new messages every 4 seconds while open.
class OnlineChatPage extends StatefulWidget {
  const OnlineChatPage({super.key, required this.deliveryId, required this.title});
  final String deliveryId;
  final String title;

  @override
  State<OnlineChatPage> createState() => _OnlineChatPageState();
}

class _OnlineChatPageState extends State<OnlineChatPage> {
  final input = TextEditingController();
  final scroll = ScrollController();
  List<Map<String, dynamic>> messages = const [];
  String? error;
  /// Shows a green "Connection restored" line for a few seconds after an outage.
  DateTime? restoredAt;
  bool loading = true, sending = false;
  Timer? timer;
  /// Who I am in this chat (customer, rider, dispatch) and the names from the server.
  String me = '';
  String customerName = '', riderName = '', reference = '';
  /// False once the delivery ended more than 10 minutes ago (the server decides).
  bool open = true;
  /// Report and block are for customer and rider; Dispatch only reads the reports.
  bool canReport = false, iBlocked = false, blockedMe = false;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 4), (_) { if (appInFront) _load(); });
  }

  @override
  void dispose() {
    timer?.cancel();
    input.dispose();
    scroll.dispose();
    super.dispose();
  }

  void _apply(Map<String, dynamic> answer) {
    final next = DispatchServer.listOf(answer['messages']);
    final grew = next.length != messages.length;
    setState(() {
      if (error != null && error!.startsWith('No internet')) restoredAt = DateTime.now();
      messages = next; error = null; loading = false;
      me = '${answer['me'] ?? ''}';
      open = answer['open'] != false;
      canReport = answer['can_report'] == true;
      iBlocked = answer['i_blocked'] == true;
      blockedMe = answer['blocked_me'] == true;
      customerName = '${answer['customer_name'] ?? ''}'.trim();
      riderName = '${answer['rider_name'] ?? ''}'.trim();
      reference = '${answer['reference'] ?? ''}'.trim();
    });
    if (grew) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent);
      });
    }
  }

  Future<void> _load() async {
    try {
      final answer = await DispatchServer.chat(widget.deliveryId);
      if (mounted) _apply(answer);
    } catch (e) {
      if (mounted) setState(() { error = DispatchServer.friendly(e); loading = false; });
    }
  }

  Future<void> _send() async {
    final text = input.text.trim();
    if (text.isEmpty || sending) return;
    setState(() => sending = true);
    try {
      final answer = await DispatchServer.chatSend(widget.deliveryId, text);
      input.clear();
      if (mounted) _apply(answer);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
      }
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _report() async {
    final reasons = await showDialog<String>(context: context, builder: (_) => const ReasonDialog(
      title: 'Report this person', options: ReasonDialog.chatReport, confirm: 'Send report', back: 'Back'));
    if (reasons == null || !mounted) return;
    try {
      await DispatchServer.chatReport(widget.deliveryId, reasons);
      if (mounted) _say('Thank you. SmileYobu will look into it.');
    } catch (e) {
      if (mounted) _say(DispatchServer.friendly(e));
    }
  }

  Future<void> _block(bool block) async {
    if (block) {
      final sure = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
        title: const Text('Block this person?'),
        content: const Text('You will not see messages from this person any more, and this person cannot write to you. '
            'The delivery continues. You can unblock at any time.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Back')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Block')),
        ]));
      if (sure != true || !mounted) return;
    }
    try {
      final answer = await DispatchServer.chatBlock(widget.deliveryId, block);
      if (!mounted) return;
      _apply(answer);
      _say(block ? 'This person is blocked.' : 'This person is not blocked any more.');
    } catch (e) {
      if (mounted) _say(DispatchServer.friendly(e));
    }
  }

  /// "Rider · Lamin", "Customer · Awa Jallow" (name added when the server sends it).
  String _who(String from) => switch (from) {
    'customer' => customerName.isEmpty || customerName == 'Customer' ? 'Customer' : 'Customer · ${nameFor(customerName)}',
    'rider' => riderName.isEmpty || riderName == 'Rider' ? 'Rider' : 'Rider · ${nameFor(riderName)}',
    _ => 'SmileYobu Dispatch',
  };

  /// Top line: the other person. Dispatch sees both.
  String get _headerName => switch (me) {
    'customer' => _who('rider'),
    'rider' => _who('customer'),
    'dispatch' => '${_who('customer')}  ·  ${_who('rider')}',
    _ => widget.title,
  };

  /// Second line: "Messages · SY-482137".
  String get _headerSub => reference.isEmpty ? widget.title : 'Messages · $reference';

  static String _time(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (t == null) return '';
    String two(int n) => n.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        titleSpacing: 0,
        title: me.isEmpty
            ? Text(widget.title)
            : Row(children: [
                CircleAvatar(
                  radius: 18,
                  backgroundColor: const Color(0xFFF59E0B),
                  foregroundColor: const Color(0xFF1B2A4A),
                  child: Icon(me == 'customer' ? Icons.two_wheeler : me == 'rider' ? Icons.person : Icons.forum_outlined, size: 20),
                ),
                const SizedBox(width: 10),
                Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                  Text(_headerName, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
                  Text(_headerSub, maxLines: 1, overflow: TextOverflow.ellipsis,
                    style: TextStyle(fontSize: 13, color: scheme.onSurfaceVariant)),
                ])),
              ]),
        actions: [
          if (canReport) PopupMenuButton<String>(
            tooltip: tr('Report or block'),
            onSelected: (v) => v == 'report' ? _report() : _block(!iBlocked),
            itemBuilder: (_) => [
              const PopupMenuItem(value: 'report', child: Text('Report this person')),
              PopupMenuItem(value: 'block', child: Text(iBlocked ? 'Unblock this person' : 'Block this person')),
            ]),
        ],
      ),
      body: Column(children: [
        if (error == null && restoredAt != null && DateTime.now().difference(restoredAt!) < const Duration(seconds: 6))
          const Padding(
            padding: EdgeInsets.all(8),
            child: Text('Connection restored', textAlign: TextAlign.center,
              style: TextStyle(color: Color(0xFF187344), fontWeight: FontWeight.w600)),
          ),
        if (error != null) Padding(
          padding: const EdgeInsets.all(12),
          child: Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        ),
        Expanded(child: loading
            ? const Center(child: CircularProgressIndicator())
            : messages.isEmpty
                ? const Center(child: Padding(padding: EdgeInsets.all(24),
                    child: Text('No messages yet. Write the first one below.', textAlign: TextAlign.center)))
                : ListView.builder(
                    controller: scroll,
                    padding: const EdgeInsets.all(12),
                    itemCount: messages.length,
                    itemBuilder: (context, i) {
                      final m = messages[i];
                      final mine = m['mine'] == true;
                      return Align(
                        alignment: mine ? Alignment.centerRight : Alignment.centerLeft,
                        child: Container(
                          constraints: const BoxConstraints(maxWidth: 300),
                          margin: const EdgeInsets.symmetric(vertical: 4),
                          padding: const EdgeInsets.fromLTRB(12, 8, 12, 6),
                          decoration: BoxDecoration(
                            color: mine ? const Color(0xFFF59E0B) : scheme.surfaceContainerHighest,
                            borderRadius: BorderRadius.circular(14),
                          ),
                          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                            if (!mine) Text(_who('${m['from']}'),
                              style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: scheme.onSurfaceVariant)),
                            PlainText(chatText('${m['body']}'), style: TextStyle(color: mine ? const Color(0xFF1B2A4A) : null, fontSize: 15)),
                            if (!mine) TranslateLink('${m['body'] ?? ''}'),
                            Align(alignment: Alignment.centerRight, child: mine ? MessageTicks(time: _time(m['at']), tick: m['tick']) : Text(_time(m['at']),
                              style: TextStyle(fontSize: 11, color: scheme.onSurfaceVariant))),
                          ]),
                        ),
                      );
                    },
                  )),
        if (!open) SafeArea(top: false, child: Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
          child: const Text('This delivery has ended, so the chat is closed. '
              'For help, use Help or call SmileYobu.', textAlign: TextAlign.center),
        )),
        if (open && (iBlocked || blockedMe)) SafeArea(top: false, child: Container(
          width: double.infinity,
          margin: const EdgeInsets.fromLTRB(12, 6, 12, 10),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: scheme.surfaceContainerHighest, borderRadius: BorderRadius.circular(10)),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Text(iBlocked ? 'You blocked this person.' : 'This person does not receive your messages. For help, contact SmileYobu.',
              textAlign: TextAlign.center),
            if (iBlocked) TextButton(onPressed: () => _block(false), child: const Text('Unblock this person')),
          ]),
        )),
        if (open && !iBlocked && !blockedMe) SafeArea(top: false, child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 6, 8, 8),
          child: Row(children: [
            Expanded(child: TextField(
              controller: input,
              minLines: 1, maxLines: 4, maxLength: 1000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(hintText: 'Write a message', border: OutlineInputBorder(), counterText: ''),
              onSubmitted: (_) => _send(),
            )),
            const SizedBox(width: 6),
            IconButton.filled(
              tooltip: tr('Send'),
              onPressed: sending ? null : _send,
              icon: const Icon(Icons.send),
            ),
          ]),
        )),
      ]),
    );
  }
}
