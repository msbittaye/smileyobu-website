import 'package:flutter/material.dart';

import 'finance_widgets.dart' show gmd;
import 'goods_payment.dart' show Goods;
import 'supabase/dispatch_server.dart';

/// Dispatch, inside a booking: the customer did not pay the rider back for the goods (owner's decision, 29 Dec).
/// SmileYobu then owes the rider the money, and the customer cannot use "I will pay the rider back" until he pays.
class GoodsDebtBox extends StatefulWidget {
  const GoodsDebtBox({super.key, required this.deliveryId, required this.goods, required this.unpaid, required this.settled});
  final String deliveryId;
  final Goods goods;
  final bool unpaid, settled;
  @override
  State<GoodsDebtBox> createState() => _GoodsDebtBoxState();
}

class _GoodsDebtBoxState extends State<GoodsDebtBox> {
  late bool unpaid = widget.unpaid, settled = widget.settled;
  bool busy = false;

  @override
  void didUpdateWidget(GoodsDebtBox old) {
    super.didUpdateWidget(old);
    if (old.unpaid != widget.unpaid || old.settled != widget.settled) { unpaid = widget.unpaid; settled = widget.settled; }
  }

  Future<void> _do(String action) async {
    if (action == 'unpaid') {
      final yes = await showDialog<bool>(context: context, builder: (dialog) => AlertDialog(
        title: const Text('The customer did not pay the rider back?'),
        content: Text('SmileYobu pays ${gmd(widget.goods.amount)} to the rider. The customer cannot choose '
            '"I will pay the rider back" again until he has paid SmileYobu.'),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Go back')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Yes, not paid')),
        ]));
      if (yes != true || !mounted) return;
    }
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      final answer = await DispatchServer.goods(widget.deliveryId, action);
      if (mounted) setState(() { unpaid = action != 'undo'; settled = action == 'paid_us'; });
      messenger.showSnackBar(SnackBar(content: Text('${answer['message'] ?? 'Saved'}')));
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(DispatchServer.friendly(e))));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (settled) return const Padding(padding: EdgeInsets.only(top: 6), child: Text('Goods: the customer has paid SmileYobu.'));
    if (!unpaid) {
      return Align(alignment: Alignment.centerLeft, child: OutlinedButton.icon(
        onPressed: busy ? null : () => _do('unpaid'),
        icon: const Icon(Icons.money_off), label: const Text('Customer did not pay the rider back')));
    }
    return Container(
      margin: const EdgeInsets.only(top: 8), padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFFFE8D6), borderRadius: BorderRadius.circular(10)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('${gmd(widget.goods.amount)} not paid back. SmileYobu owes it to the rider; the customer owes it to SmileYobu.',
          style: const TextStyle(color: Color(0xFF7A2E0E), fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        FilledButton(onPressed: busy ? null : () => _do('paid_us'), child: const Text('The customer has paid SmileYobu')),
        TextButton(onPressed: busy ? null : () => _do('undo'), child: const Text('Undo: the rider got his money')),
      ]),
    );
  }
}
