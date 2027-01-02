import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'local_request_service.dart';
import 'rider_finance_policy.dart';

/// Configurable trial split of each delivery charge. SmileYobu owns the
/// motorcycles, so fuel and maintenance are business budget provisions, not
/// money paid to the rider. The business share is whatever remains.
class FinanceRates {
  const FinanceRates({required this.riderCommission, required this.fuelProvision,
    this.maintenanceProvision = RiderFinancePolicy.trialMaintenanceReserveRate});
  final double riderCommission;
  final double fuelProvision;
  final double maintenanceProvision;
  double get businessShare => 1 - riderCommission - fuelProvision - maintenanceProvision;

  /// Rider 30% · fuel 10% · maintenance 10% · business 50%.
  static const trial = FinanceRates(
    riderCommission: RiderFinancePolicy.trialRiderCommissionRate,
    fuelProvision: RiderFinancePolicy.trialFuelReserveRate,
    maintenanceProvision: RiderFinancePolicy.trialMaintenanceReserveRate,
  );

  static bool valid(double commission, double fuel, [double maintenance = 0]) =>
      commission.isFinite && fuel.isFinite && maintenance.isFinite &&
      commission >= 0 && fuel >= 0 && maintenance >= 0 && commission + fuel + maintenance <= 1;

  Map<String, dynamic> toJson() => {
    'riderCommission': riderCommission, 'fuelProvision': fuelProvision, 'maintenanceProvision': maintenanceProvision};

  static FinanceRates fromJson(Object? json) {
    if (json is! Map) return trial;
    final commission = (json['riderCommission'] as num?)?.toDouble();
    final fuel = (json['fuelProvision'] as num?)?.toDouble();
    final maintenance = (json['maintenanceProvision'] as num?)?.toDouble();
    // Rates saved before maintenance existed are replaced by the new trial split.
    if (commission == null || fuel == null || maintenance == null || !valid(commission, fuel, maintenance)) return trial;
    return FinanceRates(riderCommission: commission, fuelProvision: fuel, maintenanceProvision: maintenance);
  }
}

/// Reading payment information from a saved delivery record.
class PaymentRules {
  static const awaiting = 'awaiting';
  static const pendingVerification = 'pending_verification';
  static const paid = 'paid';

  static Map<String, dynamic>? payment(Map<String, dynamic> r) =>
      r['payment'] is Map ? Map<String, dynamic>.from(r['payment'] as Map) : null;
  static bool tracked(Map<String, dynamic> r) => payment(r) != null;
  static double fee(Map<String, dynamic> r) => (r['estimatedGmd'] as num?)?.toDouble() ?? 0;
  /// Half the delivery charge, added when a parcel has to be returned.
  static double returnFee(Map<String, dynamic> r) => (r['returnFeeGmd'] as num?)?.toDouble() ?? 0;
  static double amountDue(Map<String, dynamic> r) => fee(r);
  static String method(Map<String, dynamic> r) => '${r['paymentMethodPreference'] ?? ''}';
  /// "Pay after delivery" was the earlier name of "Pay at delivery".
  static String timing(Map<String, dynamic> r) {
    final value = '${r['paymentTimingPreference'] ?? ''}';
    return value == 'Pay after delivery' ? 'Pay at delivery' : value;
  }
  /// How a timing is shown: "Pay at delivery" is stored, "Pay at drop-off" is shown.
  static String label(String timing) =>
      timing == 'Pay at delivery' || timing == 'Pay after delivery' ? 'Pay at drop-off' : timing;
  static String timingLabel(Map<String, dynamic> r) => label(timing(r));
  static bool isCash(Map<String, dynamic> r) => method(r) == 'Cash';
  static String status(Map<String, dynamic> r) => '${payment(r)?['status'] ?? ''}';
  static bool isPaid(Map<String, dynamic> r) => status(r) == paid;

  /// Paid before a price increase (the rest is now due).
  static double previouslyPaid(Map<String, dynamic> r) =>
      (payment(r)?['previouslyPaidGmd'] as num?)?.toDouble() ?? 0;

  /// What is still to be paid.
  static double balanceDue(Map<String, dynamic> r) =>
      !tracked(r) || isPaid(r) ? 0 : (amountDue(r) - previouslyPaid(r)).clamp(0, double.infinity).toDouble();

  /// Cash the rider must physically collect (zero for electronic or paid).
  static double amountToCollect(Map<String, dynamic> r) => isCash(r) ? balanceDue(r) : 0;

  static String statusLabel(Map<String, dynamic> r) {
    if (!tracked(r)) return 'Not tracked (older preview)';
    switch (status(r)) {
      case paid:
        return isCash(r) ? 'Paid in cash' : 'Paid';
      case pendingVerification:
        return 'Awaiting payment confirmation';
      default:
        return isCash(r) ? 'Cash to collect' : 'Awaiting payment';
    }
  }


  /// Why the rider may not move to [nextStage] yet, or null when allowed.
  /// Stage 3 = parcel collected, stage 5 = parcel delivered.
  static String? blockingReason(Map<String, dynamic> r, int nextStage) {
    if (!tracked(r) || isPaid(r)) return null;
    final amount = 'D${balanceDue(r).toStringAsFixed(0)}';
    final t = timing(r);
    if (nextStage == 3 && (t == 'Pay now' || t == 'Pay at pickup')) {
      return isCash(r)
          ? 'Payment is due at pickup. Collect $amount in cash from the sender and confirm it in the Payment section before confirming collection.'
          : 'The ${method(r)} payment has not been confirmed yet. Do not collect the package until the payment shows as Paid.';
    }
    if (nextStage == 5) {
      return isCash(r)
          ? 'Collect $amount in cash and confirm it in the Payment section before handing over the package.'
          : 'The ${method(r)} payment has not been confirmed yet. Do not hand over the package until the payment shows as Paid.';
    }
    return null;
  }
}

/// Changes to payment state. Riders can confirm cash only (with the
/// customer's code); electronic payments are confirmed by the provider, which
/// SmileYobu Dispatch simulates in this preview.
class PaymentActions {
  static String newPaymentCode([math.Random? random]) =>
      (1000 + (random ?? math.Random.secure()).nextInt(9000)).toString();

  static Map<String, dynamic> _find(List<Map<String, dynamic>> records, String reference) {
    final index = records.indexWhere((r) => r['reference'] == reference);
    if (index < 0) throw StateError('Delivery not found on this device');
    return records[index];
  }

  static void _history(Map<String, dynamic> r, String text) {
    final events = (r['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    r['statusHistory'] = [...events, '${DateTime.now().toIso8601String()} | $text'];
  }

  static void _markPaid(Map<String, dynamic> r, String confirmedBy, {String? collectedBy, String? note}) {
    final amount = PaymentRules.amountDue(r);
    r['payment'] = <String, dynamic>{
      ...?PaymentRules.payment(r),
      'status': PaymentRules.paid,
      'confirmedBy': confirmedBy,
      'confirmedAt': DateTime.now().toIso8601String(),
      'amountGmd': amount,
      // Cash actually handed to the rider (only the balance, after a price increase).
      if (collectedBy != null) 'cashGmd': amount - PaymentRules.previouslyPaid(r),
      if (collectedBy != null) 'collectedBy': collectedBy,
      if (note != null) 'exceptionNote': note,
    };
  }

  /// The rider confirms the cash was received. No customer code is needed;
  /// the customer is shown the confirmation and can report a problem.
  static Future<void> confirmCash(String reference, String riderId) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        if (r['assignedRiderId'] != riderId) throw StateError('Only the assigned rider can confirm this cash payment.');
        if (!PaymentRules.tracked(r) || !PaymentRules.isCash(r)) throw StateError('This delivery is not a cash payment.');
        if (PaymentRules.isPaid(r)) throw StateError('This payment has already been confirmed.');
        _markPaid(r, 'rider_cash_with_customer_code', collectedBy: riderId);
        _history(r, 'Cash D${PaymentRules.amountDue(r).toStringAsFixed(0)} received by ${r['assignedRiderName'] ?? 'rider'} ');
      });

  /// Dispatch exception when the customer cannot provide the code.
  static Future<void> confirmCashByDispatch(String reference, String note) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        if (note.trim().isEmpty) throw ArgumentError('Explain why Dispatch is confirming this cash payment.');
        if (!PaymentRules.tracked(r) || !PaymentRules.isCash(r)) throw StateError('This delivery is not a cash payment.');
        if (PaymentRules.isPaid(r)) throw StateError('This payment has already been confirmed.');
        final rider = r['assignedRiderId'];
        if (rider == null) throw StateError('No rider is assigned, so no one could have collected the cash.');
        _markPaid(r, 'dispatch_exception', collectedBy: '$rider', note: note.trim());
        _history(r, 'Cash receipt confirmed by Dispatch exception: ${note.trim()}');
      });

  /// Customer says they have paid by mobile money or card.
  static Future<void> customerReportsElectronicPayment(String reference) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        if (!PaymentRules.tracked(r) || PaymentRules.isCash(r)) throw StateError('This delivery is paid in cash.');
        if (PaymentRules.status(r) != PaymentRules.awaiting) throw StateError('This payment is already being processed.');
        r['payment'] = <String, dynamic>{
          ...?PaymentRules.payment(r),
          'status': PaymentRules.pendingVerification,
          'submittedAt': DateTime.now().toIso8601String(),
        };
        _history(r, 'Customer submitted ${PaymentRules.method(r)} payment; awaiting provider confirmation');
      });

  /// Simulates the payment provider (Wave, APS, card processor) confirming.
  static Future<void> confirmElectronicByProvider(String reference) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        if (!PaymentRules.tracked(r) || PaymentRules.isCash(r)) throw StateError('Cash payments are confirmed by the rider.');
        if (PaymentRules.isPaid(r)) throw StateError('This payment has already been confirmed.');
        _markPaid(r, 'provider_simulation');
        _history(r, '${PaymentRules.method(r)} payment confirmed (provider simulation)');
      });

  static const methods = ['Cash', 'Mobile Money', 'Bank Card'];
  static const timings = ['Pay now', 'Pay at pickup', 'Pay at delivery'];

  /// Why [method]/[timing] cannot be chosen for [r] right now, or null.
  static String? changeProblem(Map<String, dynamic> r, String method, String timing) {
    if (!PaymentRules.tracked(r)) return 'Payment changes are not available for this older preview.';
    if (r['cancelled'] == true) return 'This delivery was cancelled.';
    if (r['status'] == LocalRequestService.stages.last) return 'This delivery is already completed.';
    if (PaymentRules.status(r) != PaymentRules.awaiting) {
      return PaymentRules.isPaid(r)
          ? 'This delivery is already paid, so the payment cannot be changed.'
          : 'A payment is already being confirmed, so the payment cannot be changed.';
    }
    if (!methods.contains(method) || !timings.contains(timing)) return 'Choose a payment method and when to pay.';
    if (method == 'Cash' && timing == 'Pay now') return 'Cash is paid to the rider. Choose Pay at pickup or Pay at drop-off.';
    final stage = LocalRequestService.stages.indexOf('${r['status'] ?? LocalRequestService.stages.first}');
    if (stage >= 3 && timing == 'Pay at pickup') return 'The package has already been collected. Choose Pay now or Pay at drop-off.';
    if (method == PaymentRules.method(r) && timing == PaymentRules.timing(r)) return 'Nothing has changed.';
    return null;
  }

  /// Customer changes how or when they pay, allowed while nothing is paid.
  static Future<void> changePaymentChoice(String reference, String method, String timing) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        final problem = changeProblem(r, method, timing);
        if (problem != null) throw StateError(problem);
        final before = '${PaymentRules.method(r)} (${PaymentRules.timing(r)})';
        r['paymentMethodPreference'] = method;
        r['paymentTimingPreference'] = timing;
        _history(r, 'Customer changed payment from $before to $method ($timing)');
      });

  /// Customer says the payment shown is wrong (e.g. "Paid in cash" but they did not pay).
  static Future<void> reportPaymentProblem(String reference, String details) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        if (details.trim().isEmpty) throw ArgumentError('Please describe the problem.');
        r['paymentProblem'] = <String, dynamic>{'details': details.trim(), 'at': DateTime.now().toIso8601String()};
        _history(r, 'Customer reported a payment problem: ${details.trim()}');
      });

}

/// Device-only business ledger: cash remittances, rider payouts, fuel
/// purchases and the configurable rates.
class FinanceLedger {
  static const storageKey = 'spectrum_finance_ledger_v1';
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);

  static Future<Map<String, dynamic>> load() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    if (raw == null) return <String, dynamic>{};
    try {
      return Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return <String, dynamic>{};
    }
  }

  static Future<void> _update(void Function(Map<String, dynamic> ledger) action) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(storageKey);
    final ledger = raw == null ? <String, dynamic>{} : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    action(ledger);
    if (!await prefs.setString(storageKey, jsonEncode(ledger))) throw StateError('Could not save the ledger');
    changes.value++;
  }

  static List<Map<String, dynamic>> entries(Map<String, dynamic> ledger, String kind) =>
      ((ledger[kind] as List?) ?? const []).map((e) => Map<String, dynamic>.from(e as Map)).toList();

  static FinanceRates rates(Map<String, dynamic> ledger) => FinanceRates.fromJson(ledger['rates']);
  static Future<FinanceRates> currentRates() async => rates(await load());

  static Future<void> saveRates(FinanceRates value) {
    if (!FinanceRates.valid(value.riderCommission, value.fuelProvision, value.maintenanceProvision)) {
      throw ArgumentError('Rider commission, fuel and maintenance together cannot exceed 100%.');
    }
    return _update((ledger) { ledger['rates'] = value.toJson(); });
  }

  static void _checkAmount(double amount) {
    if (!amount.isFinite || amount <= 0) throw ArgumentError('Enter an amount greater than zero.');
  }

  static void _add(Map<String, dynamic> ledger, String kind, Map<String, dynamic> entry) {
    final list = ((ledger[kind] as List?) ?? <dynamic>[]).toList();
    list.add(entry);
    ledger[kind] = list;
  }

  /// Rider hands collected cash to the business.
  static Future<void> recordRemittance(String riderId, double amount, String note) {
    _checkAmount(amount);
    return _update((ledger) => _add(ledger, 'remittances', <String, dynamic>{
      'riderId': riderId, 'amount': amount, 'note': note.trim(), 'at': DateTime.now().toIso8601String()}));
  }

  /// Business pays the rider's earned commission.
  static Future<void> recordPayout(String riderId, double amount, String note) {
    _checkAmount(amount);
    return _update((ledger) => _add(ledger, 'payouts', <String, dynamic>{
      'riderId': riderId, 'amount': amount, 'note': note.trim(), 'at': DateTime.now().toIso8601String()}));
  }

  /// Fuel bought by the business for one of its motorcycles.
  static Future<void> recordFuel({required String motorcycle, required double litres,
      required double cost, double? odometerKm, String note = ''}) {
    _checkAmount(cost);
    if (!litres.isFinite || litres <= 0) throw ArgumentError('Enter the litres purchased.');
    if (odometerKm != null && (!odometerKm.isFinite || odometerKm < 0)) throw ArgumentError('Invalid odometer reading.');
    return _update((ledger) => _add(ledger, 'fuel', <String, dynamic>{
      'motorcycle': motorcycle, 'litres': litres, 'cost': cost, 'odometerKm': odometerKm,
      'note': note.trim(), 'at': DateTime.now().toIso8601String()}));
  }
}

class FinancePeriod {
  static const options = <String>['Today', 'Past 7 days', 'This month', 'All'];
  static bool contains(String period, DateTime? value, [DateTime? now]) {
    if (period == 'All') return true;
    if (value == null) return false;
    final current = now ?? DateTime.now();
    final today = DateTime(current.year, current.month, current.day);
    final local = value.toLocal();
    final from = switch (period) {
      'Past 7 days' => today.subtract(const Duration(days: 6)),
      'This month' => DateTime(current.year, current.month),
      _ => today,
    };
    return !local.isBefore(from);
  }
}

class RiderEarningLine {
  const RiderEarningLine({required this.reference, required this.completedAt,
    required this.fee, required this.commission, required this.route});
  final String reference;
  final DateTime? completedAt;
  final double fee, commission;
  final String route;
  double get total => commission;
}

class RiderSummary {
  const RiderSummary({required this.lines, required this.cashCollectedAllTime,
    required this.remittedAllTime, required this.earnedAllTime, required this.paidOutAllTime});
  /// Completed deliveries in the selected period.
  final List<RiderEarningLine> lines;
  final double cashCollectedAllTime, remittedAllTime, earnedAllTime, paidOutAllTime;
  int get deliveries => lines.length;
  double get commission => lines.fold(0.0, (sum, l) => sum + l.commission);
  double get earnings => commission;
  /// Cash the rider still holds for SmileYobu (all of it must be handed in).
  double get cashToRemit => math.max(0.0, cashCollectedAllTime - remittedAllTime);
  /// Earnings the business still owes the rider.
  double get payoutPending => math.max(0.0, earnedAllTime - paidOutAllTime);
}

class BusinessSummary {
  const BusinessSummary({required this.deliveries, required this.km, required this.revenue,
    required this.riderCommission, required this.fuelProvision, required this.maintenanceProvision,
    required this.fuelSpend, required this.fuelLitres, required this.cashOutstanding});
  final int deliveries;
  final double km, revenue, riderCommission, fuelProvision, maintenanceProvision, fuelSpend, fuelLitres, cashOutstanding;
  double get businessShare => revenue - riderCommission - fuelProvision - maintenanceProvision;
  double get fuelCostPerKm => km <= 0 ? 0 : fuelSpend / km;
}

class EarningsCalculator {
  static double _round(double v) => (v * 100).round() / 100;

  static double commissionRate(Map<String, dynamic> r, FinanceRates rates) =>
      (r['commissionRate'] as num?)?.toDouble() ?? rates.riderCommission;

  static bool _delivered(Map<String, dynamic> r) => r['status'] == LocalRequestService.stages.last;

  static List<RiderEarningLine> allLines(String riderId, List<Map<String, dynamic>> records, FinanceRates rates) {
    final lines = <RiderEarningLine>[];
    for (final r in records) {
      if (r['assignedRiderId'] != riderId || !_delivered(r)) continue;
      final fee = PaymentRules.fee(r) + PaymentRules.returnFee(r);
      lines.add(RiderEarningLine(
        reference: '${r['reference']}',
        completedAt: DateTime.tryParse('${r['completedAt'] ?? ''}'),
        fee: fee,
        commission: _round(fee * commissionRate(r, rates)),
        route: '${r['pickup'] ?? ''} → ${r['destination'] ?? ''}',
      ));
    }
    lines.sort((a, b) => (b.completedAt ?? DateTime(2000)).compareTo(a.completedAt ?? DateTime(2000)));
    return lines;
  }

  static double cashCollected(String riderId, List<Map<String, dynamic>> records) {
    var total = 0.0;
    for (final r in records) {
      final p = PaymentRules.payment(r);
      if (p == null || p['status'] != PaymentRules.paid || p['collectedBy'] != riderId) continue;
      total += ((p['cashGmd'] ?? p['amountGmd']) as num?)?.toDouble() ?? 0;
    }
    return total;
  }

  static double _ledgerTotal(Map<String, dynamic> ledger, String kind, String riderId) =>
      FinanceLedger.entries(ledger, kind)
          .where((e) => e['riderId'] == riderId)
          .fold(0.0, (sum, e) => sum + ((e['amount'] as num?)?.toDouble() ?? 0));

  static RiderSummary rider(String riderId, List<Map<String, dynamic>> records,
      Map<String, dynamic> ledger, String period) {
    final rates = FinanceLedger.rates(ledger);
    final all = allLines(riderId, records, rates);
    return RiderSummary(
      lines: all.where((l) => FinancePeriod.contains(period, l.completedAt)).toList(),
      cashCollectedAllTime: cashCollected(riderId, records),
      remittedAllTime: _ledgerTotal(ledger, 'remittances', riderId),
      earnedAllTime: all.fold(0.0, (sum, l) => sum + l.total),
      paidOutAllTime: _ledgerTotal(ledger, 'payouts', riderId),
    );
  }

  static BusinessSummary business(List<Map<String, dynamic>> records, Map<String, dynamic> ledger,
      String period, Iterable<String> riderIds) {
    final rates = FinanceLedger.rates(ledger);
    var count = 0;
    var km = 0.0, revenue = 0.0, commission = 0.0;
    for (final r in records) {
      if (!_delivered(r)) continue;
      if (!FinancePeriod.contains(period, DateTime.tryParse('${r['completedAt'] ?? ''}'))) continue;
      final fee = PaymentRules.fee(r) + PaymentRules.returnFee(r);
      count++;
      km += (r['estimatedKm'] as num?)?.toDouble() ?? 0;
      revenue += fee;
      commission += _round(fee * commissionRate(r, rates));
    }
    var fuelSpend = 0.0, litres = 0.0;
    for (final f in FinanceLedger.entries(ledger, 'fuel')) {
      if (!FinancePeriod.contains(period, DateTime.tryParse('${f['at'] ?? ''}'))) continue;
      fuelSpend += (f['cost'] as num?)?.toDouble() ?? 0;
      litres += (f['litres'] as num?)?.toDouble() ?? 0;
    }
    var outstanding = 0.0;
    for (final id in riderIds) {
      outstanding += math.max(0.0, cashCollected(id, records) - _ledgerTotal(ledger, 'remittances', id));
    }
    return BusinessSummary(deliveries: count, km: km, revenue: revenue, riderCommission: commission,
      fuelProvision: _round(revenue * rates.fuelProvision),
      maintenanceProvision: _round(revenue * rates.maintenanceProvision), fuelSpend: fuelSpend,
      fuelLitres: litres, cashOutstanding: outstanding);
  }
}
