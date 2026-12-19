import 'package:material_ui/material_ui.dart';

/// Status colours readable on the cards in light and dark mode (small text
/// needs a contrast of 4.5:1: the light-mode shades are dark ones).
bool _dark(BuildContext c) => Theme.of(c).brightness == Brightness.dark;
Color good(BuildContext c) => _dark(c) ? const Color(0xFF4ADE80) : const Color(0xFF15803D);
Color warn(BuildContext c) => _dark(c) ? const Color(0xFFFBBF24) : const Color(0xFFB45309);
Color bad(BuildContext c) => Theme.of(c).colorScheme.error;
