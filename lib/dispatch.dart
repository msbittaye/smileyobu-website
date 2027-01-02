enum OfferStatus { pending, accepted, rejected, expired }
enum DeliveryStatus { searching, assigned, dispatchReview }

class AssignmentOffer {
  final String riderId;
  OfferStatus status = OfferStatus.pending;
  String? reason;
  AssignmentOffer(this.riderId);
}

class DispatchQueue {
  final List<AssignmentOffer> offers;
  int currentIndex = 0;
  DeliveryStatus status = DeliveryStatus.searching;
  String? assignedRiderId;
  DispatchQueue(List<String> riderIds)
      : offers = riderIds.map(AssignmentOffer.new).toList() {
    if (offers.isEmpty) status = DeliveryStatus.dispatchReview;
  }

  AssignmentOffer? get current =>
      status == DeliveryStatus.searching && currentIndex < offers.length
          ? offers[currentIndex] : null;

  void reject(String riderId, String reason) {
    final offer = current;
    if (offer == null || offer.riderId != riderId) {
      throw StateError('Offer not current');
    }
    offer.status = OfferStatus.rejected;
    offer.reason = reason;
    _advance();
  }

  void expire(String riderId) {
    final offer = current;
    if (offer == null || offer.riderId != riderId) {
      throw StateError('Offer not current');
    }
    offer.status = OfferStatus.expired;
    _advance();
  }

  void accept(String riderId) {
    final offer = current;
    if (offer == null || offer.riderId != riderId) {
      throw StateError('Offer not current');
    }
    offer.status = OfferStatus.accepted;
    assignedRiderId = riderId;
    status = DeliveryStatus.assigned;
  }

  void _advance() {
    currentIndex++;
    if (currentIndex >= offers.length) status = DeliveryStatus.dispatchReview;
  }
}
