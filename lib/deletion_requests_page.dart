import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';
import 'phone_box.dart' show PhoneRule;

/// Dispatch: people who asked in the app to have their account deleted (to do within 30 days).
class DeletionRequestsPage extends StatefulWidget {
  const DeletionRequestsPage({super.key});
  @override
  State<DeletionRequestsPage> createState() => _DeletionRequestsPageState();
}

class _DeletionRequestsPageState extends State<DeletionRequestsPage> {
  List<Map<String, dynamic>>? open;
  int done = 0;
  String? error;
  String? busyWith;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SpectrumSupabase.client.rpc('dispatch_deletion_requests');
      if (!mounted) return;
      setState(() {
        open = [for (final x in (r is Map && r['open'] is List ? r['open'] as List : const []))
          if (x is Map) Map<String, dynamic>.from(x)];
        done = r is Map && r['done'] is num ? (r['done'] as num).toInt() : 0;
        error = null;
      });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<bool> _ask(String title, String text, String yes, {bool red = false}) async => await showDialog<bool>(
    context: context, builder: (dialog) => AlertDialog(
      title: Text(title), content: Text(text), actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Back')),
        FilledButton(
          style: red ? FilledButton.styleFrom(backgroundColor: const Color(0xFFB3261E), foregroundColor: Colors.white) : null,
          onPressed: () => Navigator.pop(dialog, true), child: Text(yes)),
      ])) ?? false;

  Future<void> _delete(Map<String, dynamic> r) async {
    final id = '${r['user_id']}';
    if (!await _ask('Delete this account for good?',
        '${r['name']}\n${r['email']}\n\nThe account, saved places and rating comments are deleted. '
        '${r['applied'] == true ? 'The rider application with its photos and documents is deleted too. ' : ''}'
        'Records of deliveries and payments stay. This cannot be undone.', 'Delete account', red: true) || !mounted) {
      return;
    }
    setState(() => busyWith = id);
    try {
      if (r['applied'] == true) {
        // Photos and documents of the rider application (folder = the account number).
        for (final bucket in const ['rider-documents', 'rider-photos']) {
          final store = SpectrumSupabase.client.storage.from(bucket);
          final files = await store.list(path: id);
          final names = [for (final f in files) if (f.id != null) '$id/${f.name}'];
          if (names.isEmpty) continue;
          await store.remove(names);
          if ((await store.list(path: id)).any((f) => f.id != null)) {
            throw StateError('Some documents could not be deleted, so the account was kept. Please try again.');
          }
        }
      }
      await SpectrumSupabase.client.rpc('dispatch_delete_account', params: {'p_user': id});
      if (mounted) _say('The account is deleted.');
    } catch (e) {
      if (mounted) _say(DispatchServer.friendly(e));
    }
    if (mounted) setState(() => busyWith = null);
    await _load();
  }

  Future<void> _keep(Map<String, dynamic> r) async {
    if (!await _ask('Keep this account?', 'Only when ${r['name']} told you that the account should stay.', 'Keep account') || !mounted) return;
    setState(() => busyWith = '${r['user_id']}');
    try {
      await SpectrumSupabase.client.rpc('dispatch_keep_account', params: {'p_user': r['user_id']});
      if (mounted) _say('The request is closed. The account stays.');
    } catch (e) {
      if (mounted) _say(DispatchServer.friendly(e));
    }
    if (mounted) setState(() => busyWith = null);
    await _load();
  }

  Future<void> _launch(Uri uri) async {
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {/* said below */}
    if (mounted) _say('This could not be opened on this phone.');
  }

  Widget _card(Map<String, dynamic> r) {
    final days = r['days_left'] is num ? (r['days_left'] as num).toInt() : 0;
    var problem = r['problem'] as String?;
    if (problem != null && problem.startsWith('This person is a rider')) {
      problem = 'This person is a rider. A rider cannot be deleted here, also not after cash and earnings are settled: '
          'the documents are kept for 12 months after the rider stops.';
    }
    final phone = '${r['phone'] ?? ''}'.trim(), email = '${r['email'] ?? ''}'.trim();
    final busy = busyWith != null;
    final late = days < 7;
    return Card(margin: const EdgeInsets.only(bottom: 12), child: Padding(padding: const EdgeInsets.all(14),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${r['name'] ?? 'No name'}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        if (email.isNotEmpty) Text(email),
        if (phone.isNotEmpty) Text(phone),
        const SizedBox(height: 4),
        Text('Asked on ${'${r['requested_at']}'.split('T').first} · ${days < 0 ? '${-days} days too late' : '$days days left'}',
          style: TextStyle(fontWeight: FontWeight.w600, color: late ? Theme.of(context).colorScheme.error : null)),
        Text('${r['deliveries'] ?? 0} deliveries${r['applied'] == true ? ' · has a rider application' : ''}'),
        if (problem != null) Container(
          margin: const EdgeInsets.only(top: 8), padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
          child: Text(problem, style: const TextStyle(color: Color(0xFF3D2E00)))),
        const SizedBox(height: 8),
        Wrap(spacing: 8, children: [
          if (phone.isNotEmpty) TextButton.icon(icon: const Icon(Icons.call, size: 18), label: const Text('Call'),
            onPressed: () => _launch(Uri(scheme: 'tel', path: PhoneRule.dial(phone)))),
          if (email.isNotEmpty) TextButton.icon(icon: const Icon(Icons.mail_outline, size: 18), label: const Text('Email'),
            onPressed: () => _launch(Uri(scheme: 'mailto', path: email))),
          TextButton(onPressed: busy ? null : () => _keep(r), child: const Text('Keep account')),
        ]),
        FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB3261E), foregroundColor: Colors.white),
          onPressed: busy || problem != null ? null : () => _delete(r),
          icon: const Icon(Icons.person_remove_outlined),
          label: Text(busyWith == '${r['user_id']}' ? 'Please wait…' : 'Delete account')),
      ])));
  }

  @override
  Widget build(BuildContext context) {
    final list = open;
    return Scaffold(
      appBar: AppBar(title: const Text('Account deletion')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(
        physics: const AlwaysScrollableScrollPhysics(), padding: const EdgeInsets.all(16), children: [
          const Text('People who asked in the app to have their account deleted. Please finish each request within 30 days. '
              'Only an admin can delete an account.'),
          const SizedBox(height: 12),
          if (error != null) ...[
            Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error)),
            Align(alignment: Alignment.centerLeft, child: TextButton(onPressed: _load, child: const Text('Try again'))),
          ] else if (list == null)
            const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator()))
          else ...[
            if (list.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(child: Text('No open requests.'))),
            for (final r in list) _card(r),
            Text('Deleted so far: $done', style: Theme.of(context).textTheme.bodySmall),
          ],
        ])),
    );
  }
}

/// The three dots in the Dispatch bar: account deletion (with the number of open requests) and "Clear test data".
class DispatchMoreButton extends StatefulWidget {
  const DispatchMoreButton({super.key, required this.onClearTestData});
  final VoidCallback onClearTestData;
  @override
  State<DispatchMoreButton> createState() => _DispatchMoreButtonState();
}

class _DispatchMoreButtonState extends State<DispatchMoreButton> {
  int count = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SpectrumSupabase.client.rpc('dispatch_deletion_requests');
      if (mounted) setState(() => count = r is Map && r['open'] is List ? (r['open'] as List).length : 0);
    } catch (_) {/* the page explains it */}
  }

  Future<void> _chosen(String what) async {
    if (what == 'clear') return widget.onClearTestData();
    await Navigator.push(context, MaterialPageRoute(builder: (_) => const DeletionRequestsPage()));
    await _load();
  }

  @override
  Widget build(BuildContext context) => PopupMenuButton<String>(
    tooltip: 'More',
    icon: Badge(isLabelVisible: count > 0, label: Text('$count'), child: const Icon(Icons.more_vert)),
    onOpened: _load,
    onSelected: _chosen,
    itemBuilder: (_) => [
      PopupMenuItem(value: 'deletion', child: Text(count > 0 ? 'Account deletion ($count)' : 'Account deletion')),
      const PopupMenuItem(value: 'clear', child: Text('Clear test data')),
    ]);
}
