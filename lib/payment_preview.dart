import 'package:flutter/material.dart';

/// Read-only Phase 3A presentation. Never represents a verified payment.
class SpectrumPaymentPreview extends StatelessWidget {
  final num? estimatedFee;
  final String? timing;
  final String? method;
  final bool provisional;

  const SpectrumPaymentPreview({super.key, this.estimatedFee, this.timing,
    this.method, this.provisional = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final estimate = estimatedFee == null ? 'Awaiting route estimate' :
      'D${estimatedFee!.toStringAsFixed(0)}';
    Widget item(String label, String value) => Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Expanded(child: Text(label, style: theme.textTheme.bodyMedium)),
        const SizedBox(width: 12),
        Flexible(child: Text(value, textAlign: TextAlign.end,
          style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600))),
      ]),
    );
    return Card(
      child: Padding(padding: const EdgeInsets.all(16), child: Column(
        crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('Payment overview · preview', style: theme.textTheme.titleMedium),
          const SizedBox(height: 10),
          item('Estimated delivery fee', estimate),
          item('Verified final fee', 'Not yet verified'),
          item('Confirmed payment', 'None'),
          item('Payment status', 'Not submitted'),
          if (timing != null && timing!.isNotEmpty) item('Preferred timing', timing!),
          if (method != null && method!.isNotEmpty) item('Preferred method', method!),
          const Divider(height: 24),
          if (provisional) const Text('This estimate is provisional. A revised fare requires customer approval.'),
          const Text('The final fee must be justified and verified. Any additional balance must be paid before package handover unless Dispatch approves a documented exception.'),
          const SizedBox(height: 8),
          const Text('If you overpay, an eligible refund or wallet credit may be offered—not both for the same amount. Wallet and refund processing are not active.'),
          const SizedBox(height: 8),
          Text('Simulation only. No booking, payment, refund or wallet transaction is created.',
            style: theme.textTheme.bodySmall),
        ],
      )),
    );
  }
}
