import 'i18n/material.dart';

import 'finance_service.dart';
import 'fare_adjustment.dart';
import 'info_button.dart';
import 'local_request_service.dart';

String gmd(num value) => 'D${value.toStringAsFixed(value == value.roundToDouble() ? 0 : 2)}';

/// What the rider sees about money for one delivery: what to collect, what is
/// already paid, and what they earn. Never shows business totals.
class RiderPaymentPanel extends StatefulWidget {
  const RiderPaymentPanel({super.key, required this.reference});
  final String reference;
  @override
  State<RiderPaymentPanel> createState() => _RiderPaymentPanelState();
}

class _RiderPaymentPanelState extends State<RiderPaymentPanel> {
  Map<String, dynamic>? record;
  FinanceRates rates = FinanceRates.trial;
  bool saving = false;
  String? error;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    _load();
  }

  @override
  void dispose() {
    LocalRequestService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final r = await LocalRequestService.byReference(widget.reference);
    final current = await FinanceLedger.currentRates();
    if (mounted) setState(() { record = r; rates = current; });
  }

  Future<void> _confirmCash() async {
    final r = record;
    if (r == null || saving) return;
    final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
      title: Text('Cash received: ${gmd(PaymentRules.amountToCollect(r))}?'),
      content: const Text('Confirm only after you have the cash in hand. The customer will see that you confirmed it.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Yes, I have the cash')),
      ],
    ));
    if (ok != true || !mounted) return;
    setState(() { saving = true; error = null; });
    try {
      await PaymentActions.confirmCash(widget.reference, '${r['assignedRiderId']}');
    } catch (e) {
      if (mounted) setState(() => error = e is StateError ? e.message : '$e');
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final r = record;
    if (r == null) return const SizedBox.shrink();
    if (!PaymentRules.tracked(r)) {
      return const Card(child: Padding(padding: EdgeInsets.all(16),
        child: Text('Payment tracking is not available for this older preview request.')));
    }
    final paid = PaymentRules.isPaid(r);
    final cash = PaymentRules.isCash(r);
    final toCollect = PaymentRules.amountToCollect(r);
    final rate = EarningsCalculator.commissionRate(r, rates);
    final commission = PaymentRules.fee(r) * rate;
    final statusColor = paid ? const Color(0xFF187344) : const Color(0xFFB42318);
    Widget line(String label, String value, {bool bold = false, Color? color}) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: [
        Expanded(child: Text(label)),
        Text(value, style: TextStyle(fontWeight: bold ? FontWeight.bold : FontWeight.w500, color: color)),
      ]),
    );
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        InfoHeading('Payment', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
          info: 'Cash: confirm only once the cash is in your hand. All cash you collect is handed in to Spectrum; '
              'your earnings are paid to you separately. Mobile money and card payments are confirmed by the payment provider, '
              'never by the rider.'),
        const SizedBox(height: 8),
        if (cash && !paid) Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(color: const Color(0xFFFFF1B8), borderRadius: BorderRadius.circular(10)),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('AMOUNT TO COLLECT IN CASH', style: TextStyle(fontWeight: FontWeight.bold, color: Color(0xFF806000))),
            Text(gmd(toCollect), style: const TextStyle(fontSize: 28, fontWeight: FontWeight.bold, color: Color(0xFF806000))),
            Text(PaymentRules.timingLabel(r), style: const TextStyle(color: Color(0xFF806000))),
          ]),
        ),
        const SizedBox(height: 8),
        if (FareAdjustment.of(r) != null && FareAdjustment.status(r) != FareAdjustment.declined &&
            !FareAdjustment.isAwaiting(r))
          line('Booked price', gmd(FareAdjustment.bookedFee(r))),
        line(FareAdjustment.of(r) != null && !FareAdjustment.isAwaiting(r) && FareAdjustment.status(r) != FareAdjustment.declined
            ? 'Final delivery charge' : 'Delivery charge (customer pays)', gmd(PaymentRules.fee(r))),
        if (FareAdjustment.isAwaiting(r))
          line('Proposed new price', '${gmd((FareAdjustment.of(r)!['finalFee'] as num))} (awaiting customer)'),
        if (PaymentRules.previouslyPaid(r) > 0 && !paid) line('Already paid', gmd(PaymentRules.previouslyPaid(r))),
        line('Payment method', PaymentRules.method(r)),
        line('When', PaymentRules.timingLabel(r)),
        line('Status', PaymentRules.statusLabel(r), bold: true, color: statusColor),
        if (!cash) line('Amount to collect', gmd(0)),
        const Divider(height: 20),
        line('Your commission (${(rate * 100).round()}%)', gmd(commission)),
        line('Your earnings from this delivery', gmd(commission), bold: true),
        if (cash && !paid) ...[
          const SizedBox(height: 12),
          FilledButton.icon(
            onPressed: saving ? null : _confirmCash,
            icon: const Icon(Icons.payments_outlined),
            label: Text(saving ? 'Saving…' : 'Confirm ${gmd(toCollect)} cash received'),
          ),
        ],
        if (!cash && !paid) const Padding(
          padding: EdgeInsets.only(top: 8),
          child: Text('Do not accept cash for this delivery.', style: TextStyle(fontWeight: FontWeight.w600)),
        ),
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ],
    )));
  }
}
