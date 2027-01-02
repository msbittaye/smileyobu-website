/// Dispatch decisions are advisory on-device. The server must re-check and
/// atomically enforce all eligibility, payment, and offer constraints.
class RiderRouteCandidate {
  const RiderRouteCandidate({required this.riderId, required this.pickupEtaMinutes,
    required this.activeOrders, required this.maxExistingOrderDelayMinutes,
    required this.forwardOnly, required this.capacityAvailable,
    required this.locationFresh});
  final String riderId;
  final double pickupEtaMinutes;
  final int activeOrders;
  final double maxExistingOrderDelayMinutes;
  final bool forwardOnly;
  final bool capacityAvailable;
  final bool locationFresh;
}

class SpectrumDispatchPolicy {
  static const int offerSeconds = 120;
  static const int maxActiveOrders = 3;
  static const double maxAdditionalDelayMinutes = 10;
  static const double preferredPickupEtaMinutes = 30;

  static bool eligible(RiderRouteCandidate r) =>
      r.locationFresh && r.capacityAvailable && r.forwardOnly &&
      r.activeOrders >= 0 && r.activeOrders < maxActiveOrders &&
      r.pickupEtaMinutes >= 0 &&
      r.pickupEtaMinutes <= preferredPickupEtaMinutes &&
      r.maxExistingOrderDelayMinutes >= 0 &&
      r.maxExistingOrderDelayMinutes <= maxAdditionalDelayMinutes;

  static List<RiderRouteCandidate> rank(Iterable<RiderRouteCandidate> riders) {
    final result = riders.where(eligible).toList();
    result.sort((a, b) {
      final eta = a.pickupEtaMinutes.compareTo(b.pickupEtaMinutes);
      return eta != 0 ? eta : a.activeOrders.compareTo(b.activeOrders);
    });
    return result;
  }
}
