import 'finance_service.dart';
import 'local_request_service.dart';
import 'pricing.dart';

/// Final price when the real drop-off differs from the booked one.
///
/// Agreed rules:
/// * Within ${Pricing.toleranceKm} km of the booked road distance: no change.
/// * Further: the customer must approve the new price in the app before the
///   handover, then pay any balance. If they decline, the rider delivers to
///   the booked location at the booked price.
/// * Closer: the lower price applies automatically; anything already paid
///   above it is recorded as a refund due (handled by Dispatch).
class FareAdjustment {
  static const awaitingCustomer = 'awaiting_customer';
  static const approved = 'approved';
  static const declined = 'declined';
  static const applied = 'applied';

  static Map<String, dynamic>? of(Map<String, dynamic> r) =>
      r['fareAdjustment'] is Map ? Map<String, dynamic>.from(r['fareAdjustment'] as Map) : null;
  static String status(Map<String, dynamic> r) => '${of(r)?['status'] ?? ''}';
  static bool isAwaiting(Map<String, dynamic> r) => status(r) == awaitingCustomer;

  /// The price originally booked (before any adjustment).
  static double bookedFee(Map<String, dynamic> r) =>
      (r['quotedGmd'] as num?)?.toDouble() ?? PaymentRules.fee(r);

  /// Returns the proposed adjustment, or null when the price stays the same.
  static Map<String, dynamic>? evaluate({required double bookedKm, required double actualKm, required double bookedFee}) {
    if (Pricing.adjustment(bookedKm, actualKm) == 0) return null;
    final finalFee = Pricing.fare(actualKm);
    if (finalFee == bookedFee) return null;
    return <String, dynamic>{
      'bookedKm': (bookedKm * 10).round() / 10,
      'actualKm': (actualKm * 10).round() / 10,
      'bookedFee': bookedFee,
      'finalFee': finalFee,
      'status': finalFee > bookedFee ? awaitingCustomer : applied,
      'at': DateTime.now().toIso8601String(),
    };
  }

  static void _history(Map<String, dynamic> r, String text) {
    final events = (r['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
    r['statusHistory'] = [...events, '${DateTime.now().toIso8601String()} | $text'];
  }

  static Map<String, dynamic> _find(List<Map<String, dynamic>> records, String reference) {
    final index = records.indexWhere((r) => r['reference'] == reference);
    if (index < 0) throw StateError('Delivery not found on this device');
    return records[index];
  }

  /// Changes the delivery charge and settles what was already paid.
  static void _apply(Map<String, dynamic> r, double finalFee) {
    r['quotedGmd'] ??= PaymentRules.fee(r);
    final payment = PaymentRules.payment(r);
    final paidBefore = PaymentRules.isPaid(r) ? ((payment?['amountGmd'] as num?)?.toDouble() ?? PaymentRules.amountDue(r)) : 0.0;
    r['estimatedGmd'] = finalFee;
    final newDue = PaymentRules.amountDue(r);
    if (payment != null && paidBefore > 0) {
      if (newDue > paidBefore) {
        // A balance is now due before handover.
        r['payment'] = <String, dynamic>{...payment, 'status': PaymentRules.awaiting, 'previouslyPaidGmd': paidBefore};
      } else if (newDue < paidBefore) {
        r['refundDueGmd'] = paidBefore - newDue;
        r['payment'] = <String, dynamic>{...payment, 'amountGmd': newDue};
      }
    }
  }

  /// Saves a proposed adjustment. A lower price is applied immediately.
  static Future<void> propose(String reference, Map<String, dynamic> adjustment) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        r['fareAdjustment'] = adjustment;
        final booked = (adjustment['bookedFee'] as num).toDouble();
        final finalFee = (adjustment['finalFee'] as num).toDouble();
        if (adjustment['status'] == applied) {
          _apply(r, finalFee);
          _history(r, 'Drop-off closer than booked: price lowered from D${booked.toStringAsFixed(0)} to D${finalFee.toStringAsFixed(0)}');
        } else {
          _history(r, 'Drop-off further than booked: new price D${finalFee.toStringAsFixed(0)} '
              '(booked D${booked.toStringAsFixed(0)}) sent to the customer for approval');
        }
      });

  /// The customer approves or declines a higher price.
  static Future<void> decide(String reference, {required bool approve}) =>
      LocalRequestService.transact<void>((records) {
        final r = _find(records, reference);
        final adjustment = of(r);
        if (adjustment == null || adjustment['status'] != awaitingCustomer) {
          throw StateError('There is no price change waiting for your answer.');
        }
        final finalFee = (adjustment['finalFee'] as num).toDouble();
        if (approve) {
          _apply(r, finalFee);
          r['fareAdjustment'] = {...adjustment, 'status': approved, 'decidedAt': DateTime.now().toIso8601String()};
          _history(r, 'Customer approved the new price D${finalFee.toStringAsFixed(0)}');
        } else {
          r['fareAdjustment'] = {...adjustment, 'status': declined, 'decidedAt': DateTime.now().toIso8601String()};
          _history(r, 'Customer declined the new price; the package goes to the booked location at the booked price');
        }
      });
}
