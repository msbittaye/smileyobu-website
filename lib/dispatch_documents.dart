import 'package:flutter/material.dart';

import 'reason_dialog.dart';
import 'rider_documents_page.dart' show RiderFace, RiderPaper;
import 'supabase/dispatch_server.dart';

const _reject = ['The photo is not clear', 'The date is not right', 'It is the wrong document', 'The face cannot be seen well'];

/// A small picture that opens in full size.
class _Picture extends StatelessWidget {
  const _Picture({required this.kind, required this.path, required this.title, required this.text});
  final String kind, path, title, text;

  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
    Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
    if (text.isNotEmpty) Text(text, style: const TextStyle(fontSize: 13)),
    const SizedBox(height: 4),
    if (path.isEmpty) const SizedBox(height: 130, child: Center(child: Text('No photo')))
    else FutureBuilder<String?>(
      future: path.startsWith('http') ? Future.value(path) : DispatchServer.photoLink(path, public: kind == 'photo'),
      builder: (context, snapshot) => InkWell(
        onTap: () => RiderPaper.open(context, kind, path),
        child: ClipRRect(borderRadius: BorderRadius.circular(10), child: SizedBox(height: 130, width: double.infinity,
          child: snapshot.data == null
              ? Center(child: snapshot.connectionState == ConnectionState.done ? const Text('Could not open') : const CircularProgressIndicator())
              : Image.network(snapshot.data!, fit: BoxFit.cover, errorBuilder: (_, __, ___) => const Center(child: Text('Could not open')))))),
    ),
  ]);
}

/// What a rider has sent: now and new side by side, approve or reject.
class DocumentRequestCard extends StatefulWidget {
  const DocumentRequestCard({super.key, required this.d, required this.onDone});
  /// id, name, kind, photo, expiry, old_photo, old_expiry
  final Map<String, dynamic> d;
  final Future<void> Function() onDone;
  @override
  State<DocumentRequestCard> createState() => _DocumentRequestCardState();
}

class _DocumentRequestCardState extends State<DocumentRequestCard> {
  bool busy = false;

  Future<void> _decide(bool approve) async {
    var note = '';
    if (!approve) {
      final n = await showDialog<String>(context: context, builder: (_) => const ReasonDialog(
        title: 'Why not?', options: _reject, confirm: 'Reject', back: 'Go back'));
      if (n == null) return;
      note = n;
    }
    if (!mounted) return;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final a = await DispatchServer.decideDocument('${widget.d['id']}', approve, note);
      messenger.showSnackBar(SnackBar(content: Text('${a['message'] ?? 'Saved'}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    await widget.onDone();
    if (mounted) setState(() => busy = false);
  }

  static String _until(Object? iso) => iso == null ? '' : 'Valid until ${RiderPaper.day(iso)}';

  @override
  Widget build(BuildContext context) {
    final d = widget.d;
    return Card(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: const BorderSide(color: Color(0xFFF59E0B), width: 2)),
      child: Padding(padding: const EdgeInsets.all(12), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        if (busy) const LinearProgressIndicator(),
        Text('${d['name'] ?? 'Rider'} asks: new ${RiderPaper.name(d['kind']).toLowerCase()}',
          style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(child: _Picture(kind: '${d['kind']}', path: '${d['old_photo'] ?? ''}', title: 'Now', text: _until(d['old_expiry']))),
          const SizedBox(width: 10),
          Expanded(child: _Picture(kind: '${d['kind']}', path: '${d['photo'] ?? ''}', title: 'New', text: _until(d['expiry']))),
        ]),
        const SizedBox(height: 10),
        Row(children: [
          Expanded(child: OutlinedButton(onPressed: busy ? null : () => _decide(false), child: const Text('Reject'))),
          const SizedBox(width: 10),
          Expanded(child: FilledButton(onPressed: busy ? null : () => _decide(true), child: const Text('Approve'))),
        ]),
      ])));
  }
}

/// Dispatch: new documents to check, and all that expire soon.
class DispatchDocumentsPage extends StatefulWidget {
  const DispatchDocumentsPage({super.key});
  @override
  State<DispatchDocumentsPage> createState() => _DispatchDocumentsPageState();
}

class _DispatchDocumentsPageState extends State<DispatchDocumentsPage> {
  Map<String, dynamic>? data;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.documents();
      if (mounted) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pending = DispatchServer.listOf(data?['pending']), soon = DispatchServer.listOf(data?['expiring']);
    const heading = TextStyle(fontSize: 18, fontWeight: FontWeight.bold);
    return Scaffold(
      appBar: AppBar(title: const Text('Riders’ documents')),
      body: RefreshIndicator(onRefresh: _load, child: ListView(physics: const AlwaysScrollableScrollPhysics(),
        padding: const EdgeInsets.all(14), children: [
          if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
          if (data == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (data != null) ...[
            const Text('To check', style: heading),
            if (pending.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Text('Nothing to check.')),
            for (final d in pending) DocumentRequestCard(key: ValueKey('${d['id']}'), d: d, onDone: _load),
            const SizedBox(height: 16),
            const Text('Expired or expires within 30 days', style: heading),
            if (soon.isEmpty) const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Text('None.')),
            for (final x in soon) Builder(builder: (context) {
              final (text, colour) = RiderPaper.validity(x['expiry'], x['days'], dark: Theme.of(context).brightness == Brightness.dark);
              return Card(child: ListTile(leading: Icon(RiderPaper.icon(x['kind']), color: colour),
                title: Text('${x['name'] ?? 'Rider'} · ${RiderPaper.name(x['kind'])}'),
                subtitle: Text('$text${x['mine'] == true ? '' : '\nSmileYobu motorbike ${x['plate'] ?? ''}: change it in Fleet'}', style: TextStyle(color: colour)),
                trailing: const Icon(Icons.chevron_right),
                onTap: () async {
                  await Navigator.push(context, MaterialPageRoute<void>(
                    builder: (_) => DispatchRiderDocumentsPage(riderId: '${x['rider_id']}', name: '${x['name'] ?? 'Rider'}')));
                  await _load();
                }));
            }),
          ],
        ])));
  }
}

/// Dispatch: the documents of one rider. A paper brought to the office is photographed and approved here in one step.
class DispatchRiderDocumentsPage extends StatefulWidget {
  const DispatchRiderDocumentsPage({super.key, required this.riderId, required this.name});
  final String riderId, name;
  @override
  State<DispatchRiderDocumentsPage> createState() => _DispatchRiderDocumentsPageState();
}

class _DispatchRiderDocumentsPageState extends State<DispatchRiderDocumentsPage> {
  Map<String, dynamic>? data;
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.riderDocuments(widget.riderId);
      if (mounted) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _new(String kind) async {
    final messenger = ScaffoldMessenger.of(context);
    final chosen = await RiderPaper.ask(context, kind);
    if (chosen == null || !mounted) return;
    final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
      title: Text('Save for ${widget.name}?'),
      content: Text(kind == 'photo' ? 'Customers see this photo. The face must be the rider’s own face, easy to recognise.'
          : '${RiderPaper.name(kind)}, valid until ${RiderPaper.day(chosen.expiry)}. I have seen the original. It is approved with your name.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Go back')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Save and approve')),
      ]));
    if (yes != true || !mounted) return;
    setState(() => busy = true);
    try {
      final path = await DispatchServer.uploadPhoto(chosen.path, kind, public: kind == 'photo', riderId: widget.riderId);
      final a = await DispatchServer.sendDocumentFor(widget.riderId, kind, path, chosen.expiry);
      messenger.showSnackBar(SnackBar(content: Text('${a['message'] ?? 'Saved'}')));
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final history = DispatchServer.listOf(data?['history']);
    return Scaffold(
      appBar: AppBar(title: Text('Documents · ${widget.name}')),
      body: ListView(padding: const EdgeInsets.all(14), children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (data == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        // First what the rider has asked for.
        for (final x in DispatchServer.listOf(data?['documents']))
          if (DispatchServer.mapOrNull(x['request']) case final q? when q['status'] == 'pending')
            DocumentRequestCard(key: ValueKey('${q['id']}'), onDone: _load, d: {'id': q['id'], 'name': widget.name, 'kind': x['kind'],
              'photo': q['photo'], 'expiry': q['expiry'], 'old_photo': x['photo'], 'old_expiry': x['expiry']}),
        for (final x in DispatchServer.listOf(data?['documents'])) Builder(builder: (context) {
          final kind = '${x['kind']}', photo = '${x['photo'] ?? ''}', mine = x['mine'] == true;
          final (text, colour) = RiderPaper.validity(x['expiry'], x['days'], dark: Theme.of(context).brightness == Brightness.dark);
          return Card(child: Padding(padding: const EdgeInsets.fromLTRB(4, 4, 8, 6), child: Column(children: [
            ListTile(leading: kind == 'photo' ? RiderFace(photo: photo, size: 56) : Icon(RiderPaper.icon(kind), color: colour),
              title: Text(RiderPaper.name(kind), style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: Text('${kind == 'photo' ? 'Seen by customers' : text}${mine ? '' : '\nSmileYobu motorbike: change it in Fleet'}', style: TextStyle(color: colour)),
              trailing: photo.isEmpty ? null : IconButton(tooltip: 'Show', icon: const Icon(Icons.visibility_outlined),
                onPressed: () => RiderPaper.open(context, kind, photo))),
            if (mine) Align(alignment: Alignment.centerRight, child: TextButton.icon(
              onPressed: busy ? null : () => _new(kind), icon: const Icon(Icons.add_a_photo_outlined),
              label: Text(kind == 'photo' ? 'Change photo' : 'Add a new one'))),
          ])));
        }),
        if (history.isNotEmpty) ExpansionTile(title: const Text('History'), children: [
          for (final h in history) ListTile(dense: true,
            title: Text('${RiderPaper.name(h['kind'])} · ${h['status']}${h['expiry'] == null ? '' : ' · until ${RiderPaper.day(h['expiry'])}'}'),
            subtitle: Text('${RiderPaper.day(h['at'])} · sent by ${h['uploaded_by'] ?? '–'}'
                '${h['decided_by'] == null ? '' : ' · checked by ${h['decided_by']}'}${h['note'] == null ? '' : '\n${h['note']}'}'),
            trailing: IconButton(tooltip: 'Show', icon: const Icon(Icons.visibility_outlined),
              onPressed: () => RiderPaper.open(context, h['kind'], '${h['photo']}'))),
        ]),
      ]));
  }
}
