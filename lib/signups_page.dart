import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'stat_tile.dart';
import 'supabase/dispatch_server.dart';
import 'supabase/spectrum_supabase.dart';
import 'phone_box.dart' show PhoneRule;

/// Dispatch: the website's "Get notified at launch" sign-ups and pre-launch rider applications,
/// with their numbers. Riders can be marked contacted / met / invited / not now.
class SignupsPage extends StatefulWidget {
  const SignupsPage({super.key, this.initialTab = 0, this.rider});
  /// Only this rider application (id), opened.
  final Object? rider;
  /// 0 = rider applications, 1 = "Get notified".
  final int initialTab;
  @override
  State<SignupsPage> createState() => _SignupsPageState();
}

class _SignupsPageState extends State<SignupsPage> {
  Map<String, dynamic>? data;
  String? error;
  String riderFilter = 'All';
  String search = '';
  /// Goes up when the numbers were loaded again; the opened lists follow it.
  final ValueNotifier<int> loaded = ValueNotifier(0);

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SpectrumSupabase.client.rpc('dispatch_signups');
      if (!mounted) return;
      setState(() { data = r is Map ? Map<String, dynamic>.from(r) : {}; error = null; });
      loaded.value++;
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  static Map<String, dynamic> _m(Object? v) => v is Map ? Map<String, dynamic>.from(v) : <String, dynamic>{};
  static List<Map<String, dynamic>> _l(Object? v) =>
      v is List ? v.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList() : [];
  static String _n(Object? v) => '${v ?? 0}';
  static String _date(Object? iso) {
    final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
    if (t == null) return '';
    const m = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    return '${t.day} ${m[t.month - 1]}';
  }

  static const _labels = <String, String>{
    'yes': 'Yes', 'applied': 'Applied', 'no': 'No', 'own': 'Own motorbike', 'access': 'Family/friend\'s motorbike',
    'need': 'Needs a motorbike', 'bicycle': 'Own bicycle', 'expired': 'Not up to date', 'lt1': 'Under 1 year', '1to3': '1–3 years',
    'gt3': 'Over 3 years', 'app': 'Delivery app', 'company': 'Company/employer', 'android': 'Android',
    'iphone': 'iPhone', 'simple': 'Simple phone', 'none': 'No smartphone', 'often': 'Uses it often',
    'little': 'A little', 'learn': 'Can learn', 'full': 'Full-time', 'part': 'Part-time', 'weekends': 'Weekends',
    'morning': 'Morning', 'afternoon': 'Afternoon', 'evening': 'Evening', 'gambian': 'Gambian',
    'non_gambian': 'Non-Gambian', 'id': 'ID/passport', 'residence': 'Residence permit', 'work_permit': 'Work permit',
    'new': 'New', 'contacted': 'Contacted', 'met': 'Met', 'invited': 'Invited', 'not_now': 'Not now',
    'male': 'Male', 'female': 'Female', 'no_say': 'Prefer not to say', 'not_given': 'Not given',
    'under18': 'Under 18', '18-24': '18–24',
    'good': 'Good', 'small_repairs': 'Needs small repairs', 'big_repairs': 'Needs big repairs', '25-34': '25–34', '35-44': '35–44', '45-54': '45–54', '55+': '55 or older',
  };
  static String _t(Object? v) => _labels['$v'] ?? '${v ?? '–'}';
  static String _list(Object? v, [Map<String, String>? special]) => v is List && v.isNotEmpty
      ? v.map((x) => special?['$x'] ?? _t(x)).join(', ') : '–';

  Widget _grid(List<StatTile> tiles) => GridView.count(
        crossAxisCount: MediaQuery.of(context).size.width > 600 ? 4 : 2,
        shrinkWrap: true, physics: const NeverScrollableScrollPhysics(),
        childAspectRatio: 1.6, mainAxisSpacing: 4, crossAxisSpacing: 4, children: tiles);

  Widget _heading(String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Text(text, style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)));

  Widget _areas(List<Map<String, dynamic>> areas, String countKey, String unit) {
    if (areas.isEmpty) return const SizedBox.shrink();
    final top = areas.take(10).toList();
    final max = top.map((a) => (a[countKey] as num?) ?? 0).fold<num>(1, (a, b) => b > a ? b : a);
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [
      for (final a in top) Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
        SizedBox(width: 130, child: Text('${a['area']}', maxLines: 1, overflow: TextOverflow.ellipsis)),
        Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
          value: ((a[countKey] as num?) ?? 0) / max, minHeight: 12,
          backgroundColor: const Color(0xFFFFF1B8), color: const Color(0xFFF59E0B)))),
        SizedBox(width: 46, child: Text(' ${a[countKey]}', textAlign: TextAlign.right,
          style: const TextStyle(fontWeight: FontWeight.bold))),
      ])),
      if (areas.length > 10) Text('… and ${areas.length - 10} more areas', style: Theme.of(context).textTheme.bodySmall),
      Align(alignment: Alignment.centerLeft, child: Text(unit, style: Theme.of(context).textTheme.bodySmall)),
    ])));
  }

  /// Horizontal bars for a breakdown such as {"male": 3, "female": 5}, in [order].
  Widget _bars(List<(String, num)> rows, String unit) {
    final total = rows.fold<num>(0, (a, r) => a + r.$2);
    if (total == 0) {
      return Card(child: Padding(padding: const EdgeInsets.all(12),
        child: Text('No answers yet.', style: Theme.of(context).textTheme.bodySmall)));
    }
    final max = rows.fold<num>(1, (a, r) => r.$2 > a ? r.$2 : a);
    return Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(children: [
      for (final r in rows) Padding(padding: const EdgeInsets.symmetric(vertical: 3), child: Row(children: [
        SizedBox(width: 130, child: Text(r.$1, maxLines: 1, overflow: TextOverflow.ellipsis)),
        Expanded(child: ClipRRect(borderRadius: BorderRadius.circular(4), child: LinearProgressIndicator(
          value: r.$2 / max, minHeight: 12,
          backgroundColor: const Color(0xFFDCEBFF), color: const Color(0xFF1656A0)))),
        SizedBox(width: 78, child: Text(' ${r.$2} · ${(r.$2 * 100 / total).round()}%', textAlign: TextAlign.right,
          style: const TextStyle(fontWeight: FontWeight.bold))),
      ])),
      Align(alignment: Alignment.centerLeft, child: Text(unit, style: Theme.of(context).textTheme.bodySmall)),
    ])));
  }

  Widget _counts(Object? counts, List<String> order, String unit) {
    final m = _m(counts);
    return _bars([for (final k in order) if (m[k] is num) (_t(k), m[k] as num)], unit);
  }

  static const _sexOrder = ['female', 'male', 'no_say', 'not_given'];
  static const _ageOrder = ['under18', '18-24', '25-34', '35-44', '45-54', '55+', 'not_given'];

  Widget _weeks(Object? weeks, String unit) => _bars([
        for (final w in _l(weeks)) ('Week of ${_date(w['week'])}', (w['count'] as num?) ?? 0),
      ], unit);

  /// "Female · 25–34", or empty.
  static String _who(Map<String, dynamic> r) =>
      [if (r['sex'] != null) _t(r['sex']), if (r['age_group'] != null) _t(r['age_group'])].join(' · ');

  bool _match(Map<String, dynamic> r) {
    if (search.isEmpty) return true;
    final q = search.toLowerCase();
    return ['name', 'phone', 'phone2', 'email', 'area'].any((k) => '${r[k] ?? ''}'.toLowerCase().contains(q));
  }

  Widget _searchBox() => Padding(
        padding: const EdgeInsets.only(top: 8),
        child: TextField(
          decoration: const InputDecoration(prefixIcon: Icon(Icons.search), hintText: 'Search name, phone or area',
            border: OutlineInputBorder(), isDense: true),
          onChanged: (v) => setState(() => search = v.trim()),
        ));

  static bool _isWeek(Map<String, dynamic> r) {
    final t = DateTime.tryParse('${r['created_at'] ?? ''}');
    return t != null && DateTime.now().difference(t) < const Duration(days: 7);
  }
  static bool _isToday(Map<String, dynamic> r) {
    final t = DateTime.tryParse('${r['created_at'] ?? ''}')?.toUtc(), n = DateTime.now().toUtc(); // The Gambia = UTC
    return t != null && t.year == n.year && t.month == n.month && t.day == n.day;
  }
  static bool _smart(Map<String, dynamic> r) =>
      r['phones'] is List && ((r['phones'] as List).contains('android') || (r['phones'] as List).contains('iphone'));
  static bool _bike(Map<String, dynamic> r) => r['bike'] == 'own' || r['bike'] == 'access';

  /// A number was tapped: the people behind it.
  void _openPeople(String title, String part, bool Function(Map<String, dynamic>) test) => Navigator.push(context,
    MaterialPageRoute<void>(builder: (_) => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ValueListenableBuilder<int>(valueListenable: loaded, builder: (_, __, ___) {
        final people = _l(_m(data?[part])['list']).where(test).toList();
        if (people.isEmpty) return const Center(child: Text('Nobody here right now.'));
        return ListView(padding: const EdgeInsets.all(12), children: [
          for (final r in people) part == 'riders' ? _riderCard(r) : _personCard(r),
        ]);
      }))));

  void _call(String phone) => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)));
  void _whatsapp(String phone) =>
      launchUrl(Uri.parse('https://wa.me/${phone.replaceAll(RegExp(r'[^0-9]'), '')}'), mode: LaunchMode.externalApplication);

  Widget _line(String label, String value) => Padding(padding: const EdgeInsets.only(top: 2), child: Row(
    crossAxisAlignment: CrossAxisAlignment.start, children: [
      SizedBox(width: 118, child: Text(label, style: Theme.of(context).textTheme.bodySmall)),
      Expanded(child: SelectableText(value)),
    ]));

  // ---------- Get notified at launch ----------
  /// One sign-up; a tap opens it.
  Widget _personCard(Map<String, dynamic> r) {
    final phone = '${r['phone'] ?? ''}', email = '${r['email'] ?? ''}';
    final wants = [if (r['send'] == true) 'Send packages', if (r['ride'] == true) 'Ride'].join(' + ');
    return Card(child: ExpansionTile(
      key: ValueKey('signup-${r['id']}'),
      shape: const Border(), collapsedShape: const Border(),
      title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text('$wants · ${r['area'] ?? 'Area not given'} · ${_date(r['created_at'])}'),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _line('Signed up', _date(r['created_at'])),
        _line('Wants to', wants),
        _line('Lives in', '${r['area'] ?? 'Not given'}${r['area_typed'] == true ? ' (typed)' : ''}'),
        if (_who(r).isNotEmpty) _line('Sex · age', _who(r)),
        if (phone.isNotEmpty) _line('Phone', phone),
        if (email.isNotEmpty) _line('Email', email),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          if (phone.isNotEmpty) FilledButton.tonalIcon(onPressed: () => _call(phone), icon: const Icon(Icons.call), label: const Text('Call')),
          if (phone.isNotEmpty) FilledButton.tonalIcon(onPressed: () => _whatsapp(phone),
            icon: const Icon(Icons.chat_outlined), label: const Text('WhatsApp')),
          if (email.isNotEmpty) FilledButton.tonalIcon(onPressed: () => launchUrl(Uri(scheme: 'mailto', path: email)),
            icon: const Icon(Icons.mail_outline), label: const Text('Email')),
        ]),
      ],
    ));
  }

  Widget _launchTab() {
    final l = _m(data?['launch']);
    final list = _l(l['list']).where(_match).toList();
    return RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(12), children: [
      _grid([
        StatTile(label: 'Total sign-ups', value: _n(l['total']), icon: Icons.groups_outlined, colors: StatColors.yellow,
          onTap: () => _openPeople('Total sign-ups', 'launch', (_) => true)),
        StatTile(label: 'Last 7 days', value: _n(l['last_7_days']), icon: Icons.trending_up, colors: StatColors.green,
          onTap: () => _openPeople('Last 7 days', 'launch', _isWeek)),
        StatTile(label: 'Customers only', value: _n(l['customers_only']), icon: Icons.inventory_2_outlined, colors: StatColors.blue,
          onTap: () => _openPeople('Customers only', 'launch', (r) => r['send'] == true && r['ride'] != true)),
        StatTile(label: 'Riders only', value: _n(l['riders_only']), icon: Icons.two_wheeler, colors: StatColors.orange,
          onTap: () => _openPeople('Riders only', 'launch', (r) => r['ride'] == true && r['send'] != true)),
        StatTile(label: 'Both', value: _n(l['both']), icon: Icons.handshake_outlined, colors: StatColors.teal,
          onTap: () => _openPeople('Both', 'launch', (r) => r['send'] == true && r['ride'] == true)),
        StatTile(label: 'Today', value: _n(l['today']), icon: Icons.today, colors: StatColors.yellow,
          onTap: () => _openPeople('Today', 'launch', _isToday)),
        StatTile(label: 'Gave a phone', value: _n(l['with_phone']), icon: Icons.phone, colors: StatColors.blue,
          onTap: () => _openPeople('Gave a phone', 'launch', (r) => r['phone'] != null)),
        StatTile(label: 'Gave an email', value: _n(l['with_email']), icon: Icons.mail_outline, colors: StatColors.blue,
          onTap: () => _openPeople('Gave an email', 'launch', (r) => r['email'] != null)),
      ]),
      _heading('Where they live'),
      _areas(_l(l['areas']), 'people', 'People per area (top 10)'),
      _heading('Sex'),
      _counts(l['sex'], _sexOrder, 'Optional question'),
      _heading('Age group'),
      _counts(l['age'], _ageOrder, 'Optional question'),
      _heading('Sign-ups per week'),
      _weeks(l['weeks'], 'Last 12 weeks'),
      _heading('Everyone (${list.length})'),
      _searchBox(),
      for (final r in list) _personCard(r),
      if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No sign-ups yet.'))),
    ]));
  }

  // ---------- Rider applications ----------
  Future<void> _setStatus(Map<String, dynamic> r) async {
    var status = '${r['status'] ?? 'new'}';
    final note = TextEditingController(text: '${r['admin_note'] ?? ''}');
    final ok = await showDialog<bool>(context: context, builder: (d) => StatefulBuilder(builder: (d, update) => AlertDialog(
      title: Text('${r['name']}'),
      content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        DropdownButtonFormField<String>(
          initialValue: status, decoration: const InputDecoration(labelText: 'Status', border: OutlineInputBorder()),
          items: [for (final s in ['new', 'contacted', 'met', 'invited', 'not_now'])
            DropdownMenuItem(value: s, child: Text(_t(s)))],
          onChanged: (v) => update(() => status = v ?? status)),
        const SizedBox(height: 12),
        TextField(controller: note, maxLines: 3, maxLength: 500,
          decoration: const InputDecoration(labelText: 'Your note (only Dispatch sees it)', border: OutlineInputBorder())),
      ]),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Save')),
      ],
    )));
    if (ok != true) return;
    try {
      await SpectrumSupabase.client.rpc('dispatch_rider_interest_update',
          params: {'p_id': r['id'], 'p_status': status, 'p_note': note.text});
      await _load();
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
  }

  /// The website form has no documents: the person must apply in the app. Opens WhatsApp or SMS with the text ready.
  Future<void> _invite(Map<String, dynamic> r) async {
    final phone = '${r['phone'] ?? ''}', wa = '${r['whatsapp'] ?? ''}';
    final byWhatsApp = wa.isNotEmpty && wa != 'null';
    final messenger = ScaffoldMessenger.of(context);
    final text = 'Hello ${'${r['name'] ?? ''}'.trim().split(' ').first}, this is SmileYobu. Thank you for applying to be a rider.\n\n'
        'Please finish your application in our app:\n'
        '1. Install the SmileYobu app.\n'
        '2. Create an account with this phone number${r['email'] == null ? '' : ' or your email'}.\n'
        '3. Open Profile and tap "Apply to ride with SmileYobu".\n'
        '4. Check your answers, add your documents and photos, and send it.\n\n'
        '${r['licence'] == 'yes' ? '' : 'For a motorbike you need a valid driving licence. With your own bicycle you do not need one.\n\n'}'
        'Do you have a question? Just answer this message.';
    var opened = false;
    try {
      opened = await launchUrl(byWhatsApp
          ? Uri.parse('https://wa.me/${wa.replaceAll(RegExp(r'[^0-9]'), '')}?text=${Uri.encodeComponent(text)}')
          : Uri.parse('sms:${PhoneRule.dial(phone)}?body=${Uri.encodeComponent(text)}'), mode: LaunchMode.externalApplication);
    } catch (_) {}
    if (!mounted) return;
    if (!opened) {
      messenger.showSnackBar(SnackBar(content: Text('${byWhatsApp ? 'WhatsApp' : 'SMS'} could not be opened.')));
      return;
    }
    if (r['status'] == 'invited') return;
    final sent = await showDialog<bool>(context: context, builder: (d) => AlertDialog(
      title: const Text('Did you send the message?'),
      content: const Text('Then the status changes to "Invited".'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(d, false), child: const Text('No')),
        FilledButton(onPressed: () => Navigator.pop(d, true), child: const Text('Yes')),
      ]));
    if (sent != true) return;
    try {
      await SpectrumSupabase.client.rpc('dispatch_rider_interest_update',
          params: {'p_id': r['id'], 'p_status': 'invited', 'p_note': '${r['admin_note'] ?? ''}'});
      await _load();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    }
  }

  Widget _riderCard(Map<String, dynamic> r, {bool open = false}) {
    final status = '${r['status'] ?? 'new'}';
    final statusColor = switch (status) {
      'new' => StatColors.yellow, 'contacted' => StatColors.blue, 'met' => StatColors.teal,
      'invited' => StatColors.green, _ => StatColors.red,
    };
    Widget line(String label, String value) => Padding(padding: const EdgeInsets.only(top: 2), child: Row(
      crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(width: 118, child: Text(label, style: Theme.of(context).textTheme.bodySmall)),
        Expanded(child: Text(value)),
      ]));
    final phone = '${r['phone'] ?? ''}', wa = '${r['whatsapp'] ?? ''}';
    return Card(child: ExpansionTile(
      key: ValueKey('rider-${r['id']}'), initiallyExpanded: open,
      shape: const Border(), collapsedShape: const Border(),
      title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.bold)),
      subtitle: Text('${r['area']} · ${_t(r['bike'])} · licence ${_t(r['licence']).toLowerCase()} · ${_t(r['availability'])}'),
      trailing: Container(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        decoration: BoxDecoration(color: statusColor.$2, borderRadius: BorderRadius.circular(20)),
        child: Text(_t(status), style: TextStyle(color: statusColor.$1, fontWeight: FontWeight.bold))),
      childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
      expandedCrossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        line('Applied', _date(r['created_at'])),
        if (_who(r).isNotEmpty) line('Sex · age', _who(r)),
        line('Phone', [phone, if (r['phone2'] != null) '${r['phone2']}'].join(' · ')),
        line('WhatsApp', wa.isEmpty || wa == 'null' ? 'None – call or SMS' : wa),
        if (r['email'] != null) line('Email', '${r['email']}'),
        line('Nationality', _t(r['nationality'])),
        line('Documents', _list(r['docs'])),
        line('Licence', _t(r['licence'])),
        line('Motorbike', '${_t(r['bike'])}${r['bike_papers'] != null ? ' · papers: ${_t(r['bike_papers']).toLowerCase()}' : ''}'
            '${r['bike_condition'] != null ? ' · condition: ${_t(r['bike_condition']).toLowerCase()}' : ''}'),
        line('Riding', _t(r['experience'])),
        line('Deliveries', _list(r['deliveries'], const {'own': 'Own business', 'no': 'Never'})),
        line('Phones', _list(r['phones'])),
        line('Google Maps', _t(r['maps'])),
        line('Availability', '${_t(r['availability'])} · ${_list(r['times'])}'),
        if ('${r['note'] ?? ''}'.isNotEmpty && r['note'] != null) line('Their note', '${r['note']}'),
        if (r['admin_note'] != null) line('Your note', '${r['admin_note']}'),
        const Padding(padding: EdgeInsets.symmetric(vertical: 10), child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.info_outline, size: 20), SizedBox(width: 8),
          Expanded(child: Text('Applied on the website. To be approved, this person must apply in the app.',
            style: TextStyle(fontWeight: FontWeight.w600))),
        ])),
        FilledButton.icon(onPressed: () => _invite(r), icon: const Icon(Icons.send), label: const Text('Invite to apply in the app')),
        const SizedBox(height: 8),
        Wrap(spacing: 8, runSpacing: 4, children: [
          FilledButton.tonalIcon(onPressed: () => _call(phone), icon: const Icon(Icons.call), label: const Text('Call')),
          if (wa.isNotEmpty && wa != 'null') FilledButton.tonalIcon(onPressed: () => _whatsapp(wa),
            icon: const Icon(Icons.chat_outlined), label: const Text('WhatsApp')),
          FilledButton.icon(onPressed: () => _setStatus(r), icon: const Icon(Icons.edit_outlined), label: const Text('Status / note')),
        ]),
      ],
    ));
  }

  Widget _ridersTab() {
    final t = _m(data?['riders']);
    final all = _l(t['list']);
    final list = all.where(_match).where((r) => riderFilter == 'All' || switch (riderFilter) {
      'Ready' => r['licence'] == 'yes' && (r['bike'] == 'own' || r['bike'] == 'access') &&
          (r['phones'] is List && ((r['phones'] as List).contains('android') || (r['phones'] as List).contains('iphone'))),
      'Need a bike' => r['bike'] == 'need',
      'New' => r['status'] == 'new',
      _ => true,
    }).toList();
    return RefreshIndicator(onRefresh: _load, child: ListView(padding: const EdgeInsets.all(12), children: [
      _grid([
        StatTile(label: 'Applications', value: _n(t['total']), icon: Icons.assignment_ind_outlined, colors: StatColors.yellow,
          onTap: () => _openPeople('Applications', 'riders', (_) => true)),
        StatTile(label: 'Not contacted yet', value: _n(t['new']), icon: Icons.fiber_new_outlined, colors: StatColors.orange,
          onTap: () => _openPeople('Not contacted yet', 'riders', (r) => r['status'] == 'new')),
        StatTile(label: 'Ready to ride', value: _n(t['ready']), icon: Icons.verified_outlined, colors: StatColors.green,
          onTap: () => _openPeople('Ready to ride', 'riders', (r) => r['licence'] == 'yes' && _bike(r) && _smart(r))),
        StatTile(label: 'With a licence', value: _n(t['with_licence']), icon: Icons.badge_outlined, colors: StatColors.blue,
          onTap: () => _openPeople('With a licence', 'riders', (r) => r['licence'] == 'yes')),
        StatTile(label: 'Own motorbike', value: _n(t['own_bike']), icon: Icons.two_wheeler, colors: StatColors.teal,
          onTap: () => _openPeople('Own motorbike', 'riders', (r) => r['bike'] == 'own')),
        StatTile(label: 'Family/friend\'s bike', value: _n(t['family_bike']), icon: Icons.two_wheeler, colors: StatColors.teal,
          onTap: () => _openPeople('Family/friend\'s bike', 'riders', (r) => r['bike'] == 'access')),
        StatTile(label: 'Need a motorbike', value: _n(t['need_bike']), icon: Icons.add_shopping_cart, colors: StatColors.red,
          onTap: () => _openPeople('Need a motorbike', 'riders', (r) => r['bike'] == 'need')),
        StatTile(label: 'Bike in good condition', value: _n(t['bike_good']), icon: Icons.build_circle_outlined, colors: StatColors.green,
          onTap: () => _openPeople('Bike in good condition', 'riders', (r) => r['bike_condition'] == 'good')),
        StatTile(label: 'Bike needs repairs', value: _n(t['bike_repairs']), icon: Icons.build_outlined, colors: StatColors.orange,
          onTap: () => _openPeople('Bike needs repairs', 'riders', (r) => '${r['bike_condition']}'.endsWith('_repairs'))),
        StatTile(label: 'Smartphone', value: _n(t['smartphone']), icon: Icons.smartphone, colors: StatColors.blue,
          onTap: () => _openPeople('Smartphone', 'riders', _smart)),
        StatTile(label: 'Use maps often', value: _n(t['maps_often']), icon: Icons.map_outlined, colors: StatColors.blue,
          onTap: () => _openPeople('Use maps often', 'riders', (r) => r['maps'] == 'often')),
        StatTile(label: 'Full-time', value: _n(t['full_time']), icon: Icons.schedule, colors: StatColors.yellow,
          onTap: () => _openPeople('Full-time', 'riders', (r) => r['availability'] == 'full')),
        StatTile(label: 'Part-time', value: _n(t['part_time']), icon: Icons.schedule, colors: StatColors.yellow,
          onTap: () => _openPeople('Part-time', 'riders', (r) => r['availability'] == 'part')),
        StatTile(label: 'Weekends only', value: _n(t['weekends']), icon: Icons.weekend_outlined, colors: StatColors.yellow,
          onTap: () => _openPeople('Weekends only', 'riders', (r) => r['availability'] == 'weekends')),
        StatTile(label: 'Non-Gambian', value: _n(t['non_gambian']), icon: Icons.public, colors: StatColors.teal,
          onTap: () => _openPeople('Non-Gambian', 'riders', (r) => r['nationality'] == 'non_gambian')),
        StatTile(label: 'On WhatsApp', value: _n(t['whatsapp']), icon: Icons.chat_outlined, colors: StatColors.green,
          onTap: () => _openPeople('On WhatsApp', 'riders', (r) => r['whatsapp'] != null)),
        StatTile(label: 'Last 7 days', value: _n(t['last_7_days']), icon: Icons.trending_up, colors: StatColors.green,
          onTap: () => _openPeople('Last 7 days', 'riders', _isWeek)),
      ]),
      _heading('Where the riders live'),
      _areas(_l(t['areas']), 'riders', 'Riders per area (top 10)'),
      _heading('Sex'),
      _counts(t['sex'], _sexOrder, 'Optional question'),
      _heading('Age group'),
      _counts(t['age'], _ageOrder, 'Optional question'),
      _heading('Applications per week'),
      _weeks(t['weeks'], 'Last 12 weeks'),
      _heading('Applications (${list.length})'),
      Wrap(spacing: 6, children: [
        for (final f in ['All', 'New', 'Ready', 'Need a bike'])
          ChoiceChip(label: Text(f), selected: riderFilter == f, onSelected: (_) => setState(() => riderFilter = f)),
      ]),
      _searchBox(),
      const SizedBox(height: 6),
      for (final r in list) _riderCard(r),
      if (list.isEmpty) const Padding(padding: EdgeInsets.all(24), child: Center(child: Text('No applications here yet.'))),
    ]));
  }

  @override
  Widget build(BuildContext context) => widget.rider != null ? _oneRider() : _everything();

  Widget _oneRider() {
    final found = _l(_m(data?['riders'])['list']).where((r) => '${r['id']}' == '${widget.rider}').toList();
    return Scaffold(
      appBar: AppBar(title: const Text('Rider application (website)')),
      body: error != null ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Text(error!, textAlign: TextAlign.center)))
          : data == null ? const Center(child: CircularProgressIndicator())
          : ListView(padding: const EdgeInsets.all(12), children: [
              if (found.isEmpty) const Text('This application is no longer there.'),
              for (final r in found) _riderCard(r, open: true),
            ]));
  }

  Widget _everything() => DefaultTabController(
        length: 2, initialIndex: widget.initialTab,
        child: Scaffold(
          appBar: AppBar(
            title: const Text('Website sign-ups'),
            actions: [IconButton(tooltip: 'Refresh', icon: const Icon(Icons.refresh), onPressed: _load)],
            bottom: const TabBar(tabs: [Tab(text: 'Rider applications'), Tab(text: 'Get notified')]),
          ),
          body: error != null
              ? Center(child: Padding(padding: const EdgeInsets.all(24), child: Column(mainAxisSize: MainAxisSize.min, children: [
                  Text(error!, textAlign: TextAlign.center),
                  const SizedBox(height: 12),
                  FilledButton(onPressed: _load, child: const Text('Try again')),
                ])))
              : data == null
                  ? const Center(child: CircularProgressIndicator())
                  : TabBarView(children: [_ridersTab(), _launchTab()]),
        ),
      );
}

/// Dispatch → Riders → Applications: the pre-launch applications from the website, under the in-app ones.
class WebsiteRiderApplications extends StatefulWidget {
  const WebsiteRiderApplications({super.key});
  @override
  State<WebsiteRiderApplications> createState() => _WebsiteRiderApplicationsState();
}

class _WebsiteRiderApplicationsState extends State<WebsiteRiderApplications> {
  List<Map<String, dynamic>>? list;
  Map<String, dynamic> stats = {};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final r = await SpectrumSupabase.client.rpc('dispatch_signups');
      final riders = _SignupsPageState._m(r is Map ? r['riders'] : null);
      if (mounted) setState(() { stats = riders; list = _SignupsPageState._l(riders['list']); });
    } catch (_) {
      if (mounted) setState(() => list = const []);
    }
  }

  Future<void> _open([Object? rider]) async {
    await Navigator.push(context, MaterialPageRoute<void>(builder: (_) => SignupsPage(rider: rider)));
    _load();
  }

  @override
  Widget build(BuildContext context) {
    final rows = list;
    if (rows == null) return const SizedBox.shrink();
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Padding(padding: EdgeInsets.fromLTRB(4, 20, 4, 4),
        child: Text('From the website (pre-launch)', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold))),
      Card(color: const Color(0xFFFFF1B8), child: ListTile(
        leading: const Icon(Icons.how_to_reg_outlined, color: Color(0xFF806000)),
        title: Text('${stats['total'] ?? 0} applications · ${stats['new'] ?? 0} not contacted yet',
          style: const TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF3D2E00))),
        subtitle: Text('${stats['ready'] ?? 0} ready to ride · ${stats['need_bike'] ?? 0} need a motorbike. '
            'Tap for the numbers and all answers.', style: const TextStyle(color: Color(0xFF3D2E00))),
        trailing: const Icon(Icons.chevron_right, color: Color(0xFF3D2E00)),
        onTap: _open,
      )),
      for (final r in rows.take(20)) Card(child: ListTile(
        dense: true,
        leading: Icon(r['bike'] == 'need' ? Icons.person_outline : Icons.two_wheeler),
        title: Text('${r['name']}', style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text('${_SignupsPageState._t(r['status'])} · ${r['area']} · ${r['phone']}'),
        trailing: Text(_SignupsPageState._date(r['created_at']), style: Theme.of(context).textTheme.bodySmall),
        onTap: () => _open(r['id']),
      )),
      if (rows.length > 20) TextButton(onPressed: _open, child: Text('See all ${rows.length}')),
    ]);
  }
}
