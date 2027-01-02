/// Financial display calculations only. Final balances must be computed from
/// server-verified payments, refunds, commissions and cash remittances.
class RiderFinancePolicy {
  /// Trial split of each delivery charge: rider 30%, fuel 10%,
  /// maintenance 10%, business 50%.
  static const double trialRiderCommissionRate = 0.30;
  static const double trialFuelReserveRate = 0.10;
  static const double trialMaintenanceReserveRate = 0.10;

  static double commission(double deliveryFee, {double rate = trialRiderCommissionRate}) {
    if (deliveryFee < 0 || rate < 0 || rate > 1) {
      throw ArgumentError('Invalid fee or commission rate');
    }
    return (deliveryFee * rate * 100).round() / 100;
  }

  static double riderEarnings(double deliveryFee, {double rate = trialRiderCommissionRate}) =>
      commission(deliveryFee, rate: rate);

  static double cashToRemit(double confirmedCashCollected, double remitted) {
    if (confirmedCashCollected < 0 || remitted < 0) {
      throw ArgumentError('Cash values cannot be negative');
    }
    return confirmedCashCollected - remitted;
  }
}
