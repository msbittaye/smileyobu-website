import 'dart:async';

import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';
import 'support_chat.dart';
import 'phone_box.dart' show PhoneRule;

String _when(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (d == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(d.day)}/${two(d.month)} ${two(d.hour)}:${two(d.minute)}';
}

/// Dispatch: everybody who wrote to SmileYobu Support, the newest message on top.
class SupportInboxPage extends StatefulWidget {
  const SupportInboxPage({super.key});
  @override
  State<SupportInboxPage> createState() => _SupportInboxPageState();
}

class _SupportInboxPageState extends State<SupportInboxPage> {
  List<Map<String, dynamic>>? people;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    timer = Timer.periodic(const Duration(seconds: 15), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final r = DispatchServer.listOf(await SpectrumSupabase.client.rpc('dispatch_support_list'));
      if (mounted) setState(() { people = r; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final list = people;
    return Scaffold(
      appBar: AppBar(title: const Text('Support messages')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(
        physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(12), children: [
          if (error != null) Padding(padding: const EdgeInsets.all(8),
            child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
          if (list == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (list != null && list.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('No messages yet.'))),
          for (final p in list ?? const <Map<String, dynamic>>[]) Card(child: ListTile(
            leading: Badge(
              isLabelVisible: p['unread'] is num && (p['unread'] as num) > 0,
              label: Text('${p['unread']}'),
              child: CircleAvatar(child: Icon(p['rider'] == true ? Icons.two_wheeler : Icons.person))),
            title: Row(children: [
              Expanded(child: Text('${p['name']}', maxLines: 1, overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontWeight: FontWeight.w600))),
              if (p['waiting'] == true) Container(
                margin: const EdgeInsets.only(left: 6), padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(12)),
                child: const Text('Not answered', style: TextStyle(fontSize: 12, color: Color(0xFF3D2E00)))),
            ]),
            subtitle: Text('${p['waiting'] == true ? '' : 'You: '}${p['last_body']}', maxLines: 2, overflow: TextOverflow.ellipsis),
            trailing: Text(_when(p['last_at']), style: Theme.of(context).textTheme.bodySmall),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute<void>(
                builder: (_) => SupportChatPage(user: '${p['user_id']}', name: '${p['name']}')));
              await _load();
            },
          )),
        ])),
    );
  }
}

/// Dispatch: people reported in the chat between customer and rider.
class ChatReportsPage extends StatefulWidget {
  const ChatReportsPage({super.key});
  @override
  State<ChatReportsPage> createState() => _ChatReportsPageState();
}

class _ChatReportsPageState extends State<ChatReportsPage> {
  List<Map<String, dynamic>>? reports;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = DispatchServer.listOf(await SpectrumSupabase.client.rpc('dispatch_chat_reports'));
      if (mounted) setState(() { reports = r; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _call(String phone) async {
    try {
      if (await launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)), mode: LaunchMode.externalApplication)) return;
    } catch (_) {/* said below */}
    if (mounted) _say('This could not be opened on this phone.');
  }

  Future<void> _close(Map<String, dynamic> r) async {
    final note = await showDialog<String>(context: context, builder: (_) => const _NoteDialog());
    if (note == null || !mounted) return;
    try {
      await SpectrumSupabase.client.rpc('dispatch_close_report', params: {'p_id': r['id'], 'p_note': note});
      if (mounted) _say('The report is closed.');
    } catch (e) {
      if (mounted) _say(DispatchServer.friendly(e));
    }
    await _load();
  }

  Widget _card(Map<String, dynamic> r) {
    final open = r['status'] == 'open';
    final byCustomer = r['reporter_role'] == 'customer';
    final times = r['times'] is num ? (r['times'] as num).toInt() : 1;
    final a = '${r['reporter_phone'] ?? ''}'.trim(), b = '${r['reported_phone'] ?? ''}'.trim();
    return Card(margin: const EdgeInsets.only(bottom: 12), child: Padding(padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${byCustomer ? 'Rider' : 'Customer'} ${r['reported_name'] ?? ''}',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        Text('Reported by ${byCustomer ? 'customer' : 'rider'} ${r['reporter_name'] ?? ''}'),
        Text('${r['reference'] ?? 'Delivery'} · ${_when(r['at'])}${times > 1 ? ' · reported $times times' : ''}'),
        const SizedBox(height: 6),
        Text('${r['reasons']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        if (!open) Text('Done: ${r['note'] ?? ''}'),
        if (open) ...[
          Wrap(spacing: 8, children: [
            if (b.isNotEmpty) TextButton.icon(onPressed: () => _call(b), icon: const Icon(Icons.call, size: 18),
              label: Text(byCustomer ? 'Call rider' : 'Call customer')),
            if (a.isNotEmpty) TextButton.icon(onPressed: () => _call(a), icon: const Icon(Icons.call, size: 18),
              label: Text(byCustomer ? 'Call customer' : 'Call rider')),
          ]),
          FilledButton(onPressed: () => _close(r), child: const Text('Close this report')),
        ],
      ])));
  }

  @override
  Widget build(BuildContext context) {
    final list = reports;
    return Scaffold(
      appBar: AppBar(title: const Text('Reports about people')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(
        physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(16), children: [
          const Text('Customers and riders can report each other in the chat. The messages are in the delivery, under Messages.'),
          const SizedBox(height: 12),
          if (error != null) Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
          if (list == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (list != null && list.isEmpty) const Padding(padding: EdgeInsets.all(32), child: Center(child: Text('No reports.'))),
          for (final r in list ?? const <Map<String, dynamic>>[]) _card(r),
        ])),
    );
  }
}

class _NoteDialog extends StatefulWidget {
  const _NoteDialog();
  @override
  State<_NoteDialog> createState() => _NoteDialogState();
}

class _NoteDialogState extends State<_NoteDialog> {
  final note = TextEditingController();

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('What did you do?'),
    content: TextField(controller: note, minLines: 1, maxLines: 4, maxLength: 500, autofocus: true,
      textCapitalization: TextCapitalization.sentences, onChanged: (_) => setState(() {}),
      decoration: const InputDecoration(labelText: 'For example: called the rider and warned him', border: OutlineInputBorder())),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Back')),
      FilledButton(onPressed: note.text.trim().isEmpty ? null : () => Navigator.pop(context, note.text.trim()),
        child: const Text('Close report')),
    ]);
}
