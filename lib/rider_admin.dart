import 'dart:async';

import 'package:flutter/material.dart';

import 'info_button.dart';
import 'motorbike_options.dart';
import 'online_bookings_page.dart' show DispatchRidersTab;
import 'photo_capture.dart';
import 'signups_page.dart';
import 'supabase/dispatch_server.dart';

/// Dispatch "Riders" tab: the live riders, rider applications and the motorbike fleet.
/// Dispatch can view everything; only an admin can approve riders and change the fleet.
class DispatchPeopleTab extends StatelessWidget {
  const DispatchPeopleTab({super.key});

  @override
  Widget build(BuildContext context) => const DefaultTabController(
    length: 3,
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      TabBar(tabs: [Tab(text: 'Riders'), Tab(text: 'Applications'), Tab(text: 'Fleet')]),
      Expanded(child: TabBarView(children: [DispatchRidersTab(), RiderApplicationsTab(), FleetTab()])),
    ]),
  );
}

String _date(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  if (d == null) return '–';
  return '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
}

/// Days until a date (negative = past); null when no date.
int? _daysLeft(Object? iso) {
  final d = DateTime.tryParse('${iso ?? ''}');
  if (d == null) return null;
  final now = DateTime.now();
  return DateTime(d.year, d.month, d.day).difference(DateTime(now.year, now.month, now.day)).inDays;
}

/// "valid until 12/03/2027", in orange within 30 days and red when expired.
Widget _expiry(String label, Object? iso) {
  final days = _daysLeft(iso);
  final color = days == null ? null : days < 0 ? const Color(0xFFB42318) : days <= 30 ? const Color(0xFFB54708) : null;
  final note = days == null ? '' : days < 0 ? ' · EXPIRED' : days <= 30 ? ' · expires in $days days' : '';
  return Text('$label ${_date(iso)}$note', style: TextStyle(color: color, fontWeight: color == null ? null : FontWeight.bold));
}

void _snack(BuildContext context, String m) =>
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

// ---------------------------------------------------------------------------
// Applications

class RiderApplicationsTab extends StatefulWidget {
  const RiderApplicationsTab({super.key});
  @override
  State<RiderApplicationsTab> createState() => _RiderApplicationsTabState();
}

class _RiderApplicationsTabState extends State<RiderApplicationsTab> {
  List<Map<String, dynamic>>? list;
  String? error;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    _load();
    // New applications appear by themselves.
    timer = Timer.periodic(const Duration(seconds: 20), (_) => _load());
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final rows = await DispatchServer.applications();
      if (mounted) setState(() { list = rows; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  static (String, Color) statusLabel(String s) => switch (s) {
    'submitted' => ('Waiting for review', const Color(0xFF1656A0)),
    'changes_requested' => ('Changes requested', const Color(0xFFB54708)),
    'approved' => ('Approved', const Color(0xFF187344)),
    'rejected' => ('Rejected', const Color(0xFFB42318)),
    _ => (s, const Color(0xFF667085)),
  };

  @override
  Widget build(BuildContext context) {
    final rows = list;
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(12), children: [
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (rows == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        if (rows != null) const Padding(padding: EdgeInsets.fromLTRB(4, 4, 4, 4),
          child: Text('In the app', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
        if (rows != null && rows.isEmpty) const Padding(padding: EdgeInsets.all(12),
          child: Text('No applications yet. People apply from Profile → "Apply to ride with SmileYobu".')),
        for (final a in rows ?? const <Map<String, dynamic>>[]) Builder(builder: (context) {
          final (label, color) = statusLabel('${a['status']}');
          return Card(child: ListTile(
            leading: Icon(a['vehicle'] == 'bicycle' ? Icons.pedal_bike : a['own_motorbike'] == true ? Icons.two_wheeler : Icons.person_outline, color: color),
            title: Text('${a['first_name'] ?? ''} ${a['surname'] ?? ''}'.trim(), style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Text('$label · sent ${_date(a['submitted_at'])}\n${a['phone'] ?? ''} · ${a['address'] ?? ''}'
                '${a['website'] is Map ? '\nAlso applied on the website on ${_date((a['website'] as Map)['created_at'])}' : ''}'),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () async {
              await Navigator.push(context, MaterialPageRoute(builder: (_) => ApplicationReviewPage(application: a)));
              _load();
            },
          ));
        }),
        // Pre-launch applications from smileyobu.com.
        const WebsiteRiderApplications(),
      ]),
    );
  }
}

/// A stored photo (private documents load through a link valid for one hour).
class StoredPhoto extends StatelessWidget {
  const StoredPhoto({super.key, required this.path, required this.label, this.public = false});
  final String? path;
  final String label;
  final bool public;

  @override
  Widget build(BuildContext context) {
    if (path == null || path!.isEmpty) {
      return ListTile(dense: true, contentPadding: EdgeInsets.zero, leading: const Icon(Icons.image_not_supported_outlined),
        title: Text('$label: not added'));
    }
    return FutureBuilder<String?>(
      future: DispatchServer.photoLink(path, public: public),
      builder: (context, snapshot) {
        final url = snapshot.data;
        return Padding(
          padding: const EdgeInsets.only(bottom: 10),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
            const SizedBox(height: 4),
            if (url == null)
              snapshot.connectionState == ConnectionState.done
                  ? const Text('Could not open this photo.')
                  : const LinearProgressIndicator()
            else GestureDetector(
              onTap: () => showDialog<void>(context: context, builder: (dialog) => Dialog(
                insetPadding: const EdgeInsets.all(8),
                child: InteractiveViewer(child: Image.network(url, fit: BoxFit.contain)),
              )),
              child: ClipRRect(borderRadius: BorderRadius.circular(10),
                child: Image.network(url, height: 160, fit: BoxFit.cover,
                  errorBuilder: (_, __, ___) => const Text('Could not open this photo.'))),
            ),
          ]),
        );
      },
    );
  }
}

class ApplicationReviewPage extends StatefulWidget {
  const ApplicationReviewPage({super.key, required this.application});
  final Map<String, dynamic> application;
  @override
  State<ApplicationReviewPage> createState() => _ApplicationReviewPageState();
}

class _ApplicationReviewPageState extends State<ApplicationReviewPage> {
  bool busy = false;
  Map<String, dynamic> get a => widget.application;

  Widget _line(String label, Object? value) {
    final text = '${value ?? ''}'.trim();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 130, child: Text(label, style: const TextStyle(color: Color(0xFF667085)))),
        Expanded(child: Text(text.isEmpty || text == 'null' ? '–' : text)),
      ]),
    );
  }

  Widget _section(String title, List<Widget> children) => Card(child: Padding(
    padding: const EdgeInsets.all(14),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
      const SizedBox(height: 6),
      ...children,
    ]),
  ));

  Future<String?> _note(String title, String hint) {
    final controller = TextEditingController();
    return showDialog<String>(context: context, builder: (dialog) => StatefulBuilder(builder: (dialog, update) => AlertDialog(
      title: Text(title),
      content: TextField(controller: controller, maxLength: 500, maxLines: 3, onChanged: (_) => update(() {}),
        decoration: InputDecoration(labelText: hint, border: const OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('Cancel')),
        FilledButton(onPressed: controller.text.trim().isEmpty ? null : () => Navigator.pop(dialog, controller.text.trim()),
          child: const Text('Send')),
      ],
    )));
  }

  Future<void> _decide(String decision) async {
    String note = '';
    String? bike;
    if (decision == 'approve') {
      if (a['own_motorbike'] != true && a['vehicle'] != 'bicycle') {
        final fleet = await DispatchServer.fleet();
        final free = DispatchServer.listOf(fleet['motorbikes'])
            .where((m) => m['active'] == true && m['rider_id'] == null && m['owned_by_rider'] != true).toList();
        if (!mounted) return;
        final choice = await showDialog<String>(context: context, builder: (dialog) => SimpleDialog(
          title: const Text('Give a motorbike'),
          children: [
            for (final m in free) SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, '${m['id']}'),
              child: Text('${m['plate']} · ${m['colour'] ?? ''} ${m['model'] ?? ''}'),
            ),
            SimpleDialogOption(
              onPressed: () => Navigator.pop(dialog, ''),
              child: Text(free.isEmpty ? 'No free motorbike – approve now, assign later in Fleet' : 'Assign later in Fleet'),
            ),
          ],
        ));
        if (choice == null) return;
        bike = choice.isEmpty ? null : choice;
      }
    } else {
      final n = await _note(decision == 'changes' ? 'Ask for changes' : 'Reject application',
        decision == 'changes' ? 'What should they change?' : 'Reason (shown to the applicant)');
      if (n == null) return;
      note = n;
    }
    setState(() => busy = true);
    try {
      final face = '${a['face_photo_path'] ?? ''}';
      final answer = await DispatchServer.reviewApplication('${a['id']}', decision, note,
        motorbikeId: bike, photoUrl: face.isEmpty ? null : DispatchServer.publicPhotoUrl(face));
      if (!mounted) return;
      _snack(context, '${answer['message'] ?? 'Saved'}');
      Navigator.pop(context);
    } catch (e) {
      if (mounted) _snack(context, DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final status = '${a['status']}';
    final canDecide = DispatchServer.isAdmin && (status == 'submitted' || status == 'changes_requested');
    final (label, color) = _RiderApplicationsTabState.statusLabel(status);
    return Scaffold(
      appBar: AppBar(title: Text('${a['first_name'] ?? ''} ${a['surname'] ?? ''}'.trim())),
      body: ListView(padding: const EdgeInsets.all(12), children: [
        Text(label, style: TextStyle(color: color, fontWeight: FontWeight.bold, fontSize: 16)),
        if ('${a['review_note'] ?? ''}'.trim().isNotEmpty && '${a['review_note']}' != 'null')
          Text('Note: ${a['review_note']}'),
        const SizedBox(height: 8),
        _section('About', [
          StoredPhoto(path: a['face_photo_path'] as String?, label: 'Photo', public: true),
          _line('Name', '${a['first_name'] ?? ''} ${a['surname'] ?? ''}'),
          _line('Date of birth', _date(a['date_of_birth'])),
          _line('Phone', a['phone']),
          _line('Email', a['email']),
          _line('Lives in', a['address']),
        ]),
        _section('Identity document', [
          _line('Nationality', a['nationality']),
          _line('Type', a['id_type'] == 'Other' ? 'Other: ${a['id_type_other'] ?? ''}'
              : a['id_type'] == 'ID card' ? 'National ID card'
              : a['id_type'] == 'Residence permit' ? 'Residence permit (non-Gambian ID card)' : a['id_type']),
          _line('Number', a['id_number']),
          _expiry('Valid until', a['id_expiry']),
          const SizedBox(height: 6),
          StoredPhoto(path: a['id_front_path'] as String?,
            label: a['id_type'] == 'Passport' ? 'Information (bio) page' : 'Front'),
          if (a['id_type'] != 'Passport') StoredPhoto(path: a['id_back_path'] as String?, label: 'Back'),
          if (a['nationality'] == 'Non-Gambian') ...[
            _line('Work permit number', a['work_permit_number']),
            _line('Work permit valid until', _date(a['work_permit_expiry'])),
            StoredPhoto(path: a['work_permit_path'] as String?, label: 'Work permit'),
          ],
        ]),
        if (a['vehicle'] != 'bicycle') _section('Driving licence', [
          _line('Number', a['licence_number']),
          _line('Category', a['licence_category']),
          _expiry('Valid until', a['licence_expiry']),
          _line('Confirmed valid', a['licence_valid_confirmed'] == true ? 'Yes' : 'No'),
          const SizedBox(height: 6),
          StoredPhoto(path: a['licence_photo_path'] as String?, label: 'Licence'),
        ]),
        _section('Emergency contact and guarantor', [
          _line('Emergency', '${a['emergency_name'] ?? ''} (${a['emergency_relationship'] ?? '–'}) · ${a['emergency_phone'] ?? ''}'),
          _line('Guarantor', a['guarantor_name'] == null ? 'None given'
              : '${a['guarantor_name']} (${a['guarantor_relationship'] ?? '–'}) · ${a['guarantor_phone'] ?? ''} · '
                '${a['guarantor_address'] ?? ''}'),
        ]),
        _section('Earnings paid to', [
          _line('Method', a['payout_method']),
          if (a['payout_method'] == 'Bank account') _line('Bank', a['payout_bank']),
          _line(a['payout_method'] == 'Bank account' ? 'Account holder' : 'Wallet holder', a['payout_name']),
          _line(a['payout_method'] == 'Bank account' ? 'Account number' : 'Wallet number', a['payout_number']),
          if (a['payout_method'] == 'Bank account') _line('BBAN', a['payout_bban']),
        ]),
        if (a['vehicle'] == 'bicycle') _section('Bicycle', [
          _line('Own bicycle', 'Yes – short deliveries only, keeps 85% of each delivery charge'),
          _line('Colour', a['bike_colour']),
          _line('Brakes, lights, tyres, bell, helmet', a['bike_checks_confirmed'] == true ? 'Rider confirms' : null),
          StoredPhoto(path: a['bike_photo_path'] as String?, label: 'Bicycle'),
        ]) else _section('Motorbike', a['own_motorbike'] == true ? [
          _line('Own motorbike', 'Yes – keeps 85% of each delivery charge'),
          _line('Plate', a['bike_plate']),
          _line('Model / colour', '${a['bike_model'] ?? ''} ${a['bike_colour'] ?? ''}'),
          _expiry('Insurance until', a['bike_insurance_expiry']),
          _expiry('Road licence until', a['bike_road_licence_expiry']),
          const SizedBox(height: 6),
          _line('Condition', switch ('${a['bike_condition'] ?? ''}') {
            'good' => 'Good – ready to ride', 'small_repairs' => 'Needs small repairs',
            'big_repairs' => 'Needs big repairs', _ => null }),
          _line('Brakes, lights, tyres, horn, mirrors', a['bike_checks_confirmed'] == true ? 'Rider confirms they work' : null),
          StoredPhoto(path: a['bike_photo_path'] as String?, label: 'Motorbike'),
          StoredPhoto(path: a['bike_insurance_photo_path'] as String?, label: 'Insurance certificate'),
        ] : [
          _line('Own motorbike', 'No – will use a SmileYobu motorbike (30% of each delivery charge)'),
        ]),
        const SizedBox(height: 12),
        if (canDecide) ...[
          FilledButton.icon(
            style: FilledButton.styleFrom(backgroundColor: const Color(0xFF187344), foregroundColor: Colors.white,
              minimumSize: const Size(0, 48)),
            onPressed: busy ? null : () => _decide('approve'),
            icon: const Icon(Icons.verified_outlined),
            label: const Text('Approve as rider'),
          ),
          const SizedBox(height: 8),
          OutlinedButton(onPressed: busy ? null : () => _decide('changes'), child: const Text('Ask for changes')),
          TextButton(onPressed: busy ? null : () => _decide('reject'),
            child: const Text('Reject', style: TextStyle(color: Color(0xFFB42318)))),
        ] else if (!DispatchServer.isAdmin && (status == 'submitted' || status == 'changes_requested'))
          const Text('Only an admin can approve or reject applications.', style: TextStyle(color: Color(0xFF667085))),
        const SizedBox(height: 24),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// Fleet

class FleetTab extends StatefulWidget {
  const FleetTab({super.key});
  @override
  State<FleetTab> createState() => _FleetTabState();
}

class _FleetTabState extends State<FleetTab> {
  Map<String, dynamic>? data;
  String? error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.fleet();
      if (mounted) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _open([Map<String, dynamic>? bike]) async {
    final d = data;
    if (d == null) return;
    await Navigator.push(context, MaterialPageRoute(builder: (_) => MotorbikePage(
      bike: bike, riders: DispatchServer.listOf(d['riders']), isAdmin: d['is_admin'] == true)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final bikes = DispatchServer.listOf(d?['motorbikes']);
    final admin = d?['is_admin'] == true;
    return Scaffold(
      floatingActionButton: admin ? FloatingActionButton.extended(
        onPressed: () => _open(),
        icon: const Icon(Icons.add),
        label: const Text('Add motorbike'),
      ) : null,
      body: RefreshIndicator(
        onRefresh: _load,
        child: ListView(padding: const EdgeInsets.fromLTRB(12, 12, 12, 90), children: [
          const InfoHeading('Motorbikes', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            info: 'SmileYobu motorbikes and riders\' own motorbikes. Dates turn orange 30 days before they expire and '
                'red when expired; a rider cannot go online with expired insurance or road licence. Only an admin can '
                'add motorbikes or give them to riders.'),
          if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
          if (d == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
          if (d != null && bikes.isEmpty) const Padding(padding: EdgeInsets.all(12), child: Text('No motorbikes yet.')),
          for (final m in bikes) Card(child: ListTile(
            leading: Icon(Icons.two_wheeler, color: m['active'] == true ? const Color(0xFF1656A0) : Colors.grey),
            title: Text('${m['plate']} · ${m['colour'] ?? ''} ${m['model'] ?? ''}'.trim(),
              style: const TextStyle(fontWeight: FontWeight.w600)),
            subtitle: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(m['rider_name'] == null ? 'Not assigned' : 'Rider: ${m['rider_name']}'
                  '${m['owned_by_rider'] == true ? ' (own motorbike)' : ''}'),
              _expiry('Insurance until', m['insurance_expiry']),
              _expiry('Road licence until', m['road_licence_expiry']),
              if (m['active'] != true) const Text('Not in use'),
            ]),
            isThreeLine: true,
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _open(m),
          )),
        ]),
      ),
    );
  }
}

class MotorbikePage extends StatefulWidget {
  const MotorbikePage({super.key, this.bike, required this.riders, required this.isAdmin});
  final Map<String, dynamic>? bike;
  final List<Map<String, dynamic>> riders;
  final bool isAdmin;
  @override
  State<MotorbikePage> createState() => _MotorbikePageState();
}

class _MotorbikePageState extends State<MotorbikePage> {
  late final plate = TextEditingController(text: '${widget.bike?['plate'] ?? ''}');
  late final model = TextEditingController(text: '${widget.bike?['model'] ?? ''}'.replaceAll('null', ''));
  late final colour = TextEditingController(text: '${widget.bike?['colour'] ?? ''}'.replaceAll('null', ''));
  late final notes = TextEditingController(text: '${widget.bike?['notes'] ?? ''}'.replaceAll('null', ''));
  late DateTime? insurance = DateTime.tryParse('${widget.bike?['insurance_expiry'] ?? ''}');
  late DateTime? roadLicence = DateTime.tryParse('${widget.bike?['road_licence_expiry'] ?? ''}');
  late DateTime? service = DateTime.tryParse('${widget.bike?['last_service'] ?? ''}');
  late bool active = widget.bike?['active'] != false;
  late String? rider = widget.bike?['rider_id'] as String?;
  String? photoPath;
  bool busy = false;

  @override
  void dispose() {
    plate.dispose(); model.dispose(); colour.dispose(); notes.dispose();
    super.dispose();
  }

  static String _iso(DateTime? d) => d == null
      ? '' : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Widget _dateField(String label, DateTime? value, ValueChanged<DateTime?> set, {bool past = false}) {
    final now = DateTime.now();
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: !widget.isAdmin ? null : () async {
          final chosen = await showDatePicker(context: context,
            firstDate: DateTime(now.year - 10), lastDate: DateTime(now.year + 20),
            initialDate: value ?? now);
          if (chosen != null) setState(() => set(chosen));
        },
        child: InputDecorator(
          decoration: InputDecoration(labelText: label, border: const OutlineInputBorder(),
            suffixIcon: const Icon(Icons.calendar_today_outlined)),
          child: Text(value == null ? 'Not set' : _date(value.toIso8601String())),
        ),
      ),
    );
  }

  Future<void> _photo() async {
    final local = await SpectrumPhotos.choose(context, prefix: 'motorbike');
    if (local == null || !mounted) return;
    setState(() => busy = true);
    try {
      final path = await DispatchServer.uploadPhoto(local, 'motorbike');
      if (mounted) setState(() => photoPath = path);
    } catch (e) {
      if (mounted) _snack(context, DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _save() async {
    setState(() => busy = true);
    try {
      final answer = await DispatchServer.saveMotorbike({
        'id': widget.bike?['id'] ?? '',
        'plate': plate.text.trim(), 'model': model.text.trim(), 'colour': colour.text.trim(),
        'photo_path': photoPath ?? '', 'notes': notes.text.trim(), 'active': active,
        'insurance_expiry': _iso(insurance), 'road_licence_expiry': _iso(roadLicence), 'last_service': _iso(service),
      });
      final id = '${answer['id'] ?? widget.bike?['id'] ?? ''}';
      if (id.isNotEmpty && rider != widget.bike?['rider_id']) {
        await DispatchServer.assignMotorbike(id, rider);
      }
      if (!mounted) return;
      _snack(context, 'Motorbike saved');
      Navigator.pop(context);
    } catch (e) {
      if (mounted) _snack(context, DispatchServer.friendly(e));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final admin = widget.isAdmin;
    final existingPhoto = widget.bike?['photo_path'] as String?;
    return Scaffold(
      appBar: AppBar(title: Text(widget.bike == null ? 'Add motorbike' : '${widget.bike!['plate']}')),
      body: AbsorbPointer(absorbing: busy, child: ListView(padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        if (!admin) const Padding(padding: EdgeInsets.only(bottom: 10),
          child: Text('Only an admin can change motorbikes.', style: TextStyle(color: Color(0xFF667085)))),
        TextField(controller: plate, enabled: admin, textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(labelText: 'Number plate *', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        MotorbikeModelField(initial: model.text, enabled: admin, onChanged: (v) => model.text = v),
        const SizedBox(height: 10),
        MotorbikeColourField(initial: colour.text, enabled: admin, onChanged: (v) => colour.text = v),
        const SizedBox(height: 10),
        _dateField('Insurance valid until', insurance, (d) => insurance = d),
        _dateField('Road licence valid until', roadLicence, (d) => roadLicence = d),
        _dateField('Last service', service, (d) => service = d, past: true),
        DropdownButtonFormField<String?>(
          initialValue: widget.riders.any((r) => r['user_id'] == rider) ? rider : null,
          decoration: const InputDecoration(labelText: 'Rider', border: OutlineInputBorder()),
          items: [
            const DropdownMenuItem<String?>(value: null, child: Text('Not assigned')),
            for (final r in widget.riders) DropdownMenuItem<String?>(value: '${r['user_id']}', child: Text('${r['name']}')),
          ],
          onChanged: admin ? (v) => setState(() => rider = v) : null,
        ),
        const SizedBox(height: 10),
        TextField(controller: notes, enabled: admin, maxLines: 2,
          decoration: const InputDecoration(labelText: 'Notes', border: OutlineInputBorder())),
        SwitchListTile(contentPadding: EdgeInsets.zero, value: active, title: const Text('In use'),
          onChanged: admin ? (v) => setState(() => active = v) : null),
        if (existingPhoto != null && photoPath == null) StoredPhoto(path: existingPhoto, label: 'Photo'),
        if (photoPath != null) const Text('New photo added', style: TextStyle(color: Color(0xFF187344))),
        if (admin) ...[
          OutlinedButton.icon(onPressed: _photo, icon: const Icon(Icons.add_a_photo_outlined),
            label: Text(existingPhoto == null ? 'Add a photo' : 'Replace the photo')),
          const SizedBox(height: 16),
          FilledButton(style: FilledButton.styleFrom(minimumSize: const Size(0, 48)), onPressed: _save,
            child: const Text('Save motorbike')),
        ],
      ])),
    );
  }
}
