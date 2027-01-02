import 'dart:convert';

import 'package:sign_in_with_apple/sign_in_with_apple.dart' show SignInWithAppleButton, SignInWithAppleButtonStyle;

import 'i18n/material.dart';

/// "Continue with Google" in the style Google asks for: its own coloured G on white, on a dark button
/// (a white button in dark mode). [first] = the big button at the top, with a line that explains it.
/// On an iPhone "Continue with Apple" ([onApple]) comes right below it, in the same size: Apple's rule.
class GoogleButton extends StatelessWidget {
  const GoogleButton({super.key, required this.onPressed, required this.onApple, this.first = true});
  final VoidCallback? onPressed, onApple;
  final bool first;

  static final _logo = base64Decode(_logoData);

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final iphone = Theme.of(context).platform == TargetPlatform.iOS;
    final button = FilledButton(
      onPressed: onPressed,
      style: FilledButton.styleFrom(
        backgroundColor: dark ? const Color(0xFFFFFFFF) : const Color(0xFF131314),
        foregroundColor: dark ? const Color(0xFF1F1F1F) : const Color(0xFFFFFFFF),
        minimumSize: Size(64, iphone ? 50 : first ? 60 : 48),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        textStyle: TextStyle(fontSize: first ? 18 : 15, fontWeight: FontWeight.w600),
      ),
      child: Row(mainAxisAlignment: MainAxisAlignment.center, mainAxisSize: MainAxisSize.min, children: [
        Container(
          width: first ? 32 : 28, height: first ? 32 : 28, padding: const EdgeInsets.all(6),
          decoration: const BoxDecoration(color: Color(0xFFFFFFFF), shape: BoxShape.circle),
          child: Image.memory(_logo, gaplessPlayback: true, excludeFromSemantics: true),
        ),
        const SizedBox(width: 10),
        const Flexible(child: Text('Continue with Google', textAlign: TextAlign.center)),
      ]),
    );
    if (!first && !iphone) return button;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      button,
      if (iphone) ...[
        const SizedBox(height: 10),
        SignInWithAppleButton(
          onPressed: onApple, text: tr('Continue with Apple'), height: 50,
          style: dark ? SignInWithAppleButtonStyle.white : SignInWithAppleButtonStyle.black,
          borderRadius: const BorderRadius.all(Radius.circular(25))),
      ],
      if (first) ...[
        const SizedBox(height: 8),
        const Text('The quickest way – no new password', textAlign: TextAlign.center, style: TextStyle(fontSize: 14)),
      ],
    ]);
  }
}

/// The line between two ways: ── or with your email ──, ── or without an account ──
class OrWithEmail extends StatelessWidget {
  const OrWithEmail({super.key, this.text = 'or with your email'});
  final String text;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 16),
    child: Row(children: [
      const Expanded(child: Divider()),
      Padding(padding: const EdgeInsets.symmetric(horizontal: 12), child: Text(text, style: const TextStyle(fontSize: 14))),
      const Expanded(child: Divider()),
    ]),
  );
}

const _logoData =
  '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'
  '7laIarbOlWIAAAAASUVORK5CYII=';
