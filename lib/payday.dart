/// Riders are paid on the last day of each month (owner, 29 Dec 2026). The Gambia is on UTC all year.
class Payday {
  static const _months = ['January', 'February', 'March', 'April', 'May', 'June', 'July', 'August', 'September',
    'October', 'November', 'December'];

  static DateTime next([DateTime? today]) {
    final t = today ?? DateTime.now().toUtc();
    return DateTime(t.year, t.month + 1, 0);
  }

  static bool get isToday => DateTime.now().toUtc().day == next().day;

  /// "31" and "December": two parts, so that the month is translated.
  static String get day => '${next().day}';
  static String get month => _months[next().month - 1];
}
