import 'i18n/material.dart';

import 'supabase/spectrum_supabase.dart';

/// "What should SmileYobu offer next?" – one small line in Profile that opens the question.
/// After the customer has answered, it is gone for good (also on their other phones, because the
/// answer is kept with the account). Nothing is promised; it only tells SmileYobu what people want.
class NextServicesCard extends StatefulWidget {
  const NextServicesCard({super.key});
  @override
  State<NextServicesCard> createState() => _NextServicesCardState();
}

class _NextServicesCardState extends State<NextServicesCard> {
  /// Shown only when we know that this account has not answered yet.
  bool ask = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final rows = await SpectrumSupabase.client.from('service_interest').select('service').limit(1);
      if (mounted) setState(() => ask = rows.isEmpty);
    } catch (_) {/* no internet: do not ask now */}
  }

  Future<void> _open() async {
    final messenger = ScaffoldMessenger.of(context);
    final sent = await showModalBottomSheet<bool>(context: context, isScrollControlled: true, showDragHandle: true,
      useSafeArea: true, builder: (_) => const _NextServicesSheet());
    if (sent != true) return;
    if (mounted) setState(() => ask = false);
    messenger.showSnackBar(const SnackBar(
      content: Text('Thank you for telling us. If we add something you chose, we will let you know.')));
  }

  @override
  Widget build(BuildContext context) => !ask ? const SizedBox.shrink() : Card(
    margin: const EdgeInsets.only(top: 16),
    clipBehavior: Clip.antiAlias,
    child: ListTile(
      leading: const Icon(Icons.lightbulb_outline),
      title: const Text('What should SmileYobu offer next?'),
      trailing: const Icon(Icons.chevron_right),
      onTap: _open,
    ),
  );
}

/// The question itself: tick one or more, then Send.
class _NextServicesSheet extends StatefulWidget {
  const _NextServicesSheet();
  @override
  State<_NextServicesSheet> createState() => _NextServicesSheetState();
}

class _NextServicesSheetState extends State<_NextServicesSheet> {
  static const options = {
    'taxi': ('Taxi rides', Icons.local_taxi_outlined),
    'food': ('Food from restaurants', Icons.restaurant_outlined),
    'groceries': ('Groceries', Icons.shopping_basket_outlined),
    'other': ('Other (please specify)', Icons.lightbulb_outline),
  };
  final chosen = <String>{};
  final note = TextEditingController();
  bool saving = false;
  String? error;

  @override
  void dispose() {
    note.dispose();
    super.dispose();
  }

  bool get complete => chosen.isNotEmpty && (!chosen.contains('other') || note.text.trim().isNotEmpty);

  Future<void> _send() async {
    setState(() { saving = true; error = null; });
    try {
      await SpectrumSupabase.client.rpc('customer_vote_services',
          params: {'p_services': chosen.toList(), 'p_note': note.text.trim()});
      if (mounted) Navigator.pop(context, true);
    } catch (_) {
      if (mounted) setState(() { saving = false; error = 'Could not send. Check your internet and try again.'; });
    }
  }

  @override
  Widget build(BuildContext context) => SingleChildScrollView(
    padding: EdgeInsets.fromLTRB(20, 0, 20, 20 + MediaQuery.viewInsetsOf(context).bottom),
    child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('What should SmileYobu offer next?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
      const SizedBox(height: 4),
      const Text('Tick all that you would use.'),
      const SizedBox(height: 8),
      for (final e in options.entries) CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        secondary: Icon(e.value.$2),
        title: Text(e.value.$1),
        value: chosen.contains(e.key),
        onChanged: saving ? null : (v) => setState(() => v == true ? chosen.add(e.key) : chosen.remove(e.key)),
      ),
      if (chosen.contains('other')) TextField(
        controller: note, maxLength: 300, textCapitalization: TextCapitalization.sentences,
        onChanged: (_) => setState(() {}),
        decoration: const InputDecoration(labelText: 'What would you like?', border: OutlineInputBorder()),
      ),
      if (error != null) Padding(padding: const EdgeInsets.only(top: 6),
        child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      const SizedBox(height: 8),
      SizedBox(height: 48, child: FilledButton(onPressed: saving || !complete ? null : _send,
        child: Text(saving ? 'Sending…' : 'Send'))),
    ]),
  );
}
