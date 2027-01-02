class LocationValidators {
  // Structural validation for standard full (8+2/3) and short (4/6+2/3) Plus Codes.
  // PlusCodeDecoder.decode finds the position, also of a short code (always in The Gambia).
  static final RegExp _fullPlusCode = RegExp(
    r'^[23456789CFGHJMPQRVWX]{8}\+[23456789CFGHJMPQRVWX]{2,3}$',
  );
  static final RegExp _shortPlusCode = RegExp(
    r'^(?:[23456789CFGHJMPQRVWX]{4}|[23456789CFGHJMPQRVWX]{6})\+[23456789CFGHJMPQRVWX]{2,3}$',
  );
  /// The code alone, also from "98GW+HWM Banjulinding, The Gambia" as Google Maps copies it. Null = no Plus Code.
  static String? plusCodeOf(String value) {
    final text = value.trim().toUpperCase().replaceAll(RegExp(r'\s*\+\s*'), '+');
    final code = text.split(RegExp(r'[\s,]+')).first;
    return _fullPlusCode.hasMatch(code) || _shortPlusCode.hasMatch(code) ? code : null;
  }
  static bool validPlusCode(String value) => plusCodeOf(value) != null;
  static bool validCoordinates(String value) {
    final parts = value.trim().split(',');
    if (parts.length != 2) return false;
    final number = RegExp(r'^[+-]?(?:\d+(?:\.\d*)?|\.\d+)$');
    if (!parts.every((x) => number.hasMatch(x.trim()))) return false;
    final lat = double.tryParse(parts[0].trim());
    final lon = double.tryParse(parts[1].trim());
    return lat != null && lon != null && lat.isFinite && lon.isFinite &&
        lat >= -90 && lat <= 90 && lon >= -180 && lon <= 180;
  }
  static bool validPhone(String value) {
    final v = value.trim();
    if (!RegExp(r'^\+?[\d\s()-]+$').hasMatch(v)) return false;
    return RegExp(r'\d').allMatches(v).length >= 9;
  }
}
