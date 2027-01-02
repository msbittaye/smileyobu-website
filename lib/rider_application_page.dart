import 'phone_box.dart';
import 'missing_dialog.dart';
import 'i18n/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'english_name.dart';
import 'info_button.dart';
import 'legal_links.dart';
import 'motorbike_options.dart';
import 'photo_capture.dart';
import 'supabase/customer_auth_service.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';
import 'vehicle_page.dart' show RiderVehicle;

/// Pilot: a person applies to ride with SmileYobu. The form is saved as a
/// draft on the server and sent for review by an admin.
class RiderApplicationPage extends StatefulWidget {
  const RiderApplicationPage({super.key});

  /// Set while the camera or gallery is open: "field|kind|public". If Android closes
  /// the app meanwhile, the form reopens and the photo is recovered and uploaded.
  static const pendingPhotoKey = 'spectrum_application_pending_photo';
  @override
  State<RiderApplicationPage> createState() => _RiderApplicationPageState();
}

class _RiderApplicationPageState extends State<RiderApplicationPage> {
  static const nationalities = ['Gambian', 'Non-Gambian'];
  /// Gambians: national ID card, passport or other. Non-Gambians: residence permit (non-Gambian ID card).
  static const idTypes = ['ID card', 'Passport', 'Other'];
  static const foreignIdTypes = ['Residence permit'];
  static String idLabel(String t) => switch (t) {
        'ID card' => 'National ID card',
        'Residence permit' => 'Residence permit (non-Gambian ID card)',
        _ => t,
      };
  static const payoutMethods = ['Wave', 'Afrimoney', 'QMoney', 'Bank account'];
  static const relationships = ['Parent', 'Brother / Sister', 'Husband / Wife', 'Son / Daughter',
    'Uncle / Aunt', 'Cousin', 'Friend', 'Neighbour', 'Employer', 'Other'];
  /// Commercial banks licensed by the Central Bank of The Gambia (list updated late 2024).
  static const banks = ['Access Bank', 'Agib Bank', 'BSIC', 'Bloom Bank Africa', 'Ecobank', 'First Bank',
    'Guaranty Trust Bank (GTBank)', 'Mega Bank', 'Standard Chartered Bank', 'Trust Bank', 'Vista Bank', 'Zenith Bank', 'Other'];

  Map<String, dynamic>? app;
  bool loading = true, busy = false;
  String? error;

  final c = <String, TextEditingController>{};
  final photos = <String, String?>{};
  final dates = <String, DateTime?>{};
  String? idType, payoutMethod, bank, nationality;
  /// Relationship drop-down choices (emergency contact, guarantor); "Other" uses the text box.
  final relation = <String, String?>{};
  bool prefilled = false;
  /// Rides an own bicycle: short deliveries only, no driving licence needed.
  bool bicycle = false;
  bool licenceValid = false, ownMotorbike = false, terms = false, bikeChecks = false, termsMissing = false;
  String? bikeCondition;
  /// When the website pre-launch application was found and used to fill in the form.
  String? websiteDate;
  static const bikeConditions = {'good': 'Good – ready to ride', 'small_repairs': 'Needs small repairs',
    'big_repairs': 'Needs big repairs'};

  static const textFields = [
    'first_name', 'surname', 'phone', 'address', 'id_type_other', 'id_number',
    'licence_number', 'licence_category', 'emergency_name', 'emergency_relationship', 'emergency_phone',
    'guarantor_name', 'guarantor_phone', 'guarantor_address', 'guarantor_relationship',
    'payout_name', 'payout_number', 'payout_bank', 'payout_bban',
    'bike_plate', 'bike_model', 'bike_colour', 'work_permit_number',
  ];
  /// Saved in English letters (EnglishName).
  static const nameFields = ['first_name', 'surname', 'emergency_name', 'guarantor_name', 'payout_name'];
  static const photoFields = [
    'face_photo_path', 'id_front_path', 'id_back_path', 'licence_photo_path', 'bike_photo_path', 'bike_insurance_photo_path',
    'work_permit_path',
  ];
  static const dateFields = ['date_of_birth', 'id_expiry', 'licence_expiry', 'bike_insurance_expiry', 'bike_road_licence_expiry',
    'work_permit_expiry'];

  String get status => '${app?['status'] ?? 'draft'}';
  bool get editable => status == 'draft' || status == 'changes_requested';

  @override
  void initState() {
    super.initState();
    for (final f in textFields) {
      c[f] = TextEditingController();
    }
    _load();
  }

  @override
  void dispose() {
    for (final x in c.values) {
      x.dispose();
    }
    super.dispose();
  }

  void _fill(Map<String, dynamic>? a) {
    app = a;
    if (a == null) return;
    for (final f in textFields) {
      c[f]!.text = '${a[f] ?? ''}';
    }
    for (final f in photoFields) {
      photos[f] = a[f] as String?;
    }
    for (final f in dateFields) {
      dates[f] = DateTime.tryParse('${a[f] ?? ''}');
    }
    idType = a['id_type'] as String?;
    final nat = '${a['nationality'] ?? ''}';
    nationality = nationalities.contains(nat) ? nat : null;
    payoutMethod = a['payout_method'] as String?;
    final savedBank = '${a['payout_bank'] ?? ''}';
    bank = savedBank.isEmpty ? null : banks.contains(savedBank) ? savedBank : 'Other';
    for (final f in ['emergency_relationship', 'guarantor_relationship']) {
      final v = c[f]!.text.trim();
      relation[f] = v.isEmpty ? null : relationships.contains(v) ? v : 'Other';
    }
    licenceValid = a['licence_valid_confirmed'] == true;
    bicycle = a['vehicle'] == 'bicycle';
    ownMotorbike = a['own_motorbike'] == true;
    final cond = '${a['bike_condition'] ?? ''}';
    bikeCondition = bikeConditions.containsKey(cond) ? cond : null;
    bikeChecks = a['bike_checks_confirmed'] == true;
    terms = a['terms_accepted'] == true;
  }

  Future<void> _load() async {
    try {
      final a = await DispatchServer.myApplication();
      if (!mounted) return;
      setState(() { _fill(a); loading = false; error = null; });
      _recoverPhoto();
      // New form: start from the name and phone of the customer account, to check and correct.
      if ((a == null || '${a['first_name'] ?? ''}'.isEmpty) && !prefilled) {
        prefilled = true;
        final profile = await CustomerAuthService().loadProfileDetails();
        final name = (profile?.fullName ?? '').trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
        if (!mounted || profile == null) return;
        setState(() {
          if (name.isNotEmpty) c['first_name']!.text = name.first;
          if (name.length > 1) c['surname']!.text = name.sublist(1).join(' ');
          if (c['phone']!.text.isEmpty) c['phone']!.text = profile.phone;
        });
        await _headStart();
      }
    } catch (e) {
      if (mounted) setState(() { loading = false; error = DispatchServer.friendly(e); });
    }
  }

  /// Head start: if this person filled in the pre-launch rider form on smileyobu.com (same phone or
  /// email), fill in what they told us there. Only empty fields; they check and correct everything.
  Future<void> _headStart() async {
    try {
      final w = await SpectrumSupabase.client.rpc('my_website_rider_interest');
      if (w is! Map || !mounted) return;
      final m = Map<String, dynamic>.from(w);
      setState(() {
        final name = '${m['name'] ?? ''}'.trim().split(RegExp(r'\s+')).where((x) => x.isNotEmpty).toList();
        if (c['first_name']!.text.isEmpty && name.isNotEmpty) c['first_name']!.text = name.first;
        if (c['surname']!.text.isEmpty && name.length > 1) c['surname']!.text = name.sublist(1).join(' ');
        if (c['phone']!.text.isEmpty) c['phone']!.text = '${m['phone'] ?? ''}';
        if (c['address']!.text.isEmpty) c['address']!.text = '${m['area'] ?? ''}';
        nationality ??= m['nationality'] == 'non_gambian' ? 'Non-Gambian' : m['nationality'] == 'gambian' ? 'Gambian' : null;
        final docs = m['docs'] is List ? (m['docs'] as List).map((e) => '$e').toList() : <String>[];
        if (idType == null && nationality == 'Non-Gambian' && docs.contains('residence')) idType = 'Residence permit';
        if (m['bike'] == 'bicycle') bicycle = true;
        if (!ownMotorbike && (m['bike'] == 'own' || m['bike'] == 'access')) {
          ownMotorbike = true;
          final cond = '${m['bike_condition'] ?? ''}';
          if (bikeConditions.containsKey(cond)) bikeCondition = cond;
        }
        websiteDate = '${m['created_at'] ?? ''}';
      });
    } catch (_) {
      // Not found or not available yet: the form simply starts empty.
    }
  }

  static String _iso(DateTime? d) => d == null
      ? '' : '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  Map<String, dynamic> get _payload => {
    for (final f in textFields) f: nameFields.contains(f) ? EnglishName.of(c[f]!) : c[f]!.text.trim(),
    for (final f in photoFields) f: photos[f] ?? '',
    for (final f in dateFields) f: _iso(dates[f]),
    'id_type': idType ?? '',
    'nationality': nationality ?? '',
    'payout_bank': bank == 'Other' ? c['payout_bank']!.text.trim() : (bank ?? ''),
    'emergency_relationship': relation['emergency_relationship'] == 'Other'
        ? c['emergency_relationship']!.text.trim() : (relation['emergency_relationship'] ?? ''),
    'guarantor_relationship': relation['guarantor_relationship'] == 'Other'
        ? c['guarantor_relationship']!.text.trim() : (relation['guarantor_relationship'] ?? ''),
    'payout_method': payoutMethod ?? '',
    'licence_valid_confirmed': licenceValid,
    'vehicle': bicycle ? 'bicycle' : 'motorbike',
    'own_motorbike': ownMotorbike && !bicycle,
    'bike_condition': ownMotorbike && !bicycle ? (bikeCondition ?? '') : '',
    'bike_checks_confirmed': (ownMotorbike || bicycle) && bikeChecks,
    'terms_accepted': terms,
  };

  void _snack(String m) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(m)));

  Future<bool> _save({bool quiet = false}) async {
    setState(() => busy = true);
    try {
      final a = await DispatchServer.saveApplication(_payload);
      if (!mounted) return false;
      setState(() => _fill(a));
      if (!quiet) _snack('Saved. You can finish it later.');
      return true;
    } catch (e) {
      if (mounted) _snack(DispatchServer.friendly(e));
      return false;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _submit() async {
    // The message at the box; the server also lists everything else that is missing.
    setState(() => termsMissing = !terms);
    final phones = ['phone', 'emergency_phone', 'guarantor_phone', if (payoutMethod != 'Bank account') 'payout_number'];
    if (phones.any((f) => c[f]!.text.trim().isNotEmpty && !PhoneRule.valid(c[f]!.text))) {
      return showMissing(context, ['Please check the phone numbers in red. ${PhoneRule.gambianHint} For another country, choose its code.']);
    }
    if (!await _save(quiet: true)) return;
    setState(() => busy = true);
    try {
      final a = await DispatchServer.submitApplication();
      if (!mounted) return;
      setState(() => _fill(a));
      _snack('Application sent. SmileYobu will review it and contact you.');
    } catch (e) {
      // The server lists what is missing: "Still missing: name, driving licence".
      final text = DispatchServer.friendly(e)
          .replaceFirst('bank, BBAN and account holder name', 'bank details with BBAN and account holder')
          .replaceFirst('confirmation that the brakes, lights, tyres, horn and mirrors work', 'confirmation that the motorbike is safe');
      if (mounted) {
        await showMissing(context, !text.startsWith('Still missing: ') ? [text]
            : [for (final x in text.substring(15).split(', ')) '${x[0].toUpperCase()}${x.substring(1)}']);
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _pickPhoto(String field, String kind, {bool public = false}) async {
    // Save what is filled in first: Android sometimes closes the app while the camera is open.
    if (!await _save(quiet: true) || !mounted) return;
    SharedPreferences? prefs;
    try {
      prefs = await SharedPreferences.getInstance();
      await prefs.setString(RiderApplicationPage.pendingPhotoKey, '$field|$kind|$public');
    } catch (_) { /* Recovery is a bonus; the photo still works normally. */ }
    if (!mounted) return;
    final local = await SpectrumPhotos.choose(context, prefix: kind);
    try { await prefs?.remove(RiderApplicationPage.pendingPhotoKey); } catch (_) {}
    if (local == null || !mounted) return;
    await _uploadAndSave(field, kind, local, public: public);
  }

  Future<void> _uploadAndSave(String field, String kind, String local, {bool public = false}) async {
    setState(() => busy = true);
    try {
      final path = await DispatchServer.uploadPhoto(local, kind, public: public);
      if (!mounted) return;
      setState(() => photos[field] = path);
      await _save(quiet: true);
    } catch (e) {
      if (mounted) _snack('Could not upload the photo: ${DispatchServer.friendly(e)}');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// The app was closed while the camera was open: get that photo back.
  Future<void> _recoverPhoto() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final pending = prefs.getString(RiderApplicationPage.pendingPhotoKey);
      if (pending == null) return;
      await prefs.remove(RiderApplicationPage.pendingPhotoKey);
      final parts = pending.split('|');
      if (parts.length < 3 || !editable) return;
      final local = await SpectrumPhotos.recoverLostPhoto(parts[1]);
      if (local == null || !mounted) return;
      await _uploadAndSave(parts[0], parts[1], local, public: parts[2] == 'true');
      if (mounted) _snack('Your photo was recovered and added.');
    } catch (_) { /* Nothing to recover. */ }
  }

  Future<void> _pickDate(String field, {required DateTime first, required DateTime last}) async {
    final now = DateTime.now();
    final initial = dates[field] ?? (field == 'date_of_birth' ? DateTime(now.year - 25) : now);
    final chosen = await showDatePicker(context: context, firstDate: first, lastDate: last,
      initialDate: initial.isBefore(first) ? first : initial.isAfter(last) ? last : initial);
    if (chosen != null) setState(() => dates[field] = chosen);
  }

  // ---- small form pieces ----

  Widget _heading(String text, {String? info}) => Padding(
    padding: const EdgeInsets.only(top: 20, bottom: 8),
    child: info == null
        ? Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold))
        : InfoHeading(text, info: info, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
  );

  Widget _text(String field, String label, {TextInputType? keyboard, bool required = true,
      TextCapitalization caps = TextCapitalization.words}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (keyboard == TextInputType.phone)
        PhoneBox(controller: c[field]!, label: required ? '$label *' : label, enabled: editable)
      else TextField(
        controller: c[field],
        enabled: editable,
        keyboardType: keyboard,
        inputFormatters: keyboard == null ? null : const [WesternDigits()],
        textCapitalization: caps,
        decoration: InputDecoration(labelText: required ? '$label *' : label, border: const OutlineInputBorder()),
      ),
      if (nameFields.contains(field)) EnglishName(c[field]!, enabled: editable),
    ]),
  );

  Widget _date(String field, String label, {required DateTime first, required DateTime last, bool required = true}) {
    final d = dates[field];
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: InkWell(
        onTap: editable ? () => _pickDate(field, first: first, last: last) : null,
        child: InputDecorator(
          decoration: InputDecoration(labelText: required ? '$label *' : label, border: const OutlineInputBorder(),
            suffixIcon: const Icon(Icons.calendar_today_outlined)),
          child: Text(d == null ? 'Choose a date' : '${d.day.toString().padLeft(2, '0')}/${d.month.toString().padLeft(2, '0')}/${d.year}'),
        ),
      ),
    );
  }

  Widget _photo(String field, String label, String kind, {bool public = false, bool required = true}) {
    final has = (photos[field] ?? '').isNotEmpty;
    // Space below, so the label of the next field is not squeezed against the card.
    return Card(margin: const EdgeInsets.only(top: 4, bottom: 16), child: ListTile(
      leading: Icon(has ? Icons.check_circle : Icons.add_a_photo_outlined,
        color: has ? const Color(0xFF187344) : null),
      title: Text(required ? '$label *' : label),
      subtitle: Text(has ? 'Photo added' : 'No photo yet'),
      trailing: editable ? TextButton(
        onPressed: busy ? null : () => _pickPhoto(field, kind, public: public),
        child: Text(has ? 'Replace' : 'Add photo'),
      ) : null,
    ));
  }

  Widget _relationship(String field, {bool required = false}) => Padding(
    padding: const EdgeInsets.only(bottom: 10),
    child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      DropdownButtonFormField<String>(
        initialValue: relation[field],
        decoration: InputDecoration(labelText: required ? 'Relationship *' : 'Relationship', border: const OutlineInputBorder()),
        items: relationships.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
        onChanged: editable ? (v) => setState(() {
          relation[field] = v;
          if (v != 'Other') c[field]!.clear();
        }) : null,
      ),
      if (relation[field] == 'Other') Padding(
        padding: const EdgeInsets.only(top: 10),
        child: TextField(controller: c[field], enabled: editable, textCapitalization: TextCapitalization.sentences,
          decoration: const InputDecoration(labelText: 'Please specify *', border: OutlineInputBorder())),
      ),
    ]),
  );

  Widget _statusCard() {
    final note = '${app?['review_note'] ?? ''}'.trim();
    final (Color bg, Color fg, IconData icon, String title, String text) = switch (status) {
      'submitted' => (const Color(0xFFDCEBFF), const Color(0xFF1656A0), Icons.hourglass_top,
        'Application sent', 'SmileYobu is reviewing your application. We will contact you.'),
      'changes_requested' => (const Color(0xFFFFF1B8), const Color(0xFF806000), Icons.edit_note,
        'Please make some changes', 'Update the form below and send it again.'),
      'approved' => (const Color(0xFFD9F3E3), const Color(0xFF187344), Icons.verified,
        'Approved – welcome to SmileYobu!', 'Sign out and sign in again. In Profile choose "Use the app as: Rider".'),
      'rejected' => (const Color(0xFFFFE1E1), const Color(0xFFB42318), Icons.cancel_outlined,
        'Application not accepted', 'Thank you for your interest in riding with SmileYobu.'),
      _ => (const Color(0xFFEDEFF3), const Color(0xFF344054), Icons.description_outlined,
        'Not sent yet', 'Fill in each part. Save at any time and finish later.'),
    };
    return Card(color: bg, child: Padding(padding: const EdgeInsets.all(14), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(icon, color: fg),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(title, style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16, color: fg)),
          Text(text, style: TextStyle(color: fg)),
          if (note.isNotEmpty) Padding(
            padding: const EdgeInsets.only(top: 6),
            child: Text('Note from SmileYobu: $note', style: TextStyle(color: fg, fontWeight: FontWeight.w600)),
          ),
        ])),
      ],
    )));
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final today = DateTime(now.year, now.month, now.day);
    final future = DateTime(now.year + 20);
    return Scaffold(
      appBar: AppBar(title: const Text('Ride with SmileYobu')),
      body: loading
          ? const Center(child: CircularProgressIndicator())
          : error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!)))
              : AbsorbPointer(
                  absorbing: busy,
                  child: ListView(padding: const EdgeInsets.all(16), children: [
                    _statusCard(),
                    if (busy) const LinearProgressIndicator(),
                    if (websiteDate != null && editable) Card(
                      color: const Color(0xFFFFF1B8),
                      child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
                        const Icon(Icons.auto_awesome, color: Color(0xFF806000)),
                        const SizedBox(width: 10),
                        const Expanded(child: Text('We filled in what you told us on the SmileYobu website. '
                            'Please check every answer – your licence and motorbike papers must still be valid today.',
                          style: TextStyle(color: Color(0xFF3D2E00)))),
                      ])),
                    ),

                    _heading('1. About you', info: 'You must be at least 18 years old to ride with SmileYobu.'),
                    _date('date_of_birth', 'Date of birth', first: DateTime(1950), last: DateTime(now.year - 18, now.month, now.day)),
                    if (dates['date_of_birth'] == null) const Padding(
                      padding: EdgeInsets.fromLTRB(4, 0, 4, 12),
                      child: Text('Enter your date of birth to continue. Only people aged 18 or over can apply.'),
                    ) else ...[
                    Container(
                      margin: const EdgeInsets.only(bottom: 10),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(8)),
                      child: const Text('Check your name: it must be written exactly as on your ID card or passport. '
                          'We filled it in from your account; correct it if needed.',
                        style: TextStyle(color: Color(0xFF5C4400))),
                    ),
                    _text('first_name', 'First name(s)'),
                    _text('surname', 'Surname'),
                    _text('phone', 'Phone number (check it is correct)', keyboard: TextInputType.phone),
                    _text('address', 'Where you live (area or settlement)'),
                    _photo('face_photo_path', 'A clear photo of your face', 'face', public: true),
                    const Padding(padding: EdgeInsets.only(left: 4, bottom: 4),
                      child: Text('Customers will see this photo when you deliver to them.', style: TextStyle(fontSize: 12))),

                    _heading('2. Identity document', info: 'Only SmileYobu staff can see your documents. '
                        'They are kept private and are never shown to customers.'),
                    DropdownButtonFormField<String>(
                      initialValue: nationality,
                      decoration: const InputDecoration(labelText: 'Nationality *', border: OutlineInputBorder()),
                      items: nationalities.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                      onChanged: editable ? (v) => setState(() {
                        nationality = v;
                        // The document list depends on the nationality.
                        final allowed = v == 'Non-Gambian' ? foreignIdTypes : idTypes;
                        if (!allowed.contains(idType)) idType = v == 'Non-Gambian' ? 'Residence permit' : null;
                      }) : null,
                    ),
                    const SizedBox(height: 10),
                    if (nationality != null) DropdownButtonFormField<String>(
                      key: ValueKey('idtype-$nationality'),
                      initialValue: (nationality == 'Non-Gambian' ? foreignIdTypes : idTypes).contains(idType) ? idType : null,
                      isExpanded: true,
                      decoration: const InputDecoration(labelText: 'Type of document *', border: OutlineInputBorder()),
                      items: (nationality == 'Non-Gambian' ? foreignIdTypes : idTypes)
                          .map((t) => DropdownMenuItem(value: t, child: Text(idLabel(t)))).toList(),
                      onChanged: editable ? (v) => setState(() => idType = v) : null,
                    ),
                    const SizedBox(height: 10),
                    if (idType == 'Other') _text('id_type_other', 'Name of the document'),
                    _text('id_number', 'Document number', caps: TextCapitalization.characters),
                    _date('id_expiry', 'Expiry date', first: today, last: future, required: false),
                    if (idType == 'Passport')
                      _photo('id_front_path', 'Photo of the information (bio) page', 'passport_bio')
                    else ...[
                      _photo('id_front_path', 'Photo of the front', 'id_front'),
                      _photo('id_back_path', 'Photo of the back', 'id_back'),
                    ],
                    if (nationality == 'Non-Gambian') ...[
                      const SizedBox(height: 8),
                      const Padding(padding: EdgeInsets.only(left: 4, bottom: 6),
                        child: Text('Work permit', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold))),
                      _text('work_permit_number', 'Work permit number', caps: TextCapitalization.characters),
                      _date('work_permit_expiry', 'Work permit expiry date', first: today, last: future),
                      _photo('work_permit_path', 'Photo of your work permit', 'work_permit'),
                    ],

                    _heading('3. Motorbike or bicycle?', info: RiderVehicle.bicycleInfo),
                    Wrap(spacing: 10, children: [
                      for (final b in [false, true]) ChoiceChip(
                        avatar: Icon(b ? Icons.pedal_bike : Icons.two_wheeler, size: 20),
                        label: Text(b ? 'My own bicycle' : 'Motorbike'), selected: bicycle == b,
                        onSelected: editable ? (_) => setState(() => bicycle = b) : null),
                    ]),
                    const SizedBox(height: 12),
                    if (bicycle) const Text('Short deliveries only. You do not need a driving licence.') else ...[
                    _text('licence_number', 'Licence number', caps: TextCapitalization.characters),
                    _text('licence_category', 'Category (e.g. A)', caps: TextCapitalization.characters, required: false),
                    _date('licence_expiry', 'Expiry date', first: today, last: future),
                    _photo('licence_photo_path', 'Photo of your licence', 'licence'),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: licenceValid,
                      onChanged: editable ? (v) => setState(() => licenceValid = v ?? false) : null,
                      title: const Text('My licence is valid and allows me to ride a motorbike *'),
                    ),
                    ],

                    _heading('4. Emergency contact'),
                    _text('emergency_name', 'Name'),
                    _relationship('emergency_relationship'),
                    _text('emergency_phone', 'Phone number', keyboard: TextInputType.phone),

                    _heading('5. Guarantor (optional)', info: 'Someone who knows you well and can vouch for you. Optional.'),
                    _text('guarantor_name', 'Name', required: false),
                    _relationship('guarantor_relationship'),
                    _text('guarantor_phone', 'Phone number', keyboard: TextInputType.phone, required: false),
                    _text('guarantor_address', 'Address', required: false),

                    _heading('6. Where to pay your earnings'),
                    DropdownButtonFormField<String>(
                      initialValue: payoutMethods.contains(payoutMethod) ? payoutMethod : null,
                      decoration: const InputDecoration(labelText: 'Pay me by *', border: OutlineInputBorder()),
                      items: payoutMethods.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                      onChanged: editable ? (v) => setState(() => payoutMethod = v) : null,
                    ),
                    const SizedBox(height: 10),
                    if (payoutMethod == 'Bank account') ...[
                      DropdownButtonFormField<String>(
                        initialValue: bank,
                        isExpanded: true,
                        decoration: const InputDecoration(labelText: 'Bank *', border: OutlineInputBorder()),
                        items: banks.map((t) => DropdownMenuItem(value: t, child: Text(t))).toList(),
                        onChanged: editable ? (v) => setState(() {
                          bank = v;
                          if (v != 'Other') c['payout_bank']!.clear();
                        }) : null,
                      ),
                      const SizedBox(height: 10),
                      if (bank == 'Other') _text('payout_bank', 'Name of the bank'),
                      _text('payout_name', 'Name of the account holder'),
                      _text('payout_number', 'Account number', keyboard: TextInputType.number),
                      _text('payout_bban', 'BBAN', caps: TextCapitalization.characters),
                    ] else ...[
                      _text('payout_name', 'Name of the wallet holder', required: false),
                      _text('payout_number', 'Wallet phone number', keyboard: TextInputType.phone),
                    ],

                    if (bicycle) ...[
                      _heading('7. Your bicycle', info: 'You keep 85% of each delivery charge and pay your own repairs.'),
                      Padding(padding: const EdgeInsets.only(bottom: 10), child: MotorbikeColourField(
                        initial: c['bike_colour']!.text, enabled: editable, required: true,
                        onChanged: (v) => c['bike_colour']!.text = v)),
                      _photo('bike_photo_path', 'Photo of the bicycle', 'bike'),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: bikeChecks,
                        onChanged: editable ? (v) => setState(() => bikeChecks = v ?? false) : null,
                        title: const Text('The brakes, lights, tyres and bell work, and I wear a helmet. *'),
                      ),
                    ] else ...[
                    _heading('7. Motorbike', info: 'Most riders use a SmileYobu motorbike, given to you when you are approved. '
                        'If you will use your own motorbike, add its details. On your own motorbike you keep 85% of each '
                        'delivery charge and pay your own fuel and repairs. On a SmileYobu motorbike you get 30%, and '
                        'SmileYobu provides the motorbike, fuel and maintenance.'),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      value: ownMotorbike,
                      onChanged: editable ? (v) => setState(() => ownMotorbike = v) : null,
                      title: const Text('I will use my own motorbike (or a family member\'s or friend\'s)'),
                    ),
                    if (ownMotorbike) ...[
                      _text('bike_plate', 'Number plate', caps: TextCapitalization.characters),
                      Padding(padding: const EdgeInsets.only(bottom: 10), child: MotorbikeModelField(
                        initial: c['bike_model']!.text, enabled: editable, required: true,
                        onChanged: (v) => c['bike_model']!.text = v)),
                      Padding(padding: const EdgeInsets.only(bottom: 10), child: MotorbikeColourField(
                        initial: c['bike_colour']!.text, enabled: editable, required: true,
                        onChanged: (v) => c['bike_colour']!.text = v)),
                      _photo('bike_photo_path', 'Photo of the motorbike (plate visible)', 'bike'),
                      _date('bike_insurance_expiry', 'Insurance valid until', first: today, last: future),
                      _photo('bike_insurance_photo_path', 'Photo of the insurance certificate', 'insurance', required: false),
                      _date('bike_road_licence_expiry', 'Road licence valid until', first: today, last: future, required: false),
                      DropdownButtonFormField<String>(
                        initialValue: bikeCondition,
                        decoration: const InputDecoration(labelText: 'Condition of the motorbike *', border: OutlineInputBorder()),
                        items: bikeConditions.entries.map((e) => DropdownMenuItem(value: e.key, child: Text(e.value))).toList(),
                        onChanged: editable ? (v) => setState(() => bikeCondition = v) : null,
                      ),
                      CheckboxListTile(
                        contentPadding: EdgeInsets.zero,
                        controlAffinity: ListTileControlAffinity.leading,
                        value: bikeChecks,
                        onChanged: editable ? (v) => setState(() => bikeChecks = v ?? false) : null,
                        title: const Text('The brakes, lights, tyres, horn and mirrors work. '
                            'SmileYobu may check the motorbike before I start. *'),
                      ),
                    ],
                    ], // end: motorbike

                    _heading('8. Agreement'),
                    CheckboxListTile(
                      contentPadding: EdgeInsets.zero,
                      controlAffinity: ListTileControlAffinity.leading,
                      value: terms,
                      onChanged: editable ? (v) => setState(() { terms = v ?? false; if (terms) termsMissing = false; }) : null,
                      title: const Text('I agree to the SmileYobu rider terms: I hand in all cash I collect, '
                          'treat customers with respect, ride safely, and allow SmileYobu to check my documents.'),
                    ),
                    if (termsMissing) Padding(padding: const EdgeInsets.only(bottom: 8),
                      child: Text('Please tick the box to accept the rider terms.',
                        style: TextStyle(color: Theme.of(context).colorScheme.error))),
                    Align(alignment: AlignmentDirectional.centerStart, child: OutlinedButton.icon(
                      onPressed: () => LegalLinks.open(context, 'rider-terms.html'),
                      icon: const Icon(Icons.open_in_new, size: 18), label: const Text('Read the rider terms'))),
                    const SizedBox(height: 16),
                    if (editable) ...[
                      OutlinedButton(onPressed: busy ? null : () => _save(), child: const Text('Save and finish later')),
                      const SizedBox(height: 12),
                      FilledButton(
                        style: FilledButton.styleFrom(minimumSize: const Size(0, 52)),
                        onPressed: busy ? null : _submit,
                        child: const Text('Send application', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
                      ),
                    ],
                    ], // end: shown once the date of birth (18+) is entered
                    const SizedBox(height: 24),
                  ]),
                ),
    );
  }
}
