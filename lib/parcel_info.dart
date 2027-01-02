import 'i18n/material.dart';

import 'photo_capture.dart';

/// Parcel photo, weight, size and landmarks for one delivery.
class ParcelInfoCard extends StatelessWidget {
  const ParcelInfoCard({super.key, required this.record, this.showLandmarks = true});
  final Map<String, dynamic> record;
  final bool showLandmarks;

  String _text(String key) => '${record[key] ?? ''}'.trim();

  @override
  Widget build(BuildContext context) {
    final weight = record['weightKg'];
    final dimensions = _text('dimensionsCm');
    final pickupLandmarks = _text('pickupLandmarks');
    final dropLandmarks = _text('destinationLandmarks');
    final photo = _text('parcelPhotoPath');
    final details = <String>[
      if (_text('parcelCategory').isNotEmpty) _text('parcelCategory'),
      if (_text('size').isNotEmpty) _text('size'),
      if (weight is num) '${weight.toStringAsFixed(weight == weight.roundToDouble() ? 0 : 1)} kg',
      if (dimensions.isNotEmpty) '$dimensions cm',
      if (_text('fragile') == 'Yes') 'Fragile',
    ];
    final hasLandmarks = showLandmarks && (pickupLandmarks.isNotEmpty || dropLandmarks.isNotEmpty);
    if (details.isEmpty && photo.isEmpty && !hasLandmarks) return const SizedBox.shrink();
    return Card(child: Padding(padding: const EdgeInsets.all(16), child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Text('Package', style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold)),
        if (details.isNotEmpty) Text(details.join(' · ')),
        if (photo.isNotEmpty) ...[const SizedBox(height: 8), PhotoThumb(path: photo, height: 140)],
        if (hasLandmarks) ...[
          const SizedBox(height: 10),
          if (pickupLandmarks.isNotEmpty) Text('Pickup landmarks: $pickupLandmarks'),
          if (dropLandmarks.isNotEmpty) Text('Delivery landmarks: $dropLandmarks'),
        ],
      ],
    )));
  }
}
