import 'i18n/material.dart';
import 'info_button.dart';
import 'missing_dialog.dart';
import 'motorbike_options.dart';
import 'photo_capture.dart';
import 'supabase/dispatch_server.dart';

/// The three ways to ride with SmileYobu.
class RiderVehicle {
  static const kinds = ['own_motorbike', 'smileyobu_motorbike', 'bicycle'];
  static String name(Object? kind) => switch ('$kind') {
    'bicycle' => 'My own bicycle',
    'own_motorbike' => 'My own motorbike',
    _ => 'A SmileYobu motorbike',
  };
  static String share(Object? kind) => '$kind' == 'smileyobu_motorbike'
      ? 'You get 30%. SmileYobu pays fuel and maintenance.' : 'You keep 85% and pay your own costs.';
  static IconData icon(Object? kind) => '$kind' == 'bicycle' ? Icons.pedal_bike : Icons.two_wheeler;
  static const bicycleInfo = 'With a bicycle you get only short deliveries: up to 2 km to the pickup and up to 3 km from the pickup '
      'to the drop-off, one drop-off, small and medium packages. You do not need a driving licence, a number plate or insurance.';
}

/// Rider, at the top of Profile: "My vehicle".
class VehicleCard extends StatelessWidget {
  const VehicleCard({super.key});
  @override
  Widget build(BuildContext context) => Card(child: ListTile(
    leading: const Icon(Icons.two_wheeler),
    title: const Text('My vehicle', style: TextStyle(fontWeight: FontWeight.w600)),
    subtitle: const Text('Change between motorbike and bicycle'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const VehiclePage()))));
}

/// Rider: the vehicle now, and a request for another one. An admin approves it.
class VehiclePage extends StatefulWidget {
  const VehiclePage({super.key});
  @override
  State<VehiclePage> createState() => _VehiclePageState();
}

class _VehiclePageState extends State<VehiclePage> {
  Map<String, dynamic>? data;
  String? error, kind;
  bool busy = false, checks = false;
  String colour = '', model = '';
  final plate = TextEditingController(), licence = TextEditingController();
  final photos = <String, String>{};
  final dates = <String, DateTime>{};

  @override
  void initState() {
    super.initState();
    _run(DispatchServer.vehicle);
  }

  @override
  void dispose() {
    plate.dispose();
    licence.dispose();
    super.dispose();
  }

  Future<bool> _run(Future<Map<String, dynamic>> Function() action) async {
    setState(() { busy = true; error = null; });
    try {
      final r = await action();
      if (mounted) setState(() => data = r);
      return true;
    } catch (e) {
      if (!mounted) return false;
      final text = DispatchServer.friendly(e);
      if (data == null) {
        setState(() => error = text);
      } else {
        await showMissing(context, !text.startsWith('Still missing: ') ? [text]
            : [for (final x in text.substring(15).split(', ')) '${x[0].toUpperCase()}${x.substring(1)}']);
      }
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  static String _iso(DateTime? d) => d == null
      ? '' : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Future<void> _send() async {
    final sent = await _run(() => DispatchServer.requestVehicle({
      'kind': kind, 'colour': colour, 'model': model, 'plate': plate.text.trim(),
      'photo_path': photos['photo_path'] ?? '', 'insurance_photo_path': photos['insurance_photo_path'] ?? '',
      'insurance_expiry': _iso(dates['insurance_expiry']), 'road_licence_expiry': _iso(dates['road_licence_expiry']),
      'licence_number': licence.text.trim(), 'licence_expiry': _iso(dates['licence_expiry']),
      'licence_photo_path': photos['licence_photo_path'] ?? '', 'checks_confirmed': checks,
    }));
    if (sent && mounted) {
      setState(() => kind = null);
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Request sent. SmileYobu will check it.')));
    }
  }

  Future<void> _addPhoto(String field) async {
    final local = await SpectrumPhotos.choose(context, prefix: 'vehicle');
    if (local == null || !mounted) return;
    setState(() => busy = true);
    try {
      final path = await DispatchServer.uploadPhoto(local, field.replaceAll('_path', ''));
      if (mounted) setState(() => photos[field] = path);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Could not upload the photo: ${DispatchServer.friendly(e)}')));
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _photo(String field, String label) {
    final has = photos.containsKey(field);
    return Card(margin: const EdgeInsets.only(bottom: 12), child: ListTile(
      leading: Icon(has ? Icons.check_circle : Icons.add_a_photo_outlined, color: has ? const Color(0xFF187344) : null),
      title: Text('$label *'),
      subtitle: Text(has ? 'Photo added' : 'No photo yet'),
      trailing: TextButton(onPressed: busy ? null : () => _addPhoto(field), child: Text(has ? 'Replace' : 'Add photo'))));
  }

  Widget _date(String field, String label, {bool required = true}) {
    final d = dates[field];
    final now = DateTime.now();
    return Padding(padding: const EdgeInsets.only(bottom: 12), child: InkWell(
      onTap: () async {
        final chosen = await showDatePicker(context: context, initialDate: d ?? now,
          firstDate: DateTime(now.year, now.month, now.day), lastDate: DateTime(now.year + 20));
        if (chosen != null && mounted) setState(() => dates[field] = chosen);
      },
      child: InputDecorator(
        decoration: InputDecoration(labelText: required ? '$label *' : label, border: const OutlineInputBorder(),
          suffixIcon: const Icon(Icons.calendar_today_outlined)),
        child: Text(d == null ? 'Choose a date' : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}'))));
  }

  Widget _box(TextEditingController c, String label) => Padding(padding: const EdgeInsets.only(bottom: 12), child: TextField(
    controller: c, textCapitalization: TextCapitalization.characters,
    decoration: InputDecoration(labelText: '$label *', border: const OutlineInputBorder())));

  Widget _requestCard(Map<String, dynamic> q) {
    final status = '${q['status']}', note = '${q['note'] ?? ''}'.trim();
    final (Color bg, Color fg, IconData icon, String title) = switch (status) {
      'pending' => (const Color(0xFFDCEBFF), const Color(0xFF1656A0), Icons.hourglass_top, 'SmileYobu is checking your request'),
      'approved' => (const Color(0xFFD9F3E3), const Color(0xFF187344), Icons.verified, 'Your request was approved'),
      _ => (const Color(0xFFFFF1B8), const Color(0xFF806000), Icons.info_outline, 'Your request was not accepted'),
    };
    return Card(color: bg, child: Padding(padding: const EdgeInsets.all(12), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          Icon(icon, color: fg), const SizedBox(width: 10),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(title, style: TextStyle(color: fg, fontWeight: FontWeight.bold)),
            Text(RiderVehicle.name(q['kind']), style: TextStyle(color: fg)),
            if (note.isNotEmpty) Text('Note from SmileYobu: $note', style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
          ])),
        ]),
        if (status == 'pending') Align(alignment: AlignmentDirectional.centerEnd, child: TextButton(
          onPressed: busy ? null : () => _run(DispatchServer.cancelVehicleRequest), child: const Text('Take the request back'))),
      ])));
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final now = '${d?['kind'] ?? ''}';
    final q = DispatchServer.mapOrNull(d?['request']);
    final pending = q?['status'] == 'pending';
    final needsLicence = kind != null && kind != 'bicycle' && d?['needs_licence'] == true;
    final details = [d?['plate'], d?['colour'], d?['model']].map((e) => '${e ?? ''}'.trim()).where((e) => e.isNotEmpty).join(' · ');
    return Scaffold(
      appBar: AppBar(title: const Text('My vehicle')),
      body: d == null
          ? Center(child: error == null ? const CircularProgressIndicator()
              : Padding(padding: const EdgeInsets.all(24), child: Text(error!, textAlign: TextAlign.center)))
          : ListView(padding: const EdgeInsets.all(16), children: [
              if (busy) const LinearProgressIndicator(),
              Card(child: ListTile(
                leading: Icon(RiderVehicle.icon(now), size: 32, color: const Color(0xFF1656A0)),
                title: Text(RiderVehicle.name(now), style: const TextStyle(fontWeight: FontWeight.bold)),
                subtitle: Text('${details.isEmpty ? '' : '$details\n'}${RiderVehicle.share(now)}'))),
              if (q != null && q['status'] != 'cancelled') _requestCard(q),
              if (!pending) ...[
                const SizedBox(height: 12),
                const InfoHeading('Change my vehicle', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                  info: 'SmileYobu checks your request. Until it is approved you ride with your old vehicle. '
                      'Deliveries you already accepted keep the old share.'),
                for (final k in RiderVehicle.kinds) if (k != now) Card(
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12), side: BorderSide(
                    color: kind == k ? const Color(0xFFF59E0B) : Theme.of(context).colorScheme.outlineVariant, width: kind == k ? 2 : 1)),
                  child: ListTile(
                    leading: Icon(kind == k ? Icons.check_circle : RiderVehicle.icon(k), color: kind == k ? const Color(0xFFF59E0B) : null),
                    title: Text(RiderVehicle.name(k), style: const TextStyle(fontWeight: FontWeight.w600)),
                    subtitle: Text(RiderVehicle.share(k)),
                    trailing: k == 'bicycle' ? const InfoButton(RiderVehicle.bicycleInfo, title: 'Riding with a bicycle') : null,
                    onTap: () => setState(() { kind = k; colour = ''; model = ''; checks = false; photos.remove('photo_path'); }))),
                if (kind != null) const SizedBox(height: 12),
                if (kind == 'own_motorbike') ...[
                  _box(plate, 'Number plate'),
                  MotorbikeModelField(initial: model, required: true, onChanged: (v) => model = v),
                  const SizedBox(height: 12),
                ],
                if (kind == 'own_motorbike' || kind == 'bicycle') ...[
                  MotorbikeColourField(key: ValueKey('colour-$kind'), initial: colour, required: true, onChanged: (v) => colour = v),
                  const SizedBox(height: 12),
                  _photo('photo_path', kind == 'bicycle' ? 'Photo of the bicycle' : 'Photo of the motorbike (plate visible)'),
                ],
                if (kind == 'own_motorbike') ...[
                  _date('insurance_expiry', 'Insurance valid until'),
                  _photo('insurance_photo_path', 'Photo of the insurance certificate'),
                  _date('road_licence_expiry', 'Road licence valid until', required: false),
                ],
                if (needsLicence) ...[
                  _box(licence, 'Licence number'),
                  _date('licence_expiry', 'Licence valid until'),
                  _photo('licence_photo_path', 'Photo of your licence'),
                ],
                if (kind == 'own_motorbike' || kind == 'bicycle') CheckboxListTile(
                  contentPadding: EdgeInsets.zero, controlAffinity: ListTileControlAffinity.leading, value: checks,
                  onChanged: (v) => setState(() => checks = v ?? false),
                  title: Text(kind == 'bicycle' ? 'The brakes, lights, tyres and bell work, and I wear a helmet. *'
                      : 'The brakes, lights, tyres, horn and mirrors work. SmileYobu may check the motorbike before I start. *')),
                if (kind != null) Padding(padding: const EdgeInsets.only(top: 12), child: FilledButton(
                  style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                  onPressed: busy ? null : _send, child: const Text('Send request'))),
              ],
              const SizedBox(height: 24),
            ]),
    );
  }
}
