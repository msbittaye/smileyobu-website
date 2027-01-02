import 'i18n/material.dart';
import 'info_button.dart';
import 'photo_capture.dart';
import 'supabase/dispatch_server.dart';

/// The papers of a rider (SQL 74): names, colours and dates, the same for the rider and for Dispatch.
class RiderPaper {
  static String name(Object? kind) => switch ('$kind') {
    'photo' => 'Profile photo',
    'licence' => 'Driving licence',
    'insurance' => 'Motorbike insurance',
    'road_licence' => 'Road licence',
    'id_card' => 'Identity document',
    'work_permit' => 'Work permit',
    _ => 'Document',
  };
  static IconData icon(Object? kind) => switch ('$kind') {
    'photo' => Icons.person_outline,
    'licence' => Icons.badge_outlined,
    'insurance' => Icons.shield_outlined,
    'road_licence' => Icons.two_wheeler,
    _ => Icons.description_outlined,
  };
  static String day(Object? iso) {
    final d = DateTime.tryParse('${iso ?? ''}');
    return d == null ? '' : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}';
  }
  static String iso(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Text and colour for the expiry date. Good news is never red.
  static (String, Color?) validity(Object? expiry, Object? days, {bool dark = false}) {
    if (expiry == null) return ('No expiry date', null);
    final n = days is num ? days.toInt() : 999;
    final red = dark ? const Color(0xFFFF9A8F) : const Color(0xFFB42318), amber = dark ? const Color(0xFFFFC266) : const Color(0xFFB45309),
        green = dark ? const Color(0xFF6FDC9A) : const Color(0xFF187344);
    if (n < 0) return ('Expired on ${day(expiry)}', red);
    if (n == 0) return ('Expires today', red);
    if (n <= 30) return ('Valid until ${day(expiry)} · $n days left', amber);
    return ('Valid until ${day(expiry)}', green);
  }

  /// Opens a stored photo in full size.
  static Future<void> open(BuildContext context, Object? kind, String path) async {
    final url = path.startsWith('http') ? path : await DispatchServer.photoLink(path, public: '$kind' == 'photo');
    if (!context.mounted) return;
    if (url == null) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(content: Text('Could not open this photo.')));
      return;
    }
    await showDialog<void>(context: context, builder: (dialog) => Dialog(insetPadding: const EdgeInsets.all(8),
      child: Stack(alignment: Alignment.topRight, children: [
        InteractiveViewer(child: Image.network(url, fit: BoxFit.contain,
          errorBuilder: (_, __, ___) => const Padding(padding: EdgeInsets.all(32), child: Text('Could not open this photo.')))),
        IconButton.filledTonal(onPressed: () => Navigator.pop(dialog), icon: const Icon(Icons.close)),
      ])));
  }

  /// Photo and, for a document, the new expiry date. Null = stopped.
  static Future<({String path, String? expiry})?> ask(BuildContext context, String kind) async {
    String? expiry;
    if (kind != 'photo') {
      final now = DateTime.now();
      final chosen = await showDatePicker(context: context,
        helpText: tr('New expiry date'), initialDate: DateTime(now.year + 1, now.month, now.day),
        firstDate: DateTime(now.year, now.month, now.day + 1), lastDate: DateTime(now.year + 20));
      if (chosen == null || !context.mounted) return null;
      expiry = iso(chosen);
    }
    final local = await SpectrumPhotos.choose(context, prefix: 'document');
    return local == null ? null : (path: local, expiry: expiry);
  }
}

/// The face of a rider, always visible. A tap opens it in full size.
class RiderFace extends StatelessWidget {
  const RiderFace({super.key, required this.photo, this.size = 48, this.tap = true});
  /// Full link, or the path of a photo that still waits. Empty = no photo.
  final String photo;
  final double size;
  final bool tap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final empty = Container(color: scheme.surfaceContainerHighest, alignment: Alignment.center,
      child: Icon(Icons.person, size: size * 0.6, color: scheme.onSurfaceVariant));
    final url = photo.isEmpty || photo.startsWith('http') ? photo : DispatchServer.publicPhotoUrl(photo);
    final face = ClipOval(child: SizedBox(width: size, height: size, child: url.isEmpty ? empty
        : Image.network(url, fit: BoxFit.cover, cacheWidth: (size * 3).round(), errorBuilder: (_, __, ___) => empty,
            loadingBuilder: (_, child, progress) => progress == null ? child : empty)));
    return !tap || url.isEmpty ? face : GestureDetector(onTap: () => RiderPaper.open(context, 'photo', url), child: face);
  }
}

/// Rider: his own face, in the greeting on Home and in Profile.
class MyRiderFace extends StatefulWidget {
  const MyRiderFace({super.key, this.size = 48});
  final double size;

  static final ValueNotifier<String> photo = ValueNotifier('');
  static String? _of; // the account the photo belongs to
  static void keep(Map<String, dynamic> documents) {
    _of = DispatchServer.userId;
    for (final x in DispatchServer.listOf(documents['documents'])) {
      if (x['kind'] == 'photo') photo.value = '${x['photo'] ?? ''}';
    }
  }

  @override
  State<MyRiderFace> createState() => _MyRiderFaceState();
}

class _MyRiderFaceState extends State<MyRiderFace> {
  @override
  void initState() {
    super.initState();
    if (MyRiderFace._of != DispatchServer.userId) MyRiderFace.photo.value = '';
    DispatchServer.myDocuments().then(MyRiderFace.keep).catchError((Object _) {/* no connection: the grey face stays */});
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder<String>(valueListenable: MyRiderFace.photo,
    builder: (_, photo, __) => RiderFace(photo: photo, size: widget.size));
}

/// Rider: my documents, how long they are valid, and send a new one.
class RiderDocumentsPage extends StatefulWidget {
  const RiderDocumentsPage({super.key});
  @override
  State<RiderDocumentsPage> createState() => _RiderDocumentsPageState();
}

class _RiderDocumentsPageState extends State<RiderDocumentsPage> {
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
      final d = await DispatchServer.myDocuments();
      MyRiderFace.keep(d);
      if (mounted) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _send(String kind) async {
    final messenger = ScaffoldMessenger.of(context);
    final chosen = await RiderPaper.ask(context, kind);
    if (chosen == null || !mounted) return;
    setState(() => busy = true);
    try {
      final path = await DispatchServer.uploadPhoto(chosen.path, kind, public: kind == 'photo');
      final d = await DispatchServer.sendDocument(kind, path, chosen.expiry);
      if (mounted) setState(() => data = d);
      messenger.showSnackBar(const SnackBar(content: Text('Sent. SmileYobu will check it.')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _card(Map<String, dynamic> x) {
    final kind = '${x['kind']}', photo = '${x['photo'] ?? ''}';
    final q = DispatchServer.mapOrNull(x['request']);
    final (text, colour) = RiderPaper.validity(x['expiry'], x['days'], dark: Theme.of(context).brightness == Brightness.dark);
    final note = '${q?['note'] ?? ''}'.trim();
    return Card(child: Padding(padding: const EdgeInsets.fromLTRB(14, 12, 14, 10), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Row(children: [
          if (kind == 'photo') RiderFace(photo: photo, size: 96) else Icon(RiderPaper.icon(kind), size: 30, color: colour),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(RiderPaper.name(kind), style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            if (kind != 'photo') Text(text, style: TextStyle(color: colour, fontWeight: FontWeight.w600)),
            if (kind == 'photo') const Text('Customers see this photo.'),
            if (x['mine'] != true) const Text('SmileYobu takes care of this.'),
          ])),
          if (kind == 'photo' && q?['status'] == 'pending') Column(children: [
            RiderFace(photo: '${q?['photo'] ?? ''}', size: 64), const Text('New', style: TextStyle(fontSize: 12)),
          ]),
          if (kind != 'photo' && photo.isNotEmpty && x['mine'] == true) IconButton(tooltip: tr('Show'), icon: const Icon(Icons.visibility_outlined),
            onPressed: () => RiderPaper.open(context, kind, photo)),
        ]),
        if (q?['status'] == 'pending') _line(const Color(0xFFDCEBFF), const Color(0xFF1656A0), Icons.hourglass_top, 'SmileYobu is checking the new one.'),
        if (q?['status'] == 'rejected') _line(const Color(0xFFFFF1B8), const Color(0xFF806000), Icons.info_outline,
          note.isEmpty ? 'The new one was not accepted.' : 'The new one was not accepted: $note'),
        if (x['mine'] == true) Align(alignment: AlignmentDirectional.centerEnd, child: TextButton.icon(
          onPressed: busy ? null : () => _send(kind), icon: const Icon(Icons.add_a_photo_outlined),
          label: Text(kind == 'photo' ? 'Change photo' : 'Send a new one'))),
      ])));
  }

  Widget _line(Color back, Color front, IconData icon, String text) => Container(
    margin: const EdgeInsets.only(top: 10), padding: const EdgeInsets.all(10),
    decoration: BoxDecoration(color: back, borderRadius: BorderRadius.circular(10)),
    child: Row(children: [Icon(icon, color: front), const SizedBox(width: 8),
      Expanded(child: Text(text, style: TextStyle(color: front, fontWeight: FontWeight.w600)))]));

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: const Text('My documents')),
    body: RefreshIndicator(onRefresh: _load, child: ListView(physics: const AlwaysScrollableScrollPhysics(),
      padding: const EdgeInsets.all(16), children: [
        if (busy) const LinearProgressIndicator(),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (data == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        if (data != null) ...[
          const InfoHeading('Keep your documents valid', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
            info: 'We remind you 30, 14 and 7 days before a document expires and on the day itself. After that you get no more '
                'offers until the new one is approved. The old one stays valid until SmileYobu has approved the new one. '
                'To change your name or licence number, please contact SmileYobu.'),
          const SizedBox(height: 8),
          for (final x in DispatchServer.listOf(data!['documents'])) _card(x),
        ],
      ])));
}

/// Rider, in Profile.
class DocumentsCard extends StatelessWidget {
  const DocumentsCard({super.key});
  @override
  Widget build(BuildContext context) => Card(child: ListTile(
    leading: const MyRiderFace(),
    title: const Text('My documents', style: TextStyle(fontWeight: FontWeight.w600)),
    subtitle: const Text('Photo, licence, insurance and expiry dates'),
    trailing: const Icon(Icons.chevron_right),
    onTap: () => Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const RiderDocumentsPage()))));
}

/// Rider's Home: only there when a document has expired or expires within 30 days.
class DocumentsNotice extends StatefulWidget {
  const DocumentsNotice({super.key});
  @override
  State<DocumentsNotice> createState() => _DocumentsNoticeState();
}

class _DocumentsNoticeState extends State<DocumentsNotice> {
  Map<String, dynamic>? worst;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final d = await DispatchServer.myDocuments();
      MyRiderFace.keep(d);
      final list = DispatchServer.listOf(d['documents']).where((x) => x['mine'] == true && x['days'] is num && (x['days'] as num) <= 30
          && DispatchServer.mapOrNull(x['request'])?['status'] != 'pending').toList()
        ..sort((a, b) => (a['days'] as num).compareTo(b['days'] as num));
      if (mounted) setState(() => worst = list.isEmpty ? null : list.first);
    } catch (_) {/* no connection: the notifications come anyway */}
  }

  @override
  Widget build(BuildContext context) {
    final x = worst;
    if (x == null) return const SizedBox.shrink();
    final late = (x['days'] as num) <= 0;
    final front = late ? const Color(0xFFB42318) : const Color(0xFF806000);
    return Card(color: late ? const Color(0xFFFFE1E1) : const Color(0xFFFFF1B8), child: ListTile(
      leading: Icon(RiderPaper.icon(x['kind']), color: front),
      title: Text(RiderPaper.name(x['kind']), style: TextStyle(color: front, fontWeight: FontWeight.bold)),
      subtitle: Text(RiderPaper.validity(x['expiry'], x['days']).$1, style: TextStyle(color: front)),
      trailing: Icon(Icons.chevron_right, color: front),
      onTap: () async {
        await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => const RiderDocumentsPage()));
        await _load();
      }));
  }
}
