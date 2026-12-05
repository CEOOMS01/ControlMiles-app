// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/simple_mode_banner.dart
//
// Simple mode (2026-12-05): a short line on History and Reports saying what is
// limited, with a tap through to the Subscription screen.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../logic/app_state.dart';
import '../routes/app_routes.dart';

class SimpleModeBanner extends StatelessWidget {
  const SimpleModeBanner({super.key, required this.textKey});

  /// The i18n key of the line to show.
  final String textKey;

  @override
  Widget build(BuildContext context) {
    final appState = context.watch<AppState>();
    const amber = Color(0xFFBD5B26);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Material(
        color: amber.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(12),
        child: InkWell(
          borderRadius: BorderRadius.circular(12),
          onTap: () => Navigator.pushNamed(context, AppRoutes.subscription),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                const Icon(Icons.lock_clock_rounded, size: 18, color: amber),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    appState.tr(textKey),
                    style: const TextStyle(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
                const Icon(Icons.chevron_right_rounded, size: 18, color: amber),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
