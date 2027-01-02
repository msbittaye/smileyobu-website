import 'dart:async';

import 'i18n/material.dart';
import 'package:flutter/services.dart';

/// A notification that drops in at the top of the screen (like a phone
/// notification) and opens the delivery when tapped. It goes after a few
/// seconds; with [stays] it waits for the next one, the cross or a swipe up.
class TopNotice {
  static OverlayEntry? _entry;
  static Timer? _timer;

  static void show(OverlayState? overlay, {required String message, VoidCallback? onTap,
      Duration duration = const Duration(seconds: 8), bool stays = false}) {
    if (overlay == null) return;
    hide();
    HapticFeedback.mediumImpact();
    final entry = OverlayEntry(builder: (context) => _TopNoticeView(
      message: message,
      onTap: () {
        hide();
        onTap?.call();
      },
      onDismiss: hide,
    ));
    _entry = entry;
    overlay.insert(entry);
    if (!stays) _timer = Timer(duration, hide);
  }

  static void hide() {
    _timer?.cancel();
    _timer = null;
    _entry?.remove();
    _entry = null;
  }
}

class _TopNoticeView extends StatelessWidget {
  const _TopNoticeView({required this.message, required this.onTap, required this.onDismiss});
  final String message;
  final VoidCallback onTap, onDismiss;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Positioned(
      top: 0, left: 0, right: 0,
      child: SafeArea(
        bottom: false,
        child: TweenAnimationBuilder<double>(
          tween: Tween(begin: -1, end: 0),
          duration: const Duration(milliseconds: 280),
          curve: Curves.easeOutCubic,
          builder: (context, value, child) => FractionalTranslation(translation: Offset(0, value), child: child),
          child: Dismissible(
            key: const ValueKey('top-notice'),
            direction: DismissDirection.up,
            onDismissed: (_) => onDismiss(),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(10, 6, 10, 0),
              child: Material(
                elevation: 8,
                color: scheme.surfaceContainerHigh,
                borderRadius: BorderRadius.circular(16),
                child: InkWell(
                  borderRadius: BorderRadius.circular(16),
                  onTap: onTap,
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(12, 10, 4, 10),
                    child: Row(children: [
                      Container(
                        width: 36, height: 36,
                        decoration: BoxDecoration(color: const Color(0xFFF59E0B), borderRadius: BorderRadius.circular(10)),
                        child: const Icon(Icons.two_wheeler, color: Color(0xFF1B2A4A), size: 22),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                        Text('SmileYobu', style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: scheme.onSurfaceVariant)),
                        Text(message, style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600),
                          maxLines: 3, overflow: TextOverflow.ellipsis),
                      ])),
                      IconButton(onPressed: onDismiss, icon: const Icon(Icons.close), visualDensity: VisualDensity.compact),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
