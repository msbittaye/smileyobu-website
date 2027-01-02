import 'dart:async';
import 'dart:io';

import 'i18n/material.dart';
import 'push_service.dart';

/// Red "No internet connection" bar at the top of every screen (like Bolt), shown while
/// the phone cannot reach the internet. Checks every few seconds; no extra package.
class OfflineBanner extends StatefulWidget {
  const OfflineBanner({super.key, required this.child});
  final Widget child;
  @override
  State<OfflineBanner> createState() => _OfflineBannerState();
}

class _OfflineBannerState extends State<OfflineBanner> with WidgetsBindingObserver {
  static const _host = 'bvktrpyefynrjqrabxas.supabase.co';
  bool offline = false;
  int _misses = 0;
  Timer? timer;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _check();
    timer = Timer.periodic(const Duration(seconds: 6), (_) => _check());
  }

  @override
  void dispose() {
    timer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  // Check at once when the app comes back to the front; pause while in the background.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      timer ??= Timer.periodic(const Duration(seconds: 6), (_) => _check());
      _check();
    } else if (state == AppLifecycleState.paused) {
      timer?.cancel();
      timer = null;
    }
  }

  Future<void> _check() async {
    var ok = false;
    try {
      final socket = await Socket.connect(_host, 443, timeout: const Duration(seconds: 5));
      socket.destroy();
      ok = true;
    } catch (_) {}
    // Internet is back: notifications that could not be set up are tried again (nothing happens when they work).
    if (ok && _misses > 0) PushService.registerAgain();
    // Two misses in a row before showing the bar, so one slow moment does not flash it.
    _misses = ok ? 0 : _misses + 1;
    final now = _misses >= 2;
    if (mounted && now != offline) setState(() => offline = now);
  }

  @override
  Widget build(BuildContext context) {
    return Column(children: [
      AnimatedSize(
        duration: const Duration(milliseconds: 250),
        child: offline
            ? Material(
                color: const Color(0xFFD92D20),
                child: SafeArea(
                  bottom: false,
                  child: SizedBox(
                    width: double.infinity,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 12),
                      child: Row(mainAxisAlignment: MainAxisAlignment.center, children: const [
                        Icon(Icons.wifi_off, color: Colors.white, size: 18),
                        SizedBox(width: 8),
                        Text('No internet connection',
                          style: TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 14)),
                      ]),
                    ),
                  ),
                ),
              )
            : const SizedBox(width: double.infinity),
      ),
      Expanded(
        // While the bar shows, the screens below do not add a second status-bar gap.
        child: offline
            ? MediaQuery.removePadding(context: context, removeTop: true, child: widget.child)
            : widget.child,
      ),
    ]);
  }
}
