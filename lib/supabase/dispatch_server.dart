import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'server_pace.dart';
import 'spectrum_supabase.dart';

/// Pilot step 2: riders online and server offers.
/// Every call goes to a secure server function; the server checks the role
/// and makes the decision. The phone only asks and shows the answer.
class DispatchServer {
  static Map<String, dynamic> _map(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : <String, dynamic>{};

  /// A list of rows from a server answer (empty when missing).
  static List<Map<String, dynamic>> listOf(Object? value) => value is List
      ? value.whereType<Map>().map((e) => Map<String, dynamic>.from(e)).toList()
      : <Map<String, dynamic>>[];

  /// A value from the server as a map, or null when there is none.
  static Map<String, dynamic>? mapOrNull(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : null;

  static String get _me => SpectrumSupabase.client.auth.currentUser?.id ?? '';

  /// Customer: what is happening now with several bookings, in one question (SQL 064).
  /// Null while the server does not know this question yet.
  static bool _oneByOne = false;
  static Future<Map<String, Map<String, dynamic>>?> myDeliveriesNow(List<String> ids) async {
    if (_oneByOne) return null;
    try {
      final answer = await ServerPace.read('now|$_me|${ids.join(',')}', () async =>
          _map(await SpectrumSupabase.client.rpc('my_deliveries_now', params: {'p_ids': ids})));
      return {for (final e in answer.entries) if (e.value is Map) e.key: _map(e.value)};
    } on PostgrestException catch (e) {
      if (e.code != 'PGRST202') rethrow;
      _oneByOne = true;
      return null;
    }
  }

  /// Up to three tries, because the server or the network can be slow for a moment.
  static Future<Map<String, dynamic>> patiently(Future<Map<String, dynamic>> Function() action) async {
    for (var attempt = 1; ; attempt++) {
      try {
        return await action();
      } catch (e) {
        if (attempt == 3 || !mayRetry(e)) rethrow;
        await Future<void>.delayed(Duration(seconds: 2 * attempt));
      }
    }
  }

  /// Roles of the signed-in account, e.g. {rider}. Empty on any problem, so a
  /// failed lookup never shows staff screens by mistake.
  static Future<Set<String>> roles() async {
    try {
      final answer = _map(await SpectrumSupabase.client.rpc('my_access'));
      final list = answer['roles'];
      currentRoles = list is List ? list.map((e) => '$e').toSet() : <String>{};
    } catch (_) {
      currentRoles = <String>{};
    }
    return currentRoles;
  }

  /// Roles of the signed-in account, as last loaded (empty until then).
  static Set<String> currentRoles = <String>{};

  /// How the signed-in person is using the app right now: 'customer', 'rider'
  /// or 'dispatch' (set by the home screen; empty until known).
  static String activeMode = '';

  /// Using the app as a rider or Dispatch (not as a customer).
  static bool get staffOnly => activeMode.isNotEmpty
      ? activeMode != 'customer'
      : !currentRoles.contains('customer') &&
          (currentRoles.contains('rider') || currentRoles.contains('dispatcher') || currentRoles.contains('admin'));

  // Rider ---------------------------------------------------------------

  static Future<Map<String, dynamic>> riderSetOnline(bool online, double? lat, double? lng) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_set_online',
          params: {'p_online': online, 'p_lat': lat, 'p_lng': lng})));

  static Future<Map<String, dynamic>> riderHeartbeat(double? lat, double? lng) async =>
      _map(await SpectrumSupabase.client.rpc('rider_heartbeat', params: {'p_lat': lat, 'p_lng': lng}));

  static Future<Map<String, dynamic>> riderRespond(String offerId, bool accept, String? reason) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_respond_offer',
          params: {'p_offer': offerId, 'p_accept': accept, 'p_reason': reason})));

  static Future<Map<String, dynamic>> riderAdvance(String deliveryId, String to) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_advance', params: {'p_delivery': deliveryId, 'p_to': to})));

  static Future<Map<String, dynamic>> riderConfirmCash(String deliveryId) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_confirm_cash', params: {'p_delivery': deliveryId})));

  /// [now]: past the last answer, straight to the server.
  static Future<Map<String, dynamic>> riderDelivery(String deliveryId, {bool now = false}) {
    Future<Map<String, dynamic>> ask() async =>
        _map(await SpectrumSupabase.client.rpc('rider_delivery', params: {'p_delivery': deliveryId}));
    return now ? ask() : ServerPace.read('rider|$_me|$deliveryId', ask);
  }

  /// The rider's deliveries ('deliveries') and offer statistics ('stats').
  static Future<Map<String, dynamic>> riderOverview() =>
      ServerPace.read('overview|$_me', () async => _map(await SpectrumSupabase.client.rpc('rider_overview')));

  // Messages (customer, rider and Dispatch) --------------------------------

  static Future<Map<String, dynamic>> chat(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('delivery_chat', params: {'p_delivery': deliveryId}));

  static Future<Map<String, dynamic>> chatSend(String deliveryId, String body) async =>
      _map(await SpectrumSupabase.client.rpc('delivery_chat_send', params: {'p_delivery': deliveryId, 'p_body': body}));

  /// Block or unblock the other person of this chat.
  static Future<Map<String, dynamic>> chatBlock(String deliveryId, bool block) async =>
      _map(await SpectrumSupabase.client.rpc('delivery_chat_block', params: {'p_delivery': deliveryId, 'p_block': block}));

  static Future<void> chatReport(String deliveryId, String reasons) async =>
      await SpectrumSupabase.client.rpc('delivery_chat_report', params: {'p_delivery': deliveryId, 'p_reasons': reasons});

  // Rider applications and fleet ------------------------------------------

  static Future<Map<String, dynamic>?> myApplication() async =>
      mapOrNull(await SpectrumSupabase.client.rpc('my_rider_application'));

  static Future<Map<String, dynamic>?> saveApplication(Map<String, dynamic> p) async =>
      mapOrNull(await SpectrumSupabase.client.rpc('save_rider_application', params: {'p': p}));

  static Future<Map<String, dynamic>?> submitApplication() async =>
      mapOrNull(await SpectrumSupabase.client.rpc('submit_rider_application'));

  static Future<List<Map<String, dynamic>>> applications() async =>
      listOf(await SpectrumSupabase.client.rpc('rider_applications_list'));

  static Future<Map<String, dynamic>> fleet() async => _map(await SpectrumSupabase.client.rpc('fleet_list'));

  static Future<Map<String, dynamic>> saveMotorbike(Map<String, dynamic> p) async =>
      _map(await SpectrumSupabase.client.rpc('admin_save_motorbike', params: {'p': p}));

  static Future<Map<String, dynamic>> assignMotorbike(String motorbikeId, String? riderId) async =>
      _map(await SpectrumSupabase.client.rpc('admin_assign_motorbike',
          params: {'p_motorbike': motorbikeId, 'p_rider': riderId}));

  static Future<Map<String, dynamic>> reviewApplication(String id, String decision, String note,
          {String? motorbikeId, String? photoUrl}) async =>
      _map(await SpectrumSupabase.client.rpc('admin_review_application', params: {
        'p_application': id, 'p_decision': decision, 'p_note': note,
        'p_motorbike': motorbikeId, 'p_photo_url': photoUrl,
      }));

  // Vehicle, suspension and live map (SQL 71) -----------------------------

  /// Rider: the vehicle now and the last request to change it.
  static Future<Map<String, dynamic>> vehicle() async => _map(await SpectrumSupabase.client.rpc('rider_vehicle'));
  static Future<Map<String, dynamic>> requestVehicle(Map<String, dynamic> p) async =>
      _map(await SpectrumSupabase.client.rpc('rider_request_vehicle', params: {'p': p}));
  static Future<Map<String, dynamic>> cancelVehicleRequest() async =>
      _map(await SpectrumSupabase.client.rpc('rider_cancel_vehicle_request'));

  static Future<List<Map<String, dynamic>>> vehicleRequests() async =>
      listOf(await SpectrumSupabase.client.rpc('dispatch_vehicle_requests'));
  static Future<Map<String, dynamic>> decideVehicle(String id, bool approve, String note, {String? motorbikeId}) async =>
      _map(await SpectrumSupabase.client.rpc('admin_decide_vehicle',
          params: {'p_request': id, 'p_approve': approve, 'p_note': note, 'p_motorbike': motorbikeId}));

  // Documents of riders (SQL 74)
  static Future<Map<String, dynamic>> myDocuments() async => _map(await SpectrumSupabase.client.rpc('rider_documents_list'));
  static Future<Map<String, dynamic>> sendDocument(String kind, String path, String? expiry) async =>
      _map(await SpectrumSupabase.client.rpc('rider_send_document', params: {'p_kind': kind, 'p_path': path, 'p_expiry': expiry}));
  static Future<Map<String, dynamic>> documents() async => _map(await SpectrumSupabase.client.rpc('dispatch_documents'));
  static Future<Map<String, dynamic>> riderDocuments(String riderId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_rider_documents', params: {'p_rider': riderId}));
  static Future<Map<String, dynamic>> decideDocument(String id, bool approve, String note) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_decide_document', params: {'p_id': id, 'p_approve': approve, 'p_note': note}));
  static Future<Map<String, dynamic>> sendDocumentFor(String riderId, String kind, String path, String? expiry) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_send_document',
          params: {'p_rider': riderId, 'p_kind': kind, 'p_path': path, 'p_expiry': expiry}));

  static Future<Map<String, dynamic>> suspendRider(String riderId, bool suspend, String reason) async =>
      _map(await SpectrumSupabase.client.rpc('admin_suspend_rider',
          params: {'p_rider': riderId, 'p_suspend': suspend, 'p_reason': reason}));
  static Future<Map<String, dynamic>> removeRider(String riderId, String reason) async =>
      _map(await SpectrumSupabase.client.rpc('admin_remove_rider', params: {'p_rider': riderId, 'p_reason': reason}));
  static Future<List<Map<String, dynamic>>> formerRiders() async =>
      listOf(await SpectrumSupabase.client.rpc('dispatch_former_riders'));

  /// Dispatch: every rider who is online or has an order, with position and delivery.
  static Future<List<Map<String, dynamic>>> liveMap() async =>
      listOf(await SpectrumSupabase.client.rpc('dispatch_live_map'));

  /// Uploads a photo into the signed-in person's own folder; returns its path.
  /// Documents go to the private folder; the face photo to the public one.
  /// [riderId]: Dispatch uploads for this rider.
  static Future<String> uploadPhoto(String localPath, String kind, {bool public = false, String? riderId}) async {
    final uid = SpectrumSupabase.client.auth.currentUser?.id;
    if (uid == null) throw StateError('Please sign in');
    final dot = localPath.lastIndexOf('.');
    final ext = dot > 0 ? localPath.substring(dot).toLowerCase() : '.jpg';
    final path = '${riderId ?? uid}/${kind}_${DateTime.now().millisecondsSinceEpoch}$ext';
    await SpectrumSupabase.client.storage
        .from(public ? 'rider-photos' : 'rider-documents')
        .upload(path, File(localPath), fileOptions: FileOptions(upsert: riderId == null));
    return path;
  }

  /// A link to view a stored photo (private documents: valid for one hour).
  static Future<String?> photoLink(String? path, {bool public = false}) async {
    if (path == null || path.isEmpty) return null;
    final bucket = SpectrumSupabase.client.storage.from(public ? 'rider-photos' : 'rider-documents');
    if (public) return bucket.getPublicUrl(path);
    try {
      return await bucket.createSignedUrl(path, 3600);
    } catch (_) {
      return null;
    }
  }

  // Proof of delivery, recipient not available, rating -------------------

  /// Rider: tapped "Call" at the drop-off ('recipient' or 'sender').
  static Future<Map<String, dynamic>> callLogged(String deliveryId, String who) async =>
      _map(await SpectrumSupabase.client.rpc('rider_call_logged', params: {'p_delivery': deliveryId, 'p_who': who}));

  /// Rider: "Recipient not available", or on a second try 'not_paid' (the cash was not paid).
  static Future<Map<String, dynamic>> notAvailable(String deliveryId, {String reason = 'not_available'}) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_not_available', params: {'p_delivery': deliveryId, 'p_reason': reason})));

  /// Rider: cash for a second try received.
  static Future<Map<String, dynamic>> confirmExtra(String deliveryId) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_confirm_extra', params: {'p_delivery': deliveryId})));

  /// Rider: road distance of the ride back (measured once; SmileYobu pays the rider for it).
  static Future<Map<String, dynamic>> returnKm(String deliveryId, double km) async =>
      _map(await SpectrumSupabase.client.rpc('rider_return_km', params: {'p_delivery': deliveryId, 'p_km': km}));

  /// Rider: the parcel is back with the sender (with photo). The sender then confirms.
  static Future<Map<String, dynamic>> handedBack(String deliveryId, String photoPath) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_handed_back', params: {'p_delivery': deliveryId, 'p_photo': photoPath})));

  /// Sender: price of a second try. First without [km] (from where to where), then with the road distance.
  static Future<Map<String, dynamic>> secondTryQuote(String deliveryId, {double? km}) async =>
      _map(await SpectrumSupabase.client.rpc('customer_second_try_quote', params: {'p_delivery': deliveryId, 'p_km': km}));

  /// Sender: "Try again", paid 'online' or in 'cash' by the recipient.
  static Future<Map<String, dynamic>> secondTry(String deliveryId, String pay, num fee) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_second_try',
          params: {'p_delivery': deliveryId, 'p_pay': pay, 'p_fee': fee})));

  /// Sender: "Return it to me".
  static Future<Map<String, dynamic>> chooseReturn(String deliveryId) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_choose_return', params: {'p_delivery': deliveryId})));

  /// Sender (or Dispatch for the sender): the parcel is really back.
  static Future<Map<String, dynamic>> confirmReturn(String deliveryId) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_confirm_return', params: {'p_delivery': deliveryId})));
  static Future<Map<String, dynamic>> dispatchConfirmReturn(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_confirm_return', params: {'p_delivery': deliveryId}));

  /// handover: {type: recipient|someone_else|returned, name, relationship, phone, how}
  static Future<Map<String, dynamic>> complete(String deliveryId, String photoPath, Map<String, dynamic> handover) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_complete',
          params: {'p_delivery': deliveryId, 'p_photo': photoPath, 'p': handover})));

  static Future<Map<String, dynamic>> rate(String deliveryId, int stars, String comment, {List<String> tags = const []}) async =>
      _map(await SpectrumSupabase.client.rpc('customer_rate_tags',
          params: {'p_delivery': deliveryId, 'p_stars': stars, 'p_comment': comment, 'p_tags': tags}));

  /// Uploads the proof-of-delivery photo into the delivery's own folder.
  static Future<String> uploadDeliveryPhoto(String deliveryId, String localPath, String kind) => ServerPace.act(() async {
    final path = '$deliveryId/${kind}_${DateTime.now().millisecondsSinceEpoch}.jpg';
    await SpectrumSupabase.client.storage
        .from('delivery-photos')
        .upload(path, File(localPath), fileOptions: const FileOptions(upsert: true));
    return path;
  });

  /// A one-hour link to a proof-of-delivery photo.
  static Future<String?> deliveryPhotoLink(String? path) async {
    if (path == null || path.isEmpty || path == 'null') return null;
    try {
      return await SpectrumSupabase.client.storage.from('delivery-photos').createSignedUrl(path, 3600);
    } catch (_) {
      return null;
    }
  }

  // Cash hand-in and payouts ---------------------------------------------

  static Future<Map<String, dynamic>> riderMoney() async => _map(await SpectrumSupabase.client.rpc('rider_money'));

  static Future<Map<String, dynamic>> staffMoney() async => _map(await SpectrumSupabase.client.rpc('staff_money'));

  static Future<Map<String, dynamic>> recordHandin(String riderId, num amount, String note) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_record_handin',
          params: {'p_rider': riderId, 'p_amount': amount, 'p_note': note}));

  static Future<Map<String, dynamic>> recordPayout(String riderId, num amount, String method, String reference,
          String note) async =>
      _map(await SpectrumSupabase.client.rpc('admin_record_payout', params: {
        'p_rider': riderId, 'p_amount': amount, 'p_method': method, 'p_reference': reference, 'p_note': note,
      }));

  static Future<Map<String, dynamic>> returnFeeReceived(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_return_fee_received', params: {'p_delivery': deliveryId}));

  /// The rider paid the shop and did not get it back: 'unpaid', 'paid_us' or 'undo' (SQL 73).
  static Future<Map<String, dynamic>> goods(String deliveryId, String action) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_goods', params: {'p_delivery': deliveryId, 'p_action': action}));

  static String publicPhotoUrl(String path) =>
      SpectrumSupabase.client.storage.from('rider-photos').getPublicUrl(path);

  static String? get userId => SpectrumSupabase.client.auth.currentUser?.id;
  static bool get isAdmin => currentRoles.contains('admin');

  // Customer ------------------------------------------------------------

  static Future<Map<String, dynamic>> myDeliveryStatus(String deliveryId) =>
      ServerPace.read('status|$_me|$deliveryId', () async => _map(await SpectrumSupabase.client.rpc('my_delivery_status', params: {'p_delivery': deliveryId})));

  static Future<Map<String, dynamic>> customerCancel(String deliveryId, String reason) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_cancel_delivery',
          params: {'p_delivery': deliveryId, 'p_reason': reason})));

  /// Customer: the rider seems stuck → look for another rider.
  static Future<Map<String, dynamic>> findAnotherRider(String deliveryId, String reason) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_find_another_rider',
          params: {'p_delivery': deliveryId, 'p_reason': reason})));

  /// Customer: the private tracking code for sharing the delivery.
  static Future<Map<String, dynamic>> shareLink(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('customer_share_link', params: {'p_delivery': deliveryId}));

  /// Dispatch: statistics from one day to another (both included).
  static Future<Map<String, dynamic>> statistics(DateTime from, DateTime to) async {
    String day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return _map(await SpectrumSupabase.client.rpc('dispatch_statistics', params: {'p_from': day(from), 'p_to': day(to)}));
  }

  /// Dispatch: the bookings behind one number of the statistics (newest first, at most 300).
  static Future<List<Map<String, dynamic>>> statisticsList(String kind, DateTime from, DateTime to, {String? riderId}) async {
    String day(DateTime d) => '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
    return listOf(await SpectrumSupabase.client.rpc('dispatch_statistics_list',
        params: {'p_kind': kind, 'p_from': day(from), 'p_to': day(to), 'p_rider': riderId}));
  }

  /// Rider: the requests of the last 30 days ('offers') and the ratings ('ratings').
  static Future<Map<String, dynamic>> riderStatisticsLists() async =>
      _map(await SpectrumSupabase.client.rpc('rider_statistics_lists'));

  /// Customer: one link that shows every drop-off of a trip.
  static Future<Map<String, dynamic>> shareTrip(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('customer_share_trip', params: {'p_delivery': deliveryId}));

  /// Anyone with a tracking link (no sign-in needed). Null when the link is not valid.
  static Future<Map<String, dynamic>?> publicTrack(String token) async =>
      mapOrNull(await SpectrumSupabase.client.rpc('public_track', params: {'p_token': token}));

  /// Signed in: keeps an opened link under "Coming to me".
  static Future<bool> saveShared(String token) async =>
      _map(await SpectrumSupabase.client.rpc('save_shared_delivery', params: {'p_token': token}))['saved'] == true;
  static Future<List<Map<String, dynamic>>> sharedWithMe() async =>
      listOf(await SpectrumSupabase.client.rpc('my_shared_deliveries'));
  static Future<void> removeShared(String deliveryId) async =>
      SpectrumSupabase.client.rpc('remove_shared_delivery', params: {'p_delivery': deliveryId});

  /// Arrival and waiting times (customer, rider or staff).
  static Future<Map<String, dynamic>> waiting(String deliveryId) =>
      ServerPace.read('waiting|$_me|$deliveryId', () async => _map(await SpectrumSupabase.client.rpc('delivery_waiting', params: {'p_delivery': deliveryId})));

  /// Rider: "Arrived" (server checks the 150 m).
  static Future<Map<String, dynamic>> riderArrived(String deliveryId, double lat, double lng) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_arrived',
          params: {'p_delivery': deliveryId, 'p_lat': lat, 'p_lng': lng})));

  /// Rider: "Arrived" with the position if the phone has one (test mode accepts none).
  static Future<Map<String, dynamic>> riderArrivedAt(String deliveryId, double? lat, double? lng) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('rider_arrived',
          params: {'p_delivery': deliveryId, 'p_lat': lat, 'p_lng': lng})));

  /// Customer: change how/when they pay (until it is paid). The rider gets a notification.
  static Future<Map<String, dynamic>> changePayment(String deliveryId, String method, String timing) =>
      ServerPace.act(() async => _map(await SpectrumSupabase.client.rpc('customer_change_payment',
          params: {'p_delivery': deliveryId, 'p_method': method, 'p_timing': timing})));

  /// Customer: payment state for the delivery screen (pay button, paid, refund).
  static Future<Map<String, dynamic>> customerPayment(String deliveryId) =>
      ServerPace.read('payment|$_me|$deliveryId', () async => _map(await SpectrumSupabase.client.rpc('customer_payment', params: {'p_delivery': deliveryId})));

  /// Customer: starts a Modem Pay checkout and returns {link, test}.
  /// [secondTry]: the extra charge for a second try, not the delivery itself.
  static Future<Map<String, dynamic>> startPayment(String deliveryId, {bool secondTry = false}) async {
    final res = await SpectrumSupabase.client.functions.invoke('payments',
        body: {'action': 'create', 'delivery_id': deliveryId, if (secondTry) 'kind': 'second_try'});
    final data = res.data;
    if (data is Map && data['link'] != null) return Map<String, dynamic>.from(data);
    throw Exception(data is Map ? '${data['error'] ?? 'Payment could not start'}' : 'Payment could not start');
  }

  /// Customer: asks the server to check with Modem Pay whether the payment went through.
  static Future<bool> checkPayment(String deliveryId) async {
    ServerPace.forget(); // the answer after this one must be new
    try {
      final res = await SpectrumSupabase.client.functions.invoke('payments',
          body: {'action': 'check', 'delivery_id': deliveryId});
      return res.data is Map && (res.data as Map)['paid'] == true;
    } catch (_) {
      return false;
    }
  }

  /// Rider: correct the pickup ('pickup') or drop-off ('drop') address; the server works out the price.
  static Future<Map<String, dynamic>> riderChangeAddress(String deliveryId, String kind, double lat, double lng,
      double km, String label, {String reason = 'wrong_address'}) async =>
      _map(await SpectrumSupabase.client.rpc('rider_change_address', params: {
        'p_delivery': deliveryId, 'p_kind': kind, 'p_lat': lat, 'p_lng': lng, 'p_km': km,
        'p_label': label, 'p_reason': reason}));

  /// Rider: the sender did not come within 10 minutes.
  static Future<Map<String, dynamic>> riderNoShow(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('rider_pickup_no_show', params: {'p_delivery': deliveryId}));

  // Dispatch ------------------------------------------------------------

  static Future<Map<String, dynamic>> board() async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_board'));

  static Future<Map<String, dynamic>> confirmPayment(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_confirm_payment', params: {'p_delivery': deliveryId}));

  static Future<Map<String, dynamic>> searchAgain(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_search_again', params: {'p_delivery': deliveryId}));

  static Future<Map<String, dynamic>> takeBack(String deliveryId) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_take_back', params: {'p_delivery': deliveryId}));

  static Future<Map<String, dynamic>> cancelDelivery(String deliveryId, String reason) async =>
      _map(await SpectrumSupabase.client.rpc('dispatch_cancel_delivery',
          params: {'p_delivery': deliveryId, 'p_reason': reason}));

  /// A short message a person can act on.
  /// Slow server or bad network: nothing is wrong with what the person did, so it can simply be sent again.
  static bool mayRetry(Object e) {
    final text = '$e';
    return const ['statement timeout', 'lock timeout', 'TimeoutException', 'SocketException', 'ClientException',
      'Failed host lookup', 'HandshakeException', 'HttpException', 'statusCode: 500', 'statusCode: 502',
      'statusCode: 503', 'statusCode: 504', 'statusCode: 544', 'code: 502', 'code: 503', 'code: 504'].any(text.contains);
  }

  static String friendly(Object e) {
    if (e is StateError) return e.message;
    if (e is ArgumentError) return '${e.message}';
    if (e is FormatException) return e.message;
    final text = e is PostgrestException ? e.message : '$e';
    if (text.contains('SocketException') || text.contains('Failed host lookup') ||
        text.contains('ClientException')) {
      return 'No internet connection. Trying again…';
    }
    if (text.contains('statement timeout') || text.contains('TimeoutException') || text.contains('lock timeout')) {
      return 'This took too long. Please try again.';
    }
    if (text.contains('Could not find the function') || text.contains('schema cache')) {
      return 'Something is not ready on our side. Please try again later or contact SmileYobu.';
    }
    if (text.contains('JWT') || text.contains('Please sign in')) {
      return 'Please sign out and sign in again.';
    }
    // P0001: a sentence that our own server wrote for people.
    if (e is PostgrestException && e.code == 'P0001') return text;
    if (e is PostgrestException || e is StorageException || _technical.hasMatch(text)) {
      return 'Something went wrong. Please try again. If it happens again, send this code to SmileYobu: ${problemCode(e)}';
    }
    return text;
  }

  /// Words that only programmers understand never go onto the screen.
  static final _technical = RegExp(r"Exception|Error\b|errno|violates|permission denied|subtype|Null check|[{}\[\]]|=>|://");

  /// Renews the sign-in quietly; nothing happens when that is not possible now.
  static Future<void> renewSignIn() async {
    try {
      await SpectrumSupabase.client.auth.refreshSession();
    } catch (_) {}
  }

  /// Short code for a problem, for example "Storage-403", so that we can find the cause.
  static String problemCode(Object e) {
    if (e is PostgrestException) return 'Data-${e.code ?? '0'}';
    if (e is StorageException) return 'Storage-${e.statusCode ?? '0'}';
    if (e is FileSystemException) return 'File-${e.osError?.errorCode ?? 0}';
    return 'App-${e.runtimeType}';
  }
}
