import 'i18n/material.dart';

import 'finance_widgets.dart' show gmd;
import 'info_button.dart';
import 'payday.dart';
import 'stat_tile.dart';
import 'supabase/dispatch_server.dart';

String _when(Object? iso) {
  final t = DateTime.tryParse('${iso ?? ''}')?.toLocal();
  if (t == null) return '';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.day)}/${two(t.month)}/${t.year} ${two(t.hour)}:${two(t.minute)}';
}

num _n(Object? v) => v is num ? v : num.tryParse('${v ?? ''}') ?? 0;

/// Hand-ins and payouts, newest first.
class MoneyHistory extends StatelessWidget {
  const MoneyHistory({super.key, required this.items});
  final List<Map<String, dynamic>> items;

  @override
  Widget build(BuildContext context) {
    if (items.isEmpty) return const Padding(padding: EdgeInsets.all(8), child: Text('Nothing recorded yet.'));
    return Column(children: [
      for (final h in items) ListTile(
        dense: true,
        contentPadding: EdgeInsets.zero,
        leading: Icon(h['kind'] == 'payout' ? Icons.call_made : Icons.call_received,
          color: h['kind'] == 'payout' ? const Color(0xFF187344) : const Color(0xFF806000)),
        title: Text(h['kind'] == 'payout'
            ? 'Paid to rider ${gmd(_n(h['amount']))} · ${h['method'] ?? ''}'
            : 'Cash handed in ${gmd(_n(h['amount']))}'),
        subtitle: Text([
          _when(h['at']),
          if ('${h['reference'] ?? ''}'.isNotEmpty && h['reference'] != null) 'Ref ${h['reference']}',
          if ('${h['note'] ?? ''}'.isNotEmpty && h['note'] != null) '${h['note']}',
        ].join(' · ')),
      ),
    ]);
  }
}

/// Dispatch "Money" tab: cash riders hold, earnings owed to riders, return charges.
/// Dispatch records cash handed in; only an admin records payouts.
class DispatchMoneyTab extends StatefulWidget {
  const DispatchMoneyTab({super.key});
  @override
  State<DispatchMoneyTab> createState() => _DispatchMoneyTabState();
}

class _DispatchMoneyTabState extends State<DispatchMoneyTab> {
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
      final d = await DispatchServer.staffMoney();
      if (mounted) setState(() { data = d; error = null; });
    } catch (e) {
      if (mounted) setState(() => error = DispatchServer.friendly(e));
    }
  }

  Future<void> _run(Future<Map<String, dynamic>> Function() action) async {
    setState(() => busy = true);
    try {
      final answer = await action();
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('${answer['message'] ?? 'Saved'}')));
    } catch (e) {
      if (mounted) ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
    await _load();
  }

  Future<void> _handin(Map<String, dynamic> r) async {
    final due = _n(r['cash_to_hand_in']);
    final result = await showDialog<(num, String)>(context: context,
      builder: (_) => _AmountDialog(title: 'Cash handed in by ${r['name']}', max: due, maxLabel: 'Holds',
        confirm: 'Record hand-in'));
    if (result != null) await _run(() => DispatchServer.recordHandin('${r['rider_id']}', result.$1, result.$2));
  }

  Future<void> _payout(Map<String, dynamic> r) async {
    final owed = _n(r['owed']);
    final method = '${r['payout_method'] ?? ''}';
    final to = method.isEmpty || method == 'null' ? 'No payout details yet'
        : method == 'Bank account'
            ? '${r['payout_bank'] ?? ''} · ${r['payout_name'] ?? ''} · ${r['payout_number'] ?? ''}'
            : '$method · ${r['payout_number'] ?? ''} (${r['payout_name'] ?? ''})';
    final result = await showDialog<(num, String, String, String)>(context: context,
      builder: (_) => _PayoutDialog(name: '${r['name']}', owed: owed, to: to,
        defaultMethod: method.isEmpty || method == 'null' ? null : method));
    if (result != null) {
      await _run(() => DispatchServer.recordPayout('${r['rider_id']}', result.$1, result.$2, result.$3, result.$4));
    }
  }

  @override
  Widget build(BuildContext context) {
    final d = data;
    final riders = DispatchServer.listOf(d?['riders']);
    final charges = DispatchServer.listOf(d?['return_charges']);
    final admin = d?['is_admin'] == true;
    final held = riders.fold<num>(0, (s, r) => s + _n(r['cash_to_hand_in']));
    final owed = riders.fold<num>(0, (s, r) => s + _n(r['owed']));
    final chargesDue = charges.fold<num>(0, (s, c) => s + _n(c['amount']));
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(padding: const EdgeInsets.all(12), children: [
        const InfoHeading('Money', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
          info: 'Riders hand in ALL cash they collect, every day; Dispatch records each hand-in. Riders\' earnings are paid '
              'to them separately, on the last day of each month; only an admin records payouts. If that day is a weekend or a public '
              'holiday, pay bank accounts on the last working day before. Returning a package is free for the sender; SmileYobu pays '
              'the rider for the ride back. A sender can still owe an unpaid delivery charge or second try.'),
        if (error != null) Text(error!, style: const TextStyle(color: Color(0xFFB42318))),
        if (d == null && error == null) const Padding(padding: EdgeInsets.all(32), child: Center(child: CircularProgressIndicator())),
        if (busy) const LinearProgressIndicator(),
        if (d != null) ...[
          const SizedBox(height: 8),
          Text(Payday.isToday ? 'Today is payday for the riders.' : 'Next payday for the riders: ${Payday.day} ${Payday.month}',
            style: TextStyle(fontWeight: FontWeight.w600, color: Payday.isToday ? const Color(0xFFB54708) : null)),
          const SizedBox(height: 8),
          StatGrid(tiles: [
            StatTile(label: 'Cash held by riders', value: gmd(held), icon: Icons.payments_outlined, colors: StatColors.yellow),
            StatTile(label: 'Owed to riders', value: gmd(owed), icon: Icons.account_balance_wallet_outlined,
              colors: StatColors.green),
            StatTile(label: 'Owed by senders', value: gmd(chargesDue), icon: Icons.undo, colors: StatColors.orange),
          ]),
          const SizedBox(height: 8),
          const Text('Riders', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          if (riders.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('No riders yet.')),
          for (final r in riders) Card(child: Padding(padding: const EdgeInsets.all(12), child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text('${r['name']}', style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
              const SizedBox(height: 4),
              Row(children: [
                Expanded(child: Text('Cash to hand in\n${gmd(_n(r['cash_to_hand_in']))}',
                  style: TextStyle(fontWeight: FontWeight.w600,
                    color: _n(r['cash_to_hand_in']) > 0 ? const Color(0xFF806000) : null))),
                Expanded(child: Text('Owed to rider\n${gmd(_n(r['owed']))}',
                  style: TextStyle(fontWeight: FontWeight.w600,
                    color: _n(r['owed']) > 0 ? const Color(0xFF187344) : null))),
              ]),
              const SizedBox(height: 4),
              Text('Collected ${gmd(_n(r['cash_collected']))} · handed in ${gmd(_n(r['handed_in']))} · '
                  'earned ${gmd(_n(r['earned']))} · paid ${gmd(_n(r['paid_out']))}'
                  '${_n(r['goods_back']) > 0 ? ' · goods to pay back ${gmd(_n(r['goods_back']))}' : ''}',
                style: Theme.of(context).textTheme.bodySmall),
              const SizedBox(height: 8),
              Wrap(spacing: 8, runSpacing: 4, children: [
                FilledButton.tonal(
                  onPressed: busy || _n(r['cash_to_hand_in']) <= 0 ? null : () => _handin(r),
                  child: const Text('Cash handed in')),
                if (admin) FilledButton.tonal(
                  onPressed: busy || _n(r['owed']) <= 0 ? null : () => _payout(r),
                  child: const Text('Pay rider')),
                TextButton(
                  onPressed: () => Navigator.push(context, MaterialPageRoute(builder: (_) => Scaffold(
                    appBar: AppBar(title: Text('${r['name']} · money')),
                    body: ListView(padding: const EdgeInsets.all(16),
                      children: [MoneyHistory(items: DispatchServer.listOf(r['history']))]),
                  ))),
                  child: const Text('History')),
              ]),
            ],
          ))),
          const SizedBox(height: 8),
          if (DispatchServer.listOf(d['goods_debts']) case final debts when debts.isNotEmpty) ...[
            const Text('Goods not paid back by customers', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
            for (final g in debts) Card(child: ListTile(
              title: Text('${g['customer_name'] ?? ''} · ${gmd(_n(g['amount']))}'),
              subtitle: Text('${g['customer_phone'] ?? ''} · ${g['reference']} · ${_when(g['at'])}'),
              trailing: TextButton(
                onPressed: busy ? null : () => _run(() => DispatchServer.goods('${g['id']}', 'paid_us')),
                child: const Text('Received')),
            )),
            const SizedBox(height: 8),
          ],
          const Text('Owed by senders after a return', style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold)),
          if (charges.isEmpty) const Padding(padding: EdgeInsets.all(8), child: Text('None.')),
          for (final c in charges) Card(child: ListTile(
            title: Text('${c['reference']} · ${gmd(_n(c['amount']))}'),
            subtitle: Text('${c['sender_name'] ?? ''} · returned ${_when(c['returned_at'])}'),
            trailing: TextButton(
              onPressed: busy ? null : () => _run(() => DispatchServer.returnFeeReceived('${c['id']}')),
              child: const Text('Received')),
          )),
          const SizedBox(height: 24),
        ],
      ]),
    );
  }
}

class _AmountDialog extends StatefulWidget {
  const _AmountDialog({required this.title, required this.max, required this.maxLabel, required this.confirm});
  final String title, maxLabel, confirm;
  final num max;
  @override
  State<_AmountDialog> createState() => _AmountDialogState();
}

class _AmountDialogState extends State<_AmountDialog> {
  late final amount = TextEditingController(text: widget.max.toStringAsFixed(widget.max == widget.max.roundToDouble() ? 0 : 2));
  final note = TextEditingController();

  @override
  void dispose() {
    amount.dispose();
    note.dispose();
    super.dispose();
  }

  num? get value => num.tryParse(amount.text.trim());

  @override
  Widget build(BuildContext context) {
    final v = value;
    final ok = v != null && v > 0 && v <= widget.max;
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, children: [
        Text('${widget.maxLabel}: ${gmd(widget.max)}'),
        const SizedBox(height: 10),
        TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Amount (D) *', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        TextField(controller: note, decoration: const InputDecoration(labelText: 'Note', border: OutlineInputBorder())),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(onPressed: ok ? () => Navigator.pop(context, (v, note.text.trim())) : null, child: Text(widget.confirm)),
      ],
    );
  }
}

class _PayoutDialog extends StatefulWidget {
  const _PayoutDialog({required this.name, required this.owed, required this.to, this.defaultMethod});
  final String name, to;
  final num owed;
  final String? defaultMethod;
  @override
  State<_PayoutDialog> createState() => _PayoutDialogState();
}

class _PayoutDialogState extends State<_PayoutDialog> {
  static const methods = ['Wave', 'Afrimoney', 'QMoney', 'Bank account', 'Cash'];
  late String? method = methods.contains(widget.defaultMethod) ? widget.defaultMethod : null;
  late final amount = TextEditingController(text: widget.owed.toStringAsFixed(widget.owed == widget.owed.roundToDouble() ? 0 : 2));
  final reference = TextEditingController(), note = TextEditingController();

  @override
  void dispose() {
    amount.dispose();
    reference.dispose();
    note.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final v = num.tryParse(amount.text.trim());
    final ok = v != null && v > 0 && v <= widget.owed && method != null;
    return AlertDialog(
      title: Text('Pay ${widget.name}'),
      content: SingleChildScrollView(child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Owed: ${gmd(widget.owed)}'),
        Text('Pay to: ${widget.to}', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 10),
        TextField(controller: amount, keyboardType: const TextInputType.numberWithOptions(decimal: true),
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(labelText: 'Amount paid (D) *', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        DropdownButtonFormField<String>(
          initialValue: method,
          decoration: const InputDecoration(labelText: 'Paid by *', border: OutlineInputBorder()),
          items: methods.map((m) => DropdownMenuItem(value: m, child: Text(m))).toList(),
          onChanged: (x) => setState(() => method = x),
        ),
        const SizedBox(height: 10),
        TextField(controller: reference,
          decoration: const InputDecoration(labelText: 'Transaction reference', border: OutlineInputBorder())),
        const SizedBox(height: 10),
        TextField(controller: note, decoration: const InputDecoration(labelText: 'Note', border: OutlineInputBorder())),
      ])),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        FilledButton(
          onPressed: ok ? () => Navigator.pop(context, (v, method!, reference.text.trim(), note.text.trim())) : null,
          child: const Text('Record payout')),
      ],
    );
  }
}
