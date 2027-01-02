import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'dispatch_documents.dart';
import 'dispatch_live_map.dart';
import 'info_button.dart';
import 'online_bookings_page.dart' show DispatchBoard, DispatchRiderCard;
import 'phone_box.dart' show PhoneRule;
import 'reason_dialog.dart';
import 'rider_admin.dart' show StoredPhoto;
import 'supabase/dispatch_server.dart';

String _day(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  return d == null ? '–' : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
}

String vehicleName(Object? kind) => switch ('$kind') {
  'bicycle' => 'Own bicycle', 'own_motorbike' => 'Own motorbike', _ => 'SmileYobu motorbike' };

/// One rider: what he does now, and (admin) suspend, bring back or remove.
class DispatchRiderPage extends StatefulWidget {
  const DispatchRiderPage({super.key, required this.rider});
  final Map<String, dynamic> rider;
  @override
  State<DispatchRiderPage> createState() => _DispatchRiderPageState();
}

class _DispatchRiderPageState extends State<DispatchRiderPage> {
  final board = DispatchBoard.instance;

  @override
  void initState() {
    super.initState();
    board.attach();
  }

  @override
  void dispose() {
    board.detach();
    super.dispose();
  }

  Future<void> _documents(Map<String, dynamic> r) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) =>
      DispatchRiderDocumentsPage(riderId: '${r['user_id']}', name: '${r['name'] ?? 'Rider'}')));
    await board.refresh();
  }

  Future<void> _suspend(Map<String, dynamic> r) async {
    final reason = await showDialog<String>(context: context, builder: (_) => ReasonDialog(
      title: 'Suspend ${r['name']}?', options: ReasonDialog.riderSuspend, confirm: 'Suspend', back: 'Go back',
      note: const Text('No more offers until you switch the rider on again. The rider gets a notification.')));
    if (reason == null || !mounted) return;
    await board.run(context, () => DispatchServer.suspendRider('${r['user_id']}', true, reason));
  }

  Future<void> _remove(Map<String, dynamic> r) async {
    final reason = await showDialog<String>(context: context, builder: (_) => ReasonDialog(
      title: 'Remove ${r['name']} as a rider?', options: ReasonDialog.riderRemove, confirm: 'Remove', back: 'Go back',
      note: const Text('Only possible when all cash is handed in and all earnings are paid. The person can still use the app as a '
          'customer. You can bring the rider back later.')));
    if (reason == null || !mounted) return;
    final sure = await showDialog<bool>(context: context, builder: (_) => _TypeName(name: '${r['name'] ?? ''}'));
    if (sure != true || !mounted) return;
    var done = false;
    await board.run(context, () async {
      final a = await DispatchServer.removeRider('${r['user_id']}', reason);
      done = true;
      return a;
    });
    if (done && mounted) Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(listenable: board, builder: (context, _) {
    final now = board.riders.where((x) => x['user_id'] == widget.rider['user_id']).toList();
    final r = now.isEmpty ? widget.rider : now.first;
    final suspended = r['state'] == 'suspended';
    final phone = '${r['phone'] ?? ''}';
    final score = r['score'];
    return Scaffold(
      appBar: AppBar(title: Text('${r['name'] ?? 'Rider'}')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        DispatchRiderCard(r: r, open: false),
        if (r['documents_waiting'] is num && (r['documents_waiting'] as num) > 0) Card(color: const Color(0xFFFFF1B8), child: ListTile(
          leading: const Icon(Icons.badge_outlined, color: Color(0xFF806000)),
          title: const Text('New photo or document to check', style: TextStyle(color: Color(0xFF3D2E00), fontWeight: FontWeight.w600)),
          trailing: const Icon(Icons.chevron_right, color: Color(0xFF806000)),
          onTap: () => _documents(r))),
        ListTile(leading: Icon(r['vehicle'] == 'bicycle' ? Icons.pedal_bike : Icons.two_wheeler),
          title: Text(r['vehicle'] == 'bicycle' ? 'Bicycle · short deliveries only' : 'Motorbike ${r['plate'] ?? '· not given yet'}')),
        if (score is num) ListTile(leading: const Icon(Icons.thumb_up_alt_outlined),
          title: InfoHeading('Acceptance score ${(score * 100).round()}%',
            info: 'The nearest rider and all riders up to 1 km further away count as equally near. Among them, the one with the best '
                'score is asked first. The score uses the requests of the last 30 days and starts with 8 of 10 for everybody, so one '
                'lucky request does not beat many good ones. Requests missed without internet do not count.')),
        if (suspended) Card(color: const Color(0xFFFFE1E1), child: ListTile(
          leading: const Icon(Icons.pause_circle_outline, color: Color(0xFFB42318)),
          title: const Text('Suspended: no offers', style: TextStyle(color: Color(0xFFB42318), fontWeight: FontWeight.bold)),
          subtitle: Text('${r['suspend_reason'] ?? ''}', style: const TextStyle(color: Color(0xFFB42318))))),
        const SizedBox(height: 12),
        if (phone.isNotEmpty) OutlinedButton.icon(
          onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone))),
          icon: const Icon(Icons.call), label: Text('Call $phone')),
        if (r['online'] == true || r['state'] == 'on_delivery') Padding(padding: const EdgeInsets.only(top: 8), child: OutlinedButton.icon(
          onPressed: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => DispatchLiveMapPage(riderId: '${r['user_id']}'))),
          icon: const Icon(Icons.map_outlined), label: const Text('Show on the live map'))),
        Padding(padding: const EdgeInsets.only(top: 8), child: OutlinedButton.icon(
          onPressed: () => _documents(r),
          icon: const Icon(Icons.badge_outlined), label: const Text('Photo and documents'))),
        const SizedBox(height: 24),
        if (!DispatchServer.isAdmin) const Text('Only an admin can suspend or remove a rider.', style: TextStyle(color: Color(0xFF667085)))
        else ...[
          if (suspended) FilledButton.icon(
            onPressed: board.busy ? null : () => board.run(context, () => DispatchServer.suspendRider('${r['user_id']}', false, '')),
            icon: const Icon(Icons.play_circle_outline), label: const Text('End the suspension'))
          else OutlinedButton.icon(
            onPressed: board.busy ? null : () => _suspend(r),
            icon: const Icon(Icons.pause_circle_outline), label: const Text('Suspend for now')),
          const SizedBox(height: 40),
          // Far away from the other buttons, and the name must be typed.
          Container(padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(color: const Color(0xFFFFE1E1), borderRadius: BorderRadius.circular(14),
              border: Border.all(color: const Color(0xFFB42318))),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              const Row(children: [
                Icon(Icons.warning_amber_rounded, color: Color(0xFFB42318)), SizedBox(width: 8),
                Expanded(child: Text('Careful', style: TextStyle(color: Color(0xFFB42318), fontSize: 16, fontWeight: FontWeight.bold))),
              ]),
              const SizedBox(height: 4),
              const Text('Only when the rider no longer works for SmileYobu. For a short time, use "Suspend for now".',
                style: TextStyle(color: Color(0xFF7A271A))),
              const SizedBox(height: 10),
              FilledButton.icon(onPressed: board.busy ? null : () => _remove(r),
                style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB42318), foregroundColor: Colors.white),
                icon: const Icon(Icons.person_remove_outlined), label: const Text('Remove this rider')),
            ])),
        ],
      ]));
  });
}

/// Nobody is removed by mistake: the name must be typed.
class _TypeName extends StatefulWidget {
  const _TypeName({required this.name});
  final String name;
  @override
  State<_TypeName> createState() => _TypeNameState();
}

class _TypeNameState extends State<_TypeName> {
  final typed = TextEditingController();

  static String _plain(String s) => s.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

  @override
  void dispose() {
    typed.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    // Without a name on the account, the word REMOVE.
    final word = _plain(widget.name).isEmpty ? 'REMOVE' : widget.name.trim();
    final right = _plain(typed.text) == _plain(word);
    return AlertDialog(
      icon: const Icon(Icons.warning_amber_rounded, size: 40, color: Color(0xFFB42318)),
      title: const Text('Are you sure?'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Type "$word" to remove this rider.'),
        const SizedBox(height: 12),
        TextField(controller: typed, autofocus: true, autocorrect: false, onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(border: OutlineInputBorder())),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context, false), child: const Text('Go back')),
        FilledButton(style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB42318), foregroundColor: Colors.white),
          onPressed: right ? () => Navigator.pop(context, true) : null, child: const Text('Remove')),
      ]);
  }
}

/// Riders who have stopped.
class FormerRidersPage extends StatefulWidget {
  const FormerRidersPage({super.key});
  @override
  State<FormerRidersPage> createState() => _FormerRidersPageState();
}

class _FormerRidersPageState extends State<FormerRidersPage> {
  List<Map<String, dynamic>>? list;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await DispatchServer.formerRiders();
      if (mounted) setState(() { list = r; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _back(Map<String, dynamic> r) async {
    final yes = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: Text('Bring ${r['name']} back as a rider?'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Bring back')),
      ]));
    if (yes != true || !mounted) return;
    await DispatchBoard.instance.run(context, () => DispatchServer.suspendRider('${r['user_id']}', false, ''));
    await _load();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Riders who have stopped')),
    body: ListView(padding: const EdgeInsets.all(12), children: [
      if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
      if (list == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
      if (list != null && list!.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('Nobody has stopped.')),
      for (final r in list ?? const <Map<String, dynamic>>[]) Card(child: ListTile(
        title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('Stopped ${_day(r['left_at'])} · ${r['reason'] ?? ''}\n${r['phone'] ?? ''}\nDocuments may be deleted from ${_day(r['keep_until'])}'),
        isThreeLine: true,
        trailing: DispatchServer.isAdmin ? TextButton(onPressed: () => _back(r), child: const Text('Bring back')) : null)),
    ]));
}

/// Riders who want another vehicle.
class VehicleRequestsPage extends StatefulWidget {
  const VehicleRequestsPage({super.key});
  @override
  State<VehicleRequestsPage> createState() => _VehicleRequestsPageState();
}

class _VehicleRequestsPageState extends State<VehicleRequestsPage> {
  List<Map<String, dynamic>>? list;
  String? error;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await DispatchServer.vehicleRequests();
      if (mounted) setState(() { list = r; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _decide(Map<String, dynamic> q, bool approve) async {
    var note = '';
    String? bike;
    if (!approve) {
      final n = await showDialog<String>(context: context, builder: (_) => const ReasonDialog(
        title: 'Why not?', options: ['The photo is not clear', 'Documents missing or expired', 'The vehicle is not safe',
          'No SmileYobu motorbike is free'], confirm: 'Reject', back: 'Go back'));
      if (n == null) return;
      note = n;
    } else if (q['kind'] == 'smileyobu_motorbike') {
      final fleet = await DispatchServer.fleet();
      final free = DispatchServer.listOf(fleet['motorbikes'])
          .where((m) => m['active'] == true && m['rider_id'] == null && m['owned_by_rider'] != true).toList();
      if (!mounted) return;
      if (free.isEmpty) {
        ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('No SmileYobu motorbike is free. Add one in Fleet first.')));
        return;
      }
      bike = await showDialog<String>(context: context, builder: (d) => SimpleDialog(title: const Text('Give a motorbike'), children: [
        for (final m in free) SimpleDialogOption(onPressed: () => Navigator.pop(d, '${m['id']}'),
          child: Text('${m['plate']} · ${m['colour'] ?? ''} ${m['model'] ?? ''}')),
      ]));
      if (bike == null) return;
    }
    if (!mounted) return;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final a = await DispatchServer.decideVehicle('${q['id']}', approve, note, motorbikeId: bike);
      messenger.showSnackBar(SnackBar(content: Text('${a['message'] ?? 'Saved'}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
    await _load();
    if (mounted) setState(() => busy = false);
  }

  Widget _card(Map<String, dynamic> q) {
    final pending = q['status'] == 'pending';
    final lines = [
      if (q['plate'] != null) 'Plate ${q['plate']}',
      if (q['colour'] != null || q['model'] != null) '${q['colour'] ?? ''} ${q['model'] ?? ''}'.trim(),
      if (q['insurance_expiry'] != null) 'Insurance until ${_day(q['insurance_expiry'])}',
      if (q['road_licence_expiry'] != null) 'Road licence until ${_day(q['road_licence_expiry'])}',
      if (q['licence_number'] != null) 'Driving licence ${q['licence_number']} until ${_day(q['licence_expiry'])}',
      if (q['checks_confirmed'] == true) 'The rider confirms that it is safe',
      if (q['note'] != null) 'Note: ${q['note']}',
    ];
    return Card(child: Padding(padding: const EdgeInsets.all(14), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text('${q['name']}', style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
      Text('${q['phone'] ?? ''} · asked ${_day(q['created_at'])}'),
      const SizedBox(height: 6),
      Text('${pending ? 'Now: ${vehicleName(q['now_kind'])}\n' : ''}Wants: ${vehicleName(q['kind'])}',
        style: const TextStyle(fontWeight: FontWeight.w600)),
      for (final l in lines) Text(l),
      if (pending) ...[
        const SizedBox(height: 8),
        if (q['photo_path'] != null) StoredPhoto(path: '${q['photo_path']}', label: 'Vehicle'),
        if (q['insurance_photo_path'] != null) StoredPhoto(path: '${q['insurance_photo_path']}', label: 'Insurance certificate'),
        if (q['licence_photo_path'] != null) StoredPhoto(path: '${q['licence_photo_path']}', label: 'Driving licence'),
        if (DispatchServer.isAdmin) Row(children: [
          Expanded(child: OutlinedButton(onPressed: busy ? null : () => _decide(q, false), child: const Text('Reject'))),
          const SizedBox(width: 10),
          Expanded(child: FilledButton(onPressed: busy ? null : () => _decide(q, true), child: const Text('Approve'))),
        ]) else const Text('Only an admin can decide.', style: TextStyle(color: Color(0xFF667085))),
      ] else Text(q['status'] == 'approved' ? 'Approved' : 'Rejected',
        style: TextStyle(fontWeight: FontWeight.bold, color: q['status'] == 'approved' ? const Color(0xFF187344) : const Color(0xFFB42318))),
    ])));
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('Change of vehicle')),
    body: RefreshIndicator(onRefresh: _load, child: ListView(physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(12), children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (list == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        if (list != null && list!.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('No requests.')),
        for (final q in list ?? const <Map<String, dynamic>>[]) _card(q),
      ])));
}
