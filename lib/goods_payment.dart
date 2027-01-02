import 'package:url_launcher/url_launcher.dart';

import 'finance_widgets.dart' show gmd;
import 'i18n/material.dart';
import 'phone_box.dart' show PhoneRule;

/// "Bring it to me": who pays the shop? (owner's decision, 29 Dec; SQL 72).
/// This money is only between the customer and the rider. It is never part of the delivery price,
/// the rider's earnings or the cash he hands in.
class Goods {
  const Goods(this.payment, this.amount);
  /// 'send_first': the customer sends the rider the money before he pays the shop.
  /// 'pay_back': the rider pays, and gets it back in cash at the drop-off.
  final String payment;
  final num amount;
  bool get sendFirst => payment == 'send_first';

  /// The same limit as on the server (app_settings.goods_max_gmd).
  static const max = 1000;
  /// Does not lower the acceptance rate (SQL 72 looks for exactly this text).
  static const cannotPay = 'I cannot pay the shop';

  /// From the server: an offer, or the 'parcel' of a delivery. Null = nothing to pay at the shop.
  static Goods? of(Map<String, dynamic>? r) {
    final payment = '${r?['goods_payment'] ?? ''}';
    final amount = r?['goods_amount_gmd'];
    final value = amount is num ? amount : num.tryParse('${amount ?? ''}');
    return payment.isEmpty || value == null || value <= 0 ? null : Goods(payment, value);
  }

  /// "350", also typed with Arabic digits, with "D" or with a comma. Null = no amount.
  static int? read(String text) {
    final plain = String.fromCharCodes([
      for (final c in text.runes) c >= 0x660 && c <= 0x669 ? c - 0x660 + 48 : c >= 0x6F0 && c <= 0x6F9 ? c - 0x6F0 + 48 : c,
    ]);
    final value = num.tryParse(plain.replaceAll(RegExp(r'[Dd\s,]'), ''));
    return value == null || value <= 0 ? null : value.ceil();
  }

  /// What is still missing in the booking (empty = complete).
  static String problem(String choice, String amount) {
    if (choice.isEmpty) return 'Please say whether it is already paid.';
    if (choice == 'paid') return '';
    final value = read(amount);
    if (value == null) return 'Please enter the price of what we collect.';
    return value > max ? 'The rider can pay at most ${gmd(max)} at the shop. Please pay the shop yourself.' : '';
  }

  /// For the customer, after booking.
  String get forCustomer => sendFirst
      ? 'Send ${gmd(amount)} to the rider when he accepts. He pays the shop with it.'
      : 'Pay the rider ${gmd(amount)} back in cash when he brings it.';
}

/// Booking: "Is it already paid?"
class GoodsQuestion extends StatelessWidget {
  const GoodsQuestion({super.key, required this.choice, required this.amount, required this.onChanged});
  /// '', 'paid', 'send_first' or 'pay_back'.
  final String choice;
  final TextEditingController amount;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget option(String value, IconData icon, String title, String text) {
      final chosen = choice == value;
      return Padding(padding: const EdgeInsets.only(bottom: 8), child: Material(
        color: chosen ? const Color(0xFFFFF1B8) : scheme.surface,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: chosen ? const Color(0xFFB45309) : scheme.outlineVariant, width: chosen ? 2 : 1)),
        child: InkWell(borderRadius: BorderRadius.circular(12), onTap: () => onChanged(value),
          child: Padding(padding: const EdgeInsets.all(12), child: Row(children: [
            Icon(icon, size: 30, color: chosen ? const Color(0xFF3D2E00) : scheme.onSurfaceVariant),
            const SizedBox(width: 12),
            Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Text(title, style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: chosen ? const Color(0xFF2B2100) : null)),
              Text(text, style: TextStyle(fontSize: 13, color: chosen ? const Color(0xFF3D2E00) : scheme.onSurfaceVariant)),
            ])),
            Icon(chosen ? Icons.radio_button_checked : Icons.radio_button_off,
              color: chosen ? const Color(0xFFB45309) : scheme.outline),
          ]))),
      ));
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      const Text('Is it already paid?', style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold)),
      const SizedBox(height: 10),
      option('paid', Icons.check_circle_outline, 'Yes, it is paid', 'The rider only collects it.'),
      option('send_first', Icons.phone_android, 'No, I will send the money to the rider', 'He pays the shop with it.'),
      option('pay_back', Icons.payments_outlined, 'No, I will pay the rider back', 'In cash, when he brings it.'),
      if (choice == 'send_first' || choice == 'pay_back') ...[
        const SizedBox(height: 6),
        TextField(controller: amount, keyboardType: TextInputType.number,
          style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold),
          decoration: const InputDecoration(labelText: 'How much does it cost? *', prefixText: 'D ', border: OutlineInputBorder())),
        const SizedBox(height: 6),
        Text('At most ${gmd(Goods.max)}. This is not part of the delivery price.', style: Theme.of(context).textTheme.bodySmall),
      ],
    ]);
  }
}

/// Rider: the money for the shop, before he accepts and during the delivery.
class GoodsRiderBox extends StatelessWidget {
  const GoodsRiderBox({super.key, required this.goods, this.collected = false, this.offer = false});
  final Goods goods;
  /// The parcel is with the rider: now it is about getting the money back.
  final bool collected;
  final bool offer;

  @override
  Widget build(BuildContext context) {
    const dark = Color(0xFF123A6B);
    if (collected && goods.sendFirst) return const SizedBox.shrink(); // nothing left to do
    return Container(
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFDCEBFF), borderRadius: BorderRadius.circular(10)),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        const Icon(Icons.storefront, color: dark, size: 28),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(collected ? 'Get ${gmd(goods.amount)} back for the goods' : 'Pay ${gmd(goods.amount)} at the shop',
            style: const TextStyle(color: dark, fontSize: 19, fontWeight: FontWeight.w800)),
          Text(collected ? 'In cash, before you hand over the package.'
              : goods.sendFirst ? 'The customer sends you this money first.' : 'The customer pays you back in cash at the drop-off.',
            style: const TextStyle(color: dark, fontSize: 15)),
          if (!offer && !collected) Text(goods.sendFirst
              ? 'Do not pay before you have the money. Never pay more than this.' : 'Never pay more than this.',
            style: const TextStyle(color: dark, fontWeight: FontWeight.w600)),
        ])),
      ]),
    );
  }

  /// Before "Parcel delivered": true = the rider has his money.
  static Future<bool> askPaidBack(BuildContext context, Goods goods) async => await showDialog<bool>(
    context: context, builder: (dialog) => AlertDialog(
      icon: const Icon(Icons.payments_outlined, size: 40, color: Color(0xFF123A6B)),
      title: Text('Do you have your ${gmd(goods.amount)} back?'),
      content: const Text('It is the money that you paid at the shop. If the customer does not pay it, keep the package and call Dispatch. SmileYobu then pays you.'),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialog, false), child: const Text('Not yet')),
        FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('Yes, I have it')),
      ],
    )) ?? false;
}

/// Customer, while the delivery is under way: what he still has to do for the goods.
class GoodsCustomerCard extends StatelessWidget {
  const GoodsCustomerCard({super.key, required this.goods, required this.collected, this.riderName = '', this.riderPhone = ''});
  final Goods goods;
  final bool collected;
  final String riderName, riderPhone;

  @override
  Widget build(BuildContext context) {
    const dark = Color(0xFF123A6B);
    if (goods.sendFirst && collected) return const SizedBox.shrink();
    final phone = riderPhone == 'null' ? '' : riderPhone;
    return Container(
      margin: const EdgeInsets.only(top: 14),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(color: const Color(0xFFDCEBFF), borderRadius: BorderRadius.circular(12)),
      child: Row(children: [
        const Icon(Icons.storefront, color: dark, size: 28),
        const SizedBox(width: 10),
        Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(goods.sendFirst ? 'Send the rider ${gmd(goods.amount)} now' : 'Have ${gmd(goods.amount)} ready for the rider',
            style: const TextStyle(color: dark, fontSize: 17, fontWeight: FontWeight.w800)),
          Text(goods.sendFirst ? 'He pays the shop with it.' : 'He paid it at the shop for you.', style: const TextStyle(color: dark)),
          if (goods.sendFirst && phone.isNotEmpty) SelectableText(phone,
            style: const TextStyle(color: dark, fontSize: 17, fontWeight: FontWeight.w700)),
        ])),
        if (goods.sendFirst && phone.isNotEmpty) IconButton.filledTonal(tooltip: tr('Call the rider'), icon: const Icon(Icons.call),
          onPressed: () => launchUrl(Uri(scheme: 'tel', path: PhoneRule.dial(phone)))),
      ]),
    );
  }
}
