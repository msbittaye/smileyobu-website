// Screens for customers and riders import this file instead of Flutter's own material.dart:
// the same elements, but their texts are shown in the chosen language.
export 'package:flutter/material.dart' hide Text, InputDecoration, Tab, NavigationDestination;
export 'i18n.dart' show Text, PlainText, InputDecoration, Tab, NavigationDestination, AppLanguage, LanguageButton, LanguageChoice, tr, chatText;
