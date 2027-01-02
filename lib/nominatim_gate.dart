/// One shared queue for every request to the free OpenStreetMap (Nominatim)
/// service. Its rules allow at most one request per second from the whole
/// app; separate queues for place names and coverage checks exceeded that and
/// caused refused requests ("cannot verify coverage").
class NominatimGate {
  static Future<void> _queue = Future<void>.value();
  static DateTime? _last;

  static Future<T> run<T>(Future<T> Function() task) {
    final result = _queue.then((_) async {
      final previous = _last;
      if (previous != null) {
        final wait = const Duration(milliseconds: 1100) - DateTime.now().difference(previous);
        if (wait > Duration.zero) await Future<void>.delayed(wait);
      }
      _last = DateTime.now();
      return task();
    });
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }
}
