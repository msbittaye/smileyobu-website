import 'dispatch_service.dart';
import 'fare_adjustment.dart';
import 'finance_service.dart';
import 'local_request_service.dart';
import 'supabase/delivery_server.dart';
import 'trip_booking.dart';

/// Tells the customer about each stage of their delivery while the app is
/// open. (Notifications when the app is closed need push messages, which come
/// with the live Supabase version.)
class CustomerNotifications {
  static Map<String, (String, String)>? _last;
  static bool _started = false;

  static void start(void Function(String message, String reference) show) {
    if (_started) return;
    _started = true;
    LocalRequestService.changes.addListener(() => _check(show));
    _check(show);
  }

  static String _progress(Map<String, dynamic> r) =>
      '${r['status']}|${r['offerDecision']}|${r['cancelled']}|${r['outcome']}|'
      '${r['absentSince'] != null}|${r['returnStarted'] != null}|${FareAdjustment.status(r)}|${r['scheduleReminderAt'] != null}|'
      '${r['serverSearchState']}|${_undelivered(r)}';

  /// Only the steps of a parcel that could not be delivered (not "next" and "waiting").
  static String _undelivered(Map<String, dynamic> r) =>
      const ['not_available', 'returning', 'handed_back', 'returned'].contains('${r['serverPhase']}') ? '${r['serverPhase']}' : '';

  static Future<void> _check(void Function(String, String) show) async {
    // Only the signed-in customer's own deliveries.
    final records = (await LocalRequestService.recent()).where(DeliveryServer.isPersonal).toList();
    final now = {
      for (final r in records) '${r['reference']}': (_progress(r), PaymentRules.status(r)),
    };
    final previous = _last;
    _last = now;
    if (previous == null) return; // First look: nothing is "new".
    for (final r in records) {
      final reference = '${r['reference']}';
      final before = previous[reference];
      final after = now[reference]!;
      if (before == null) continue;
      String? message;
      if (before.$1 != after.$1) {
        message = stageMessage(r);
      } else if (before.$2 != after.$2 && after.$2 == PaymentRules.paid && !TripRules.isFollower(r)) {
        // A trip is paid once: the whole amount is on drop-off 1, the others would say D0.
        message = 'Payment of D${PaymentRules.amountDue(r).toStringAsFixed(0)} confirmed.';
      }
      if (message != null) show(message, reference);
    }
  }

  /// What the customer is told when their delivery moves on.
  static String? stageMessage(Map<String, dynamic> r) {
    final rider = '${r['assignedRiderName'] ?? 'Your rider'}';
    final stages = LocalRequestService.stages;
    // Only when SmileYobu cancelled it; the customer knows about their own cancellation.
    if (r['cancelled'] == true) {
      // A trip is told once, from drop-off 1.
      if (TripRules.isFollower(r)) return null;
      if ('${r['cancellationReason'] ?? ''}'.startsWith('Not paid')) return 'Your booking was cancelled because it was not paid.';
      return r['cancellationReason'] == 'Cancelled by SmileYobu' ? 'SmileYobu cancelled your delivery.' : null;
    }
    if (FareAdjustment.isAwaiting(r)) return 'Price change: your approval is needed before handover.';
    if (DispatchService.reminderPending(r)) {
      final t = DispatchService.scheduledFor(r)?.toLocal();
      final at = t == null ? 'soon' : 'at ${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}';
      return 'Reminder: your scheduled pickup is $at. Still going ahead?';
    }
    // Online bookings (pilot): the rider search runs on the server.
    if (r['dispatch'] == null && r['serverId'] != null) {
      final name = '${r['serverRiderName'] ?? ''}'.trim();
      // Several drop-offs: what concerns the whole trip is told once, from drop-off 1.
      if (TripRules.isFollower(r) &&
          const ['assigned', 'heading_to_pickup', 'collected', 'no_rider'].contains('${r['serverSearchState'] ?? ''}')) {
        return null;
      }
      final person = '${r['recipientName'] ?? 'The receiver'}';
      switch (_undelivered(r)) {
        case 'not_available':
          return '$person could not be reached.${TripRules.isTrip(r) ? ' The rider goes on to the next stop.' : ''}';
        case 'returning':
          return 'The package for $person is on its way back, free of charge. You can still ask to try again.';
        case 'handed_back':
          return 'Do you have your package for $person back? Please confirm.';
        case 'returned':
          return null; // the customer has just confirmed it
      }
      switch ('${r['serverSearchState'] ?? ''}') {
        case 'assigned':
          return '${name.isEmpty ? 'A rider' : name} accepted your delivery.';
        case 'heading_to_pickup':
          return '${name.isEmpty ? 'Your rider' : name} is on the way to the pickup.';
        case 'collected':
          return '${name.isEmpty ? 'Your rider' : name} has collected the ${TripRules.isTrip(r) ? 'packages' : 'package'}.';
        case 'on_the_way':
          return '${name.isEmpty ? 'Your rider' : name} is on the way to ${r['recipientName'] ?? 'the receiver'}.';
        case 'no_rider':
          return 'No rider is available right now. SmileYobu Dispatch will search again.';
      }
    }
    if (r['outcome'] == 'returned') return 'Your package was returned to the sender.';
    if (r['returnStarted'] != null) return 'The receiver could not be reached. $rider is returning the package to the sender.';
    if (r['absentSince'] != null) return '$rider has arrived but cannot reach the receiver, and is calling them.';
    final stage = stages.indexOf('${r['status'] ?? stages.first}');
    return switch (stage) {
      1 => '$rider accepted your delivery.',
      2 => '$rider is on the way to the pickup.',
      3 => '$rider has collected the package.',
      4 => '$rider is on the way to ${r['recipientName'] ?? 'the receiver'}.',
      5 => 'Delivered to ${r['recipientName'] ?? 'the receiver'}.',
      _ => null,
    };
  }
}
