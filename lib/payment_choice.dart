import 'info_button.dart';
import 'i18n/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// "How would you like to pay?" Tapping Cash asks in a window who gives the money to the rider
/// (owner's decision, 27 Dec). With several drop-offs the sender always pays, so nothing is asked.
/// Mobile money and Bank Card are always paid online straight away ("Pay now").
class PaymentChoice extends StatelessWidget {
  const PaymentChoice({super.key, required this.method, required this.timing, required this.onChanged,
      this.enabled = true, this.collected = false, this.trip = false, this.cashOnly = false, this.bring = false, this.usual, this.onMakeUsual});

  /// 'Cash', 'Mobile Money' or 'Bank Card' (empty = not chosen yet).
  final String method;
  /// 'Pay now' (online), 'Pay at pickup' or 'Pay at delivery' (cash). Empty = not chosen yet.
  final String timing;
  final void Function(String method, String timing) onChanged;
  final bool enabled;
  /// The parcel is already collected: cash can only be paid at drop-off.
  final bool collected;
  /// Several drop-offs: the sender pays the whole trip.
  final bool trip;
  /// Dispatch books for a person on WhatsApp: nobody is there to use the payment page.
  final bool cashOnly;
  /// "Bring it to me": the customer pays when the rider brings it, so nothing is asked.
  final bool bring;
  /// The customer's usual way to pay (for "Make this my usual way to pay").
  final String? usual;
  final VoidCallback? onMakeUsual;

  /// Set to false to hide Bank Card in the app (booking, payment change, Profile) – e.g. while
  /// Modem Pay card payments are not working. Mobile money and cash stay.
  static const showBankCard = true;
  static const methods = ['Cash', 'Mobile Money', if (showBankCard) 'Bank Card'];

  static String title(String m) => switch (m) {
        'Mobile Money' => 'Mobile money',
        'Bank Card' => 'Bank Card (Visa and Mastercard)',
        _ => m,
      };
  static String subtitle(String m) => switch (m) {
        'Cash' => 'Pay the rider in cash',
        'Mobile Money' => 'Wave, Yonna, APS, Afrimoney and more',
        _ => 'Visa or Mastercard',
      };
  static IconData icon(String m) => switch (m) {
        'Cash' => Icons.payments_outlined,
        'Mobile Money' => Icons.phone_android,
        _ => Icons.credit_card,
      };

  /// Is the choice complete?
  static bool complete(String method, String timing) =>
      methods.contains(method) &&
      (method == 'Cash' ? (timing == 'Pay at pickup' || timing == 'Pay at delivery') : timing == 'Pay now');

  /// One drop-off, paid in cash: who gives the money to the rider? Closing the window changes nothing.
  Future<void> _askWhoPays(BuildContext context) async {
    Widget answer(BuildContext dialog, String value, IconData icon, String who, String when) => Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
      child: OutlinedButton(
        style: OutlinedButton.styleFrom(
          padding: const EdgeInsets.all(14), alignment: Alignment.centerLeft,
          backgroundColor: method == 'Cash' && timing == value ? const Color(0xFFFFF1B8) : null,
          foregroundColor: method == 'Cash' && timing == value ? const Color(0xFF2B2100) : null,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12))),
        onPressed: () => Navigator.pop(dialog, value),
        child: Row(children: [
          Icon(icon, size: 28),
          const SizedBox(width: 12),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(who, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold)),
            Text(when),
          ])),
        ]),
      ),
    );
    final picked = await showDialog<String>(context: context, builder: (dialog) => SimpleDialog(
      title: const Text('Who will pay the rider?'),
      children: [
        answer(dialog, 'Pay at pickup', Icons.upload_outlined, 'The sender', 'Pays when the rider takes the package'),
        answer(dialog, 'Pay at delivery', Icons.download_outlined, 'The receiver', 'Pays when the rider brings the package'),
      ],
    ));
    if (picked != null) onChanged('Cash', picked);
  }

  Widget _who(BuildContext context, String value, IconData icon, String who, String when) {
    final chosen = timing == value;
    final scheme = Theme.of(context).colorScheme;
    return Expanded(child: Material(
      color: chosen ? const Color(0xFFFFF1B8) : scheme.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: chosen ? const Color(0xFFB45309) : scheme.outline, width: chosen ? 3 : 1)),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: enabled ? () => onChanged('Cash', value) : null,
        child: Padding(padding: const EdgeInsets.fromLTRB(8, 14, 8, 14), child: Column(children: [
          Icon(chosen ? Icons.check_circle : icon, size: 34, color: chosen ? const Color(0xFF187344) : scheme.onSurfaceVariant),
          const SizedBox(height: 6),
          Text(who, textAlign: TextAlign.center, style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold,
            color: chosen ? const Color(0xFF2B2100) : null)),
          Text(when, textAlign: TextAlign.center, style: TextStyle(fontSize: 13,
            color: chosen ? const Color(0xFF3D2E00) : scheme.onSurfaceVariant)),
        ])),
      ),
    ));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget option(String m) {
      final chosen = method == m;
      return Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Material(
          color: chosen ? const Color(0xFFFFF1B8) : scheme.surface,
          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
            side: BorderSide(color: chosen ? const Color(0xFFB45309) : scheme.outlineVariant, width: chosen ? 2 : 1)),
          child: InkWell(
            borderRadius: BorderRadius.circular(12),
            onTap: !enabled ? null : m != 'Cash' ? () => onChanged(m, 'Pay now')
                : collected ? () => onChanged(m, 'Pay at delivery')
                : trip ? () => onChanged(m, 'Pay at pickup')
                : cashOnly ? null // already chosen; the two buttons follow
                : bring ? () => onChanged(m, 'Pay at delivery') : () => _askWhoPays(context),
            child: Padding(padding: const EdgeInsets.fromLTRB(12, 12, 8, 12), child: Row(children: [
              Icon(icon(m), color: chosen ? const Color(0xFF3D2E00) : scheme.onSurfaceVariant),
              const SizedBox(width: 12),
              Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Text(title(m), style: TextStyle(fontWeight: FontWeight.bold, fontSize: 16,
                    color: chosen ? const Color(0xFF2B2100) : null)),
                Text(subtitle(m), style: TextStyle(fontSize: 13,
                    color: chosen ? const Color(0xFF3D2E00) : scheme.onSurfaceVariant)),
              ])),
              Icon(chosen ? Icons.radio_button_checked : Icons.radio_button_off,
                color: chosen ? const Color(0xFFB45309) : scheme.outline),
            ])),
          ),
        ),
      );
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final m in methods) if (!cashOnly || m == 'Cash') option(m),
      if (method == 'Cash' && (collected || trip)) Padding(padding: const EdgeInsets.only(top: 6), child: Text(
        collected ? 'The package is already collected, so cash is paid at the drop-off.'
            : 'Pay the rider the whole amount in cash at the pickup. The people receiving the packages pay nothing.')),
      // Dispatch books (only cash): two buttons side by side, nothing chosen beforehand (owner's decision, 29 Dec).
      if (cashOnly && !collected && !trip) ...[
        const SizedBox(height: 10),
        const Text('Who will pay the rider?', style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const SizedBox(height: 8),
        IntrinsicHeight(child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          _who(context, 'Pay at pickup', Icons.north_east, 'The sender', 'When the rider takes the package'),
          const SizedBox(width: 10),
          _who(context, 'Pay at delivery', Icons.south_west, 'The receiver', 'When the rider brings the package'),
        ])),
      ],
      // One drop-off: the answer, and a way to change it (customers: the window stays, owner 29 Dec).
      if (method == 'Cash' && !cashOnly && !collected && !trip) OutlinedButton.icon(
        style: OutlinedButton.styleFrom(padding: const EdgeInsets.all(12), alignment: Alignment.centerLeft),
        onPressed: !enabled ? null : () => _askWhoPays(context),
        icon: Icon(timing == 'Pay at pickup' || timing == 'Pay at delivery' ? Icons.check_circle_outline : Icons.help_outline),
        label: Text(timing == 'Pay at pickup' ? 'The sender pays when the rider takes the package. Tap to change.'
            : timing == 'Pay at delivery' && bring ? 'You pay when the rider brings it. Tap to change.'
            : timing == 'Pay at delivery' ? 'The receiver pays when the rider brings the package. Tap to change.'
            : 'Who will pay the rider? Tap to choose.'),
      ),
      if (method == 'Mobile Money' || method == 'Bank Card') Padding(
        padding: const EdgeInsets.only(top: 4),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Icon(Icons.arrow_downward, size: 20),
          const SizedBox(width: 6),
          Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(method == 'Bank Card' ? 'Next: tap the button below. Then the payment page opens, where you enter your card.'
                : 'Next: tap the button below. Then the payment page opens, where you choose your wallet and enter your number.',
              style: const TextStyle(fontWeight: FontWeight.bold)),
          ])),
          const InfoButton('We look for a rider as soon as your payment is confirmed. '
              'A booking that is not paid within 1 hour is cancelled (scheduled: at the pickup time).', title: 'Paying online'),
        ]),
      ),
      if (onMakeUsual != null && methods.contains(method)) Align(
        alignment: Alignment.centerLeft,
        child: usual == method
            ? Padding(padding: const EdgeInsets.only(top: 6),
                child: Text('✓ Your usual way to pay', style: TextStyle(color: scheme.primary, fontWeight: FontWeight.w600)))
            : TextButton.icon(onPressed: onMakeUsual, icon: const Icon(Icons.star_outline),
                label: const Text('Make this my usual way to pay')),
      ),
    ]);
  }
}

/// The customer's usual way to pay, chosen first when booking.
class PaymentDefault {
  static const _key = 'payment_default_method';
  static Future<String?> get() async {
    final v = (await SharedPreferences.getInstance()).getString(_key);
    return PaymentChoice.methods.contains(v) ? v : null;
  }

  static Future<void> set(String? method) async {
    final p = await SharedPreferences.getInstance();
    if (method == null || !PaymentChoice.methods.contains(method)) {
      await p.remove(_key);
    } else {
      await p.setString(_key, method);
    }
  }
}

/// Profile: "Usual way to pay".
class PaymentDefaultTile extends StatefulWidget {
  const PaymentDefaultTile({super.key});
  @override
  State<PaymentDefaultTile> createState() => _PaymentDefaultTileState();
}

class _PaymentDefaultTileState extends State<PaymentDefaultTile> {
  String? usual;
  bool loaded = false;

  @override
  void initState() {
    super.initState();
    PaymentDefault.get().then((v) { if (mounted) setState(() { usual = v; loaded = true; }); });
  }

  Future<void> _choose() async {
    final picked = await showDialog<String>(context: context, builder: (d) => SimpleDialog(
      title: const Text('Usual way to pay'),
      children: [
        for (final m in PaymentChoice.methods) SimpleDialogOption(
          onPressed: () => Navigator.pop(d, m),
          child: ListTile(contentPadding: EdgeInsets.zero, leading: Icon(PaymentChoice.icon(m)),
            title: Text(PaymentChoice.title(m)),
            trailing: usual == m ? const Icon(Icons.check) : null),
        ),
        SimpleDialogOption(
          onPressed: () => Navigator.pop(d, ''),
          child: const ListTile(contentPadding: EdgeInsets.zero, leading: Icon(Icons.block), title: Text('No usual way – ask me each time')),
        ),
      ],
    ));
    if (picked == null) return;
    await PaymentDefault.set(picked.isEmpty ? null : picked);
    if (mounted) setState(() => usual = picked.isEmpty ? null : picked);
  }

  @override
  Widget build(BuildContext context) {
    if (!loaded) return const SizedBox.shrink();
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(usual == null ? Icons.account_balance_wallet_outlined : PaymentChoice.icon(usual!)),
      title: const Text('Usual way to pay'),
      subtitle: Text(usual == null
          ? 'Not set – you choose each time'
          : PaymentChoice.title(usual!)),
      trailing: const Icon(Icons.edit_outlined),
      onTap: _choose,
    );
  }
}
