import 'dart:async';

import 'package:flutter/material.dart';

import 'current_location.dart';
import 'delivery_chat.dart';
import 'dispatch_service.dart';
import 'finance_service.dart';
import 'finance_widgets.dart';
import 'local_request_service.dart';
import 'photo_capture.dart';
import 'route_planner.dart';
import 'phone_box.dart' show PhoneBox, PhoneRule;

/// Agreed delivery rules.
class DeliveryRules {
  /// The rider calls and waits this long before a parcel is returned.
  static const waitMinutes = 10;
  /// Further than this from the drop-off pin, the rider is asked why.
  static const dropoffToleranceMeters = 300.0;
  /// The customer pays this share of the delivery charge for a return trip.
  static const returnFeeShare = 0.5;

  static const customerNotice =
      'If the receiver is not available, the rider will call and wait up to $waitMinutes minutes. '
      'With the receiver\'s agreement by phone or chat, the package can be handed to someone else. '
      'If the receiver cannot be reached, the package is returned to the sender and half of the delivery charge is added for the return trip.';

  static double returnFeeFor(Map<String, dynamic> r) =>
      (PaymentRules.fee(r) * returnFeeShare).roundToDouble();
}

/// Recording what happened at the destination.
class DeliveryOutcomes {
  static Future<void> markRecipientAbsent(String reference) => LocalRequestService.setFields(reference,
    {'absentSince': DateTime.now().toIso8601String()},
    history: 'Rider reports receiver not available; waiting and calling');

  static Future<void> recipientReached(String reference) => LocalRequestService.setFields(reference,
    {'absentSince': null}, history: 'Receiver reached; delivery continues');

  static Future<void> startReturn(String reference) => LocalRequestService.transact<void>((records) {
    final r = records.firstWhere((x) => x['reference'] == reference,
      orElse: () => throw StateError('Delivery not found on this device'));
    final since = DateTime.tryParse('${r['absentSince'] ?? ''}');
    if (since == null) throw StateError('Report the receiver as not available first.');
    if (DateTime.now().difference(since).inMinutes < DeliveryRules.waitMinutes) {
      throw StateError('Please keep calling for the full ${DeliveryRules.waitMinutes} minutes before returning the package.');
    }
    final fee = DeliveryRules.returnFeeFor(r);
    r['returnStarted'] = DateTime.now().toIso8601String();
    r['returnFeeGmd'] = fee;
    final events = (r['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    r['statusHistory'] = [...events,
      '${DateTime.now().toIso8601String()} | Receiver not reached after ${DeliveryRules.waitMinutes} minutes; returning to sender (return charge ${gmd(fee)})'];
  });

  static Future<void> completeReturn(String reference, String photoPath) => LocalRequestService.transact<void>((records) {
    final r = records.firstWhere((x) => x['reference'] == reference,
      orElse: () => throw StateError('Delivery not found on this device'));
    if (r['returnStarted'] == null) throw StateError('This package is not being returned.');
    final now = DateTime.now().toIso8601String();
    r['status'] = LocalRequestService.stages.last;
    r['outcome'] = 'returned';
    r['completedAt'] = now;
    r['returnPhotoPath'] = photoPath;
    final events = (r['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    r['statusHistory'] = [...events, '$now | Package returned to the sender'];
  });

  /// "Expected delivery by" time, from acceptance and the travel estimate.
  static DateTime? expectedBy(Map<String, dynamic> r) {
    final accepted = DateTime.tryParse('${r['acceptedAt'] ?? ''}');
    final p = DispatchService.pickupPoint(r), d = DispatchService.dropPoint(r);
    if (accepted == null || p == null || d == null) return null;
    final toPickup = (r['pickupEtaMinutesAtAcceptance'] as num?)?.toDouble() ?? 15;
    final minutes = toPickup + RoutePlanner.travelMinutes(p, d) + 2 * RouteRules.stopMinutes;
    return accepted.add(Duration(minutes: minutes.ceil()));
  }

  static String clock(DateTime time) {
    final t = time.toLocal();
    return '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
  }
}

/// Who received the parcel. Returns null if the rider cancels.
Future<Map<String, dynamic>?> askHandover(BuildContext context) => showDialog<Map<String, dynamic>>(
  context: context, builder: (_) => const _HandoverDialog());

class _HandoverDialog extends StatefulWidget {
  const _HandoverDialog();
  @override
  State<_HandoverDialog> createState() => _HandoverDialogState();
}

class _HandoverDialogState extends State<_HandoverDialog> {
  String type = 'recipient';
  String agreedBy = 'Phone call';
  final name = TextEditingController();
  final relationship = TextEditingController();
  final phone = TextEditingController();
  String? error;

  @override
  void dispose() {
    name.dispose();
    relationship.dispose();
    phone.dispose();
    super.dispose();
  }

  void _done() {
    if (type == 'someone_else' && (name.text.trim().isEmpty || relationship.text.trim().isEmpty ||
        !PhoneRule.valid(phone.text))) {
      setState(() => error = 'Enter the name, relationship and phone number of the person receiving the package.');
      return;
    }
    Navigator.pop(context, <String, dynamic>{
      'type': type,
      if (type == 'someone_else') ...{
        'name': name.text.trim(), 'relationship': relationship.text.trim(),
        'phone': phone.text.trim(), 'agreedBy': agreedBy,
      },
      'at': DateTime.now().toIso8601String(),
    });
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: const Text('Who received the package?'),
    content: SingleChildScrollView(child: RadioGroup<String>(
      groupValue: type,
      onChanged: (v) => setState(() => type = v ?? type),
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        const RadioListTile<String>(value: 'recipient', contentPadding: EdgeInsets.zero,
          title: Text('The receiver')),
        const RadioListTile<String>(value: 'someone_else', contentPadding: EdgeInsets.zero,
          title: Text('Someone else, with the receiver\'s agreement')),
        if (type == 'someone_else') ...[
          const Text('Only hand it over if the receiver agreed by phone or chat.'),
          const SizedBox(height: 10),
          TextField(controller: name, textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(labelText: 'Name of the person *', border: OutlineInputBorder())),
          const SizedBox(height: 10),
          TextField(controller: relationship, textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Relationship to receiver *', hintText: 'e.g. brother, neighbour',
              border: OutlineInputBorder())),
          const SizedBox(height: 10),
          PhoneBox(controller: phone, label: 'Their phone number *'),
          const SizedBox(height: 10),
          DropdownButtonFormField<String>(
            initialValue: agreedBy,
            decoration: const InputDecoration(labelText: 'How did the receiver agree?', border: OutlineInputBorder()),
            items: const [
              DropdownMenuItem(value: 'Phone call', child: Text('Phone call')),
              DropdownMenuItem(value: 'Chat', child: Text('Chat in the app')),
            ],
            onChanged: (v) => setState(() => agreedBy = v ?? agreedBy),
          ),
        ],
        if (error != null) Padding(padding: const EdgeInsets.only(top: 8),
          child: Text(error!, style: TextStyle(color: Theme.of(context).colorScheme.error))),
      ]),
    )),
    actions: [
      TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
      FilledButton(onPressed: _done, child: const Text('Continue')),
    ],
  );
}

/// Compares the rider's position with the drop-off pin. Returns the check
/// to save, or null if the rider goes back to find the right place.
Future<Map<String, dynamic>?> checkDropoffLocation(BuildContext context, Map<String, dynamic> r) async {
  final drop = DispatchService.dropPoint(r);
  if (drop == null) return <String, dynamic>{'skipped': 'no drop-off pin'};
  final messenger = ScaffoldMessenger.of(context);
  messenger.showSnackBar(const SnackBar(content: Text('Checking your location…'), duration: Duration(seconds: 3)));
  try {
    final here = await CurrentLocation.get().timeout(const Duration(seconds: 25));
    final meters = RoutePlanner.straightKm(here, drop) * 1000;
    final check = <String, dynamic>{'distanceM': meters.round(), 'lat': here.latitude, 'lng': here.longitude};
    if (meters <= DeliveryRules.dropoffToleranceMeters) return check;
    if (!context.mounted) return null;
    final reason = await showDialog<String>(context: context, builder: (dialogContext) => SimpleDialog(
      title: Text('Are you at the right location? You are about ${meters >= 1000 ? '${(meters / 1000).toStringAsFixed(1)} km' : '${meters.round()} m'} from the drop-off pin.'),
      children: [
        for (final option in const ['The customer asked me to deliver here', 'The map pin was wrong', 'Bad GPS signal'])
          SimpleDialogOption(onPressed: () => Navigator.pop(dialogContext, option),
            child: Padding(padding: const EdgeInsets.symmetric(vertical: 6), child: Text(option))),
        SimpleDialogOption(onPressed: () => Navigator.pop(dialogContext),
          child: const Padding(padding: EdgeInsets.symmetric(vertical: 6),
            child: Text('I am at the wrong place – go back'))),
        SimpleDialogOption(onPressed: () => Navigator.pop(dialogContext, 'Other (please specify)'),
          child: const Padding(padding: EdgeInsets.symmetric(vertical: 6), child: Text('Other (please specify)'))),
      ],
    ));
    if (reason == null) return null;
    if (reason == 'Other (please specify)') {
      if (!context.mounted) return null;
      final details = await _askOtherReason(context);
      if (details == null) return null;
      return {...check, 'reason': 'Other: $details'};
    }
    return {...check, 'reason': reason};
  } catch (_) {
    // Location must never block a real handover; record that it was unavailable.
    return <String, dynamic>{'skipped': 'location unavailable'};
  }
}

Future<String?> _askOtherReason(BuildContext context) {
  final controller = TextEditingController();
  return showDialog<String>(context: context, builder: (dialogContext) => StatefulBuilder(
    builder: (dialogContext, update) => AlertDialog(
      title: const Text('Why are you far from the pin?'),
      content: TextField(controller: controller, autofocus: true, minLines: 1, maxLines: 4, maxLength: 200,
        textCapitalization: TextCapitalization.sentences, onChanged: (_) => update(() {}),
        decoration: const InputDecoration(labelText: 'Please explain *', border: OutlineInputBorder())),
      actions: [
        TextButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Back')),
        FilledButton(onPressed: controller.text.trim().isEmpty ? null : () => Navigator.pop(dialogContext, controller.text.trim()),
          child: const Text('Continue')),
      ],
    ),
  ));
}

/// Explains what a good proof photo shows. Returns true to open the camera.
Future<bool> photoGuidance(BuildContext context, {bool returning = false}) async {
  final ok = await showDialog<bool>(context: context, builder: (dialogContext) => AlertDialog(
    title: Text(returning ? 'Photo of the returned package' : 'Photo required'),
    content: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text(returning
          ? 'Take a photo of the package being handed back to the sender.'
          : 'Take a photo of the package at handover. It is saved as proof of delivery and shown to the customer.'),
      const SizedBox(height: 12),
      const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.check_circle, color: Color(0xFF187344)),
        SizedBox(width: 8),
        Expanded(child: Text('Show the package AND the place: the gate, door, or the hand of the person receiving it.')),
      ]),
      const SizedBox(height: 8),
      const Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Icon(Icons.cancel, color: Color(0xFFB42318)),
        SizedBox(width: 8),
        Expanded(child: Text('Avoid close-ups of only the package, or photos of people\'s faces.')),
      ]),
    ]),
    actions: [
      TextButton(onPressed: () => Navigator.pop(dialogContext, false), child: const Text('Cancel')),
      FilledButton(onPressed: () => Navigator.pop(dialogContext, true), child: const Text('Take photo')),
    ],
  ));
  return ok == true;
}

/// Shown to the rider after a delivery is completed.
Future<void> showDeliveryCompleteSummary(BuildContext context, String reference) async {
  final records = await LocalRequestService.recent();
  final ledger = await FinanceLedger.load();
  final matches = records.where((x) => x['reference'] == reference).toList();
  final r = matches.isEmpty ? null : matches.first;
  final riderId = '${r?['assignedRiderId'] ?? ''}';
  if (r == null || riderId.isEmpty || !context.mounted) return;
  final rates = FinanceLedger.rates(ledger);
  final earned = (PaymentRules.fee(r) + PaymentRules.returnFee(r)) * EarningsCalculator.commissionRate(r, rates);
  final today = EarningsCalculator.rider(riderId, records, ledger, 'Today');
  final acceptance = DispatchService.acceptanceOf(riderId, records);
  await showDialog<void>(context: context, builder: (dialogContext) => AlertDialog(
    icon: const Icon(Icons.check_circle, color: Color(0xFF187344), size: 48),
    title: Text(r['outcome'] == 'returned' ? 'Package returned' : 'Delivery completed'),
    content: Column(mainAxisSize: MainAxisSize.min, children: [
      const Text('Your earnings from this delivery'),
      Text(gmd(earned), style: const TextStyle(fontSize: 32, fontWeight: FontWeight.bold)),
      Text('${(EarningsCalculator.commissionRate(r, rates) * 100).round()}% of the ${gmd(PaymentRules.fee(r) + PaymentRules.returnFee(r))} delivery charge',
        textAlign: TextAlign.center, style: Theme.of(context).textTheme.bodySmall),
      const Divider(height: 24),
      Row(children: [const Expanded(child: Text('Customer paid')), Text(gmd(PaymentRules.amountDue(r) + PaymentRules.returnFee(r)))]),
      Row(children: [const Expanded(child: Text('Today so far')), Text(gmd(today.earnings), style: const TextStyle(fontWeight: FontWeight.bold))]),
      Row(children: [const Expanded(child: Text('Deliveries today')), Text('${today.deliveries}')]),
      if (acceptance.total > 0)
        Row(children: [const Expanded(child: Text('Offers accepted')), Text('${acceptance.accepted} of ${acceptance.total}')]),
      if (today.cashToRemit > 0)
        Row(children: [const Expanded(child: Text('Cash to hand in')), Text(gmd(today.cashToRemit))]),
    ]),
    actions: [FilledButton(onPressed: () => Navigator.pop(dialogContext), child: const Text('Continue'))],
  ));
}

/// Waiting for an absent recipient, then returning the parcel.
class RecipientAbsentPanel extends StatefulWidget {
  const RecipientAbsentPanel({super.key, required this.reference, required this.onChanged});
  final String reference;
  final VoidCallback onChanged;
  @override
  State<RecipientAbsentPanel> createState() => _RecipientAbsentPanelState();
}

class _RecipientAbsentPanelState extends State<RecipientAbsentPanel> {
  Map<String, dynamic>? record;
  Timer? clock;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    LocalRequestService.changes.addListener(_load);
    _load();
    clock = Timer.periodic(const Duration(seconds: 1), (_) { if (mounted && record?['absentSince'] != null) setState(() {}); });
  }

  @override
  void dispose() {
    clock?.cancel();
    LocalRequestService.changes.removeListener(_load);
    super.dispose();
  }

  Future<void> _load() async {
    final r = await LocalRequestService.byReference(widget.reference);
    if (mounted) setState(() => record = r);
  }

  Future<void> _run(Future<void> Function() action) async {
    if (busy) return;
    setState(() => busy = true);
    final messenger = ScaffoldMessenger.of(context);
    try {
      await action();
      widget.onChanged();
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text(e is StateError ? e.message : '$e')));
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _completeReturn() async {
    if (!await photoGuidance(context, returning: true) || !mounted) return;
    final messenger = ScaffoldMessenger.of(context);
    String? photo;
    try {
      photo = await SpectrumPhotos.takePhoto('return_${widget.reference}');
    } catch (e) {
      messenger.showSnackBar(SnackBar(content: Text('Could not open the camera: $e')));
      return;
    }
    if (photo == null) {
      messenger.showSnackBar(const SnackBar(content: Text('A photo of the returned package is required.')));
      return;
    }
    final path = photo;
    await _run(() => DeliveryOutcomes.completeReturn(widget.reference, path));
    if (mounted) await showDeliveryCompleteSummary(context, widget.reference);
  }

  List<String> _phones() {
    final value = record?['recipientPhones'];
    return value is List ? value.map((e) => '$e').where((e) => e.trim().isNotEmpty).toList() : const [];
  }

  @override
  Widget build(BuildContext context) {
    final r = record;
    if (r == null || r['cancelled'] == true) return const SizedBox.shrink();
    final stage = DispatchService.stageOf(r);
    final returning = r['returnStarted'] != null;
    final since = DateTime.tryParse('${r['absentSince'] ?? ''}');
    if (r['status'] == LocalRequestService.stages.last) return const SizedBox.shrink();
    if (stage < 4) return const SizedBox.shrink(); // Only once on the way to the receiver.
    if (since == null && !returning) {
      return OutlinedButton.icon(
        icon: const Icon(Icons.person_off_outlined),
        label: const Text('Receiver not available'),
        onPressed: busy ? null : () => _run(() => DeliveryOutcomes.markRecipientAbsent(widget.reference)),
      );
    }
    final phones = _phones();
    final waitedSeconds = since == null ? 0 : DateTime.now().difference(since).inSeconds;
    final leftSeconds = (DeliveryRules.waitMinutes * 60 - waitedSeconds).clamp(0, DeliveryRules.waitMinutes * 60);
    final countdown = '${leftSeconds ~/ 60}:${(leftSeconds % 60).toString().padLeft(2, '0')}';
    return Card(
      color: const Color(0xFFFFF1B8),
      child: DefaultTextStyle.merge(
        style: const TextStyle(color: Color(0xFF5C4400)),
        child: Padding(padding: const EdgeInsets.all(16), child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(returning ? 'RETURNING TO SENDER' : 'RECEIVER NOT AVAILABLE',
            style: const TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 6),
          if (returning) ...[
            Text('Take the package back to the sender. A return charge of ${gmd((r['returnFeeGmd'] as num?) ?? 0)} '
                '(half the delivery charge) has been added for the customer.'),
            const SizedBox(height: 10),
            FilledButton.icon(onPressed: busy ? null : _completeReturn,
              icon: const Icon(Icons.assignment_return_outlined), label: const Text('Confirm package returned to sender')),
          ] else ...[
            Text(leftSeconds > 0
                ? 'Keep calling the receiver. You can return the package after $countdown.'
                : 'You have waited ${DeliveryRules.waitMinutes} minutes. If the receiver still cannot be reached, return the package.'),
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 6, children: [
              for (final p in phones) ActionChip(avatar: const Icon(Icons.call, size: 18), label: Text('Call $p'),
                onPressed: () => callNumber(context, p)),
            ]),
            const SizedBox(height: 8),
            OutlinedButton(onPressed: busy ? null : () => _run(() => DeliveryOutcomes.recipientReached(widget.reference)),
              child: const Text('Receiver answered – continue delivery')),
            const SizedBox(height: 6),
            FilledButton(
              style: FilledButton.styleFrom(backgroundColor: const Color(0xFFB42318), foregroundColor: Colors.white),
              onPressed: busy || leftSeconds > 0 ? null : () => _run(() => DeliveryOutcomes.startReturn(widget.reference)),
              child: const Text('Return package to sender'),
            ),
            const SizedBox(height: 6),
            const Text('If the receiver agrees by phone or chat, you may hand it to someone else: tap Confirm package delivered and choose "Someone else".',
              style: TextStyle(fontSize: 12)),
          ],
        ])),
      ),
    );
  }
}
