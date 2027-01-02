import 'package:csv/csv.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:latlong2/latlong.dart';

/// A searchable settlement from the bundled CSV. Coordinates describe an
/// approximate settlement reference point, never a customer's delivery address.
class SettlementRecord {
  const SettlementRecord({
    required this.id,
    required this.name,
    required this.alternativeNames,
    required this.lga,
    required this.region,
    required this.coordinateStatus,
    required this.coordinateSource,
    required this.point,
  });

  final String id;
  final String name;
  final List<String> alternativeNames;
  final String lga;
  final String region;
  final String coordinateStatus;
  final String coordinateSource;
  final LatLng? point;

  String get label => lga.isEmpty ? name : '$name ($lga)';
  String get administrativeLabel {
    final area = lga.trim().toLowerCase() == 'kanifing' ? 'Kanifing Municipality'
        : region.trim().isNotEmpty ? region.trim() : lga.trim();
    return area.isEmpty ? name : '$name ($area)';
  }
  bool get hasCoordinates => point != null;
}

class SettlementService {
  static Future<List<SettlementRecord>>? _recordsFuture;

  /// Loads once per app run. Replace the CSV and rebuild to update the catalogue.
  static Future<List<SettlementRecord>> all() =>
      _recordsFuture ??= rootBundle.loadString('assets/data/settlements.csv')
          .then(parseCsv).catchError((Object error) {
        _recordsFuture = null; // Permit retry after a failed asset load.
        throw FormatException('Unable to load the settlement database: $error');
      });

  /// Public parser also allows testing CSV data without loading Flutter assets.
  static List<SettlementRecord> parseCsv(String source) {
    final rows = const CsvToListConverter(shouldParseNumbers: false, eol: '\n')
        .convert(source.replaceFirst('\uFEFF', '').replaceAll('\r\n', '\n'));
    if (rows.isEmpty) throw const FormatException('Settlement CSV is empty.');
    final header = rows.first.map((e) => e.toString().trim()).toList();
    const required = [
      'settlement_id', 'settlement_name', 'alternative_names', 'lga', 'region',
      'latitude', 'longitude', 'coordinate_status', 'coordinate_source', 'is_active',
    ];
    for (final name in required) {
      if (!header.contains(name)) throw FormatException('Missing CSV column: $name');
    }
    String cell(List<dynamic> row, String column) {
      final index = header.indexOf(column);
      return index < row.length ? row[index].toString().trim() : '';
    }
    final results = <SettlementRecord>[];
    final ids = <String>{};
    for (var i = 1; i < rows.length; i++) {
      final row = rows[i];
      if (row.every((value) => value.toString().trim().isEmpty)) continue;
      if (cell(row, 'is_active').toLowerCase() == 'false') continue;
      final id = cell(row, 'settlement_id');
      final name = cell(row, 'settlement_name');
      if (id.isEmpty || name.isEmpty || !ids.add(id)) {
        throw FormatException('Invalid or duplicate settlement ID/name on CSV row ${i + 1}.');
      }
      final latitude = cell(row, 'latitude');
      final longitude = cell(row, 'longitude');
      if (latitude.isEmpty != longitude.isEmpty) {
        throw FormatException('Both coordinates are required on CSV row ${i + 1}.');
      }
      LatLng? point;
      if (latitude.isNotEmpty) {
        final lat = double.tryParse(latitude);
        final lon = double.tryParse(longitude);
        if (lat == null || lon == null || !lat.isFinite || !lon.isFinite ||
            lat < -90 || lat > 90 || lon < -180 || lon > 180) {
          throw FormatException('Invalid coordinates on CSV row ${i + 1}.');
        }
        point = LatLng(lat, lon);
      }
      results.add(SettlementRecord(
        id: id, name: name,
        alternativeNames: cell(row, 'alternative_names')
            .split(';').map((e) => e.trim()).where((e) => e.isNotEmpty).toList(),
        lga: cell(row, 'lga'), region: cell(row, 'region'),
        coordinateStatus: cell(row, 'coordinate_status'),
        coordinateSource: cell(row, 'coordinate_source'), point: point,
      ));
    }
    return List.unmodifiable(results);
  }

  /// Name of the town or quarter next to this point ("Tallinding"), or null when none is near.
  static Future<String?> near(LatLng p) async {
    try {
      SettlementRecord? best;
      var metres = 1500.0;
      for (final r in await all()) {
        if (r.point == null) continue;
        final m = const Distance().as(LengthUnit.Meter, p, r.point!);
        if (m < metres) { metres = m; best = r; }
      }
      return best?.name;
    } catch (_) {
      return null;
    }
  }

  static String _normalise(String value) =>
      value.toLowerCase().trim().replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
          .replaceAll(RegExp(r'\s+'), ' ').trim();

  /// Search primary names, aliases, and administrative areas.
  static Future<List<SettlementRecord>> search(String query) async {
    final records = await all();
    final term = _normalise(query);
    if (term.isEmpty) return records;
    return records.where((record) => [
      record.name, ...record.alternativeNames, record.lga, record.region,
    ].any((value) => _normalise(value).contains(term))).toList();
  }

  /// Existing v0.8/v0.9 call signature retained for compatibility.
  /// Never substitutes an unrelated town when the CSV lacks coordinates.
  static Future<LatLng> approximateCentre(String settlement) async {
    final term = _normalise(settlement);
    if (term.isEmpty) throw const FormatException('Select a settlement first.');
    final records = await all();
    final matches = records.where((record) => [record.name, ...record.alternativeNames]
        .any((name) => _normalise(name) == term)).toList();
    if (matches.isEmpty) {
      throw const FormatException('Settlement is not in the offline list. Specify the location and select a map pin.');
    }
    if (matches.length != 1) {
      throw const FormatException('More than one settlement matches this name. Select the correct LGA or refine on the map.');
    }
    final record = matches.single;
    if (record.point == null) {
      throw FormatException('${record.name} has no verified reference coordinates yet. Select its location on the map.');
    }
    return record.point!;
  }
}
