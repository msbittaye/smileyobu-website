import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-only prototype. This is not a live order, payment or dispatch record.
class LocalRequestService {
  static final ValueNotifier<int> changes = ValueNotifier<int>(0);
  static void notifyChanged() => changes.value++;
  static const storageKey = 'spectrum_local_request_previews_v1';

  /// Short delivery code such as SY-482137 (SY and 6 digits). The server checks it is free
  /// and may give a different one; the phone then takes the server's code.
  static String newReference(DateTime now, [math.Random? random]) {
    final r = random ?? math.Random.secure();
    return 'SY-${100000 + r.nextInt(900000)}';
  }

  static Future<void> save(Map<String, dynamic> request) async {
    final prefs = await SharedPreferences.getInstance();
    final records = prefs.getStringList(storageKey) ?? <String>[];
    // The same booking may already have been fetched from the server: keep only one.
    final serverId = request['serverId'];
    if (serverId != null) records.removeWhere((e) => (jsonDecode(e) as Map)['serverId'] == serverId);
    records.insert(0, jsonEncode(request));
    if (!await prefs.setStringList(storageKey, records.take(1000).toList())) throw StateError('Could not save request');
    notifyChanged();
  }

  /// Reads every record, applies [action] synchronously and saves the result.
  /// Because nothing is awaited between reading and writing the cached list,
  /// two updates on this device cannot overwrite each other. If [action]
  /// throws, nothing is saved. When [persistIf] returns false, nothing is saved.
  static Future<R> transact<R>(R Function(List<Map<String, dynamic>> records) action,
      {bool Function(R result)? persistIf}) async {
    final prefs = await SharedPreferences.getInstance();
    final records = (prefs.getStringList(storageKey) ?? <String>[])
        .map((entry) => Map<String, dynamic>.from(jsonDecode(entry) as Map))
        .toList();
    final result = action(records);
    if (persistIf == null || persistIf(result)) {
      if (!await prefs.setStringList(storageKey, records.map(jsonEncode).toList())) {
        throw StateError('Could not save changes on this device');
      }
      notifyChanged();
    }
    return result;
  }

  /// Sets fields on one record and optionally notes it in the history.
  static Future<void> setFields(String reference, Map<String, dynamic> values, {String? history}) =>
      transact<void>((records) {
        final index = records.indexWhere((r) => r['reference'] == reference);
        if (index < 0) throw StateError('Delivery not found on this device');
        final record = records[index];
        record.addAll(values);
        if (history != null) {
          final events = (record['statusHistory'] as List?)?.map((e) => '$e').toList() ?? <String>[];
          record['statusHistory'] = [...events, '${DateTime.now().toIso8601String()} | $history'];
        }
      });

  static Future<List<Map<String, dynamic>>> recent() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getStringList(storageKey) ?? <String>[]).map((entry) {
      final value = jsonDecode(entry);
      return Map<String, dynamic>.from(value as Map);
    }).toList();
  }
  /// Prototype-only progression, stored against an existing saved reference.
  static const stages = <String>[
    'Saved locally – not submitted',
    'Rider assigned (simulation)',
    'Heading to pickup (simulation)',
    'Parcel collected (simulation)',
    'On the way (simulation)',
    'Delivered (simulation)',
  ];

  static Future<void> advance(String reference, String expected, String next) async {
    final currentIndex = stages.indexOf(expected);
    if (currentIndex < 0 || currentIndex >= stages.length - 1 ||
        stages[currentIndex + 1] != next) {
      throw StateError('Invalid delivery status transition');
    }
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(storageKey) ?? <String>[];
    final records = raw.map((entry) => Map<String, dynamic>.from(jsonDecode(entry) as Map)).toList();
    final index = records.indexWhere((record) => record['reference'] == reference);
    if (index < 0) throw StateError('Saved request not found');
    final record = records[index];
    if ((record['status'] ?? stages.first) != expected) {
      throw StateError('Request status changed; reopen the saved request');
    }
    if (record['cancelled'] == true) throw StateError('This delivery was cancelled by the customer.');
    if (record['riderReleased'] == true) throw StateError('Rider has been released from this delivery');
    if (record['stageIssue'] != null) throw StateError('Resolve the reported issue before proceeding');
    record['status'] = next;
    if (next == stages.last) record['completedAt'] = DateTime.now().toIso8601String();
    if (next == stages[3]) record['collectedAt'] = DateTime.now().toIso8601String();
    if (next == stages[4]) record['deliveryStartedAt'] = DateTime.now().toIso8601String();
    final events = (record['statusHistory'] as List?)?.cast<String>() ?? <String>[];
    record['statusHistory'] = [...events, '${DateTime.now().toIso8601String()} | $next'];
    final success = await prefs.setStringList(storageKey, records.map(jsonEncode).toList());
    if (!success) throw StateError('Could not save the new status');
    notifyChanged();
  }

  /// Records an obstacle without deleting or advancing a saved preview.
  static Future<void> setStageIssue(String reference, String expected, String? reason,
      {String? category, bool requiresAssistance = false}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(storageKey) ?? <String>[];
    final records = raw.map((entry) => Map<String, dynamic>.from(jsonDecode(entry) as Map)).toList();
    final index = records.indexWhere((record) => record['reference'] == reference);
    if (index < 0) throw StateError('Saved request not found');
    final record = records[index];
    if ((record['status'] ?? stages.first) != expected) {
      throw StateError('Request status changed; reopen the saved request');
    }
    if (reason != null && reason.trim().isEmpty) throw ArgumentError('An explanation is required');
    record['stageIssue'] = reason == null ? null : {
      'stage': expected, 'reason': reason.trim(), 'category': category ?? 'Other – Specify',
      'requiresAssistance': requiresAssistance, 'assistanceRequested': false,
      'reportedAt': DateTime.now().toIso8601String(),
    };
    final events = (record['statusHistory'] as List?)?.cast<String>() ?? <String>[];
    record['statusHistory'] = [...events,
      '${DateTime.now().toIso8601String()} | ${reason == null ? 'Issue cleared' : 'Unable to proceed: ${reason.trim()}'}'];
    final success = await prefs.setStringList(storageKey, records.map(jsonEncode).toList());
    if (!success) throw StateError('Could not save the rider report');
    notifyChanged();
  }

  /// Device-only record; no network notification or dispatch action occurs.
  static Future<void> requestAssistance(String reference, String expected) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(storageKey) ?? <String>[];
    final records = raw.map((entry) => Map<String, dynamic>.from(jsonDecode(entry) as Map)).toList();
    final index = records.indexWhere((record) => record['reference'] == reference);
    if (index < 0) throw StateError('Saved request not found');
    final record = records[index];
    if ((record['status'] ?? stages.first) != expected) {
      throw StateError('Request status changed; reopen the saved request');
    }
    if (record['stageIssue'] is! Map) throw StateError('No active issue to report');
    final issue = Map<String, dynamic>.from(record['stageIssue'] as Map);
    if (issue['assistanceRequested'] == true) return;
    issue['assistanceRequested'] = true;
    issue['assistanceRequestedAt'] = DateTime.now().toIso8601String();
    record['stageIssue'] = issue;
    final events = (record['statusHistory'] as List?)?.cast<String>() ?? <String>[];
    record['statusHistory'] = [...events,
      '${DateTime.now().toIso8601String()} | Dispatch assistance requested locally (not sent)'];
    final success = await prefs.setStringList(storageKey, records.map(jsonEncode).toList());
    if (!success) throw StateError('Could not record assistance request');
    notifyChanged();
  }

  /// Device-only offer decisions. The single-active check and update happen
  /// within one asynchronous operation on this device; not a multi-device lock.
  static Future<void> decideOffer(String reference, {required bool accept, String? reason}) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(storageKey) ?? <String>[];
    final records = raw.map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map)).toList();
    final index = records.indexWhere((r) => r['reference'] == reference);
    if (index < 0) throw StateError('Offer not found');
    final record = records[index];
    if ((record['status'] ?? stages.first) != stages.first || record['offerDecision'] != null) {
      throw StateError('This offer is no longer pending');
    }
    if (accept && records.where((r) => r['reference'] != reference &&
      (r['offerDecision'] == 'accepted' || stages.indexOf('${r['status'] ?? stages.first}') > 0) && r['riderReleased'] != true &&
      r['status'] != stages.last).length >= 3) {
      throw StateError('You already have 3 active deliveries, which is the maximum. Complete one before accepting another.');
    }
    if (!accept && (reason == null || reason.trim().isEmpty)) {
      throw ArgumentError('Select a rejection reason');
    }
    final now = DateTime.now().toIso8601String();
    record['offerDecision'] = accept ? 'accepted' : 'rejected';
    record['decisionAt'] = now;
    if (accept) {
      record['status'] = stages[1];
      record['acceptedAt'] = now;
    } else {
      record['rejectionReason'] = reason!.trim();
      record['rejectedAt'] = now;
    }
    final events = (record['statusHistory'] as List?)?.cast<String>() ?? <String>[];
    record['statusHistory'] = [...events, '$now | Offer ${accept ? 'accepted' : 'rejected'}${accept ? '' : ': ${reason!.trim()}'}'];
    if (!await prefs.setStringList(storageKey, records.map(jsonEncode).toList())) {
      throw StateError('Could not save offer decision');
    }
    notifyChanged();
  }

  /// Local dispatch simulation: release only after issue is recorded and
  /// explicitly resolved by dispatch; does not assert real parcel handover.
  static Future<void> releaseAfterIssue(String reference) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList(storageKey) ?? <String>[];
    final records = raw.map((e) => Map<String, dynamic>.from(jsonDecode(e) as Map)).toList();
    final index = records.indexWhere((r) => r['reference'] == reference);
    if (index < 0) throw StateError('Delivery not found');
    final record = records[index];
    if (record['offerDecision'] != 'accepted' || record['stageIssue'] is! Map || record['riderReleased'] == true) {
      throw StateError('Only an active delivery with a reported issue can be released');
    }
    final now = DateTime.now().toIso8601String();
    record['riderReleased'] = true;
    record['releasedAt'] = now;
    final events = (record['statusHistory'] as List?)?.cast<String>() ?? <String>[];
    record['statusHistory'] = [...events, '$now | Rider released by local dispatch simulation; parcel handover must be verified'];
    if (!await prefs.setStringList(storageKey, records.map(jsonEncode).toList())) throw StateError('Could not release rider');
    notifyChanged();
  }

  static Future<Map<String, dynamic>?> byReference(String reference) async {
    for (final record in await recent()) {
      if (record['reference'] == reference) return record;
    }
    return null;
  }
}
