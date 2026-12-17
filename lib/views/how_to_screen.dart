// Olympus Mont Systems LLC - ControlMiles
// lib/views/how_to_screen.dart
//
// How to use ControlMiles (2026-12-17, owner's request): short questions and answers about
// the home screen, automatic trips, what to do when something goes wrong and the reports.
// Opened from Menu > Help and legal, above the app version (2026-12-17: a "?" on the home
// screen was tried and dropped by the owner).
//
// The names of buttons and menu entries are not written in these texts: {pause}, {menu}...
// are filled in with the app's own texts, so the guide always says what the screen says.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../logic/app_state.dart';
import '../onboarding/product_tour.dart';
import '../routes/app_routes.dart';
import '../theme/cm_colors.dart';
import '../widgets/cm_dark_app_bar.dart';

/// The guide's sections: a title and the questions under it (texts `howto_q_ID` and `howto_a_ID`).
const howToSections = <(String, List<String>)>[
  ('howto_sec_home', ['circle', 'pause', 'top', 'deduction']),
  ('howto_sec_auto', ['auto', 'mode', 'close', 'short', 'switch']),
  ('howto_sec_help', ['missed', 'phone', 'diag']),
  ('howto_sec_reports', ['report']),
];

/// The names the texts point at, as the app shows them.
const _names = {
  'menu': 'ptour_menu_title',
  'prefs': 'preferences',
  'always': 'show_controls_title',
  'tracking': 'account_tracking',
  'help': 'account_help',
  'diag': 'diag_send_title',
  'reports': 'reports',
  'pause': 'dash_pause',
  'end': 'dash_end',
  'resume': 'dash_resume',
  'start': 'dash_start',
  'change': 'dash_change_app',
  'general': 'work_mode_general',
  'gig': 'work_mode_apps',
  'auto_on': 'dash_detect_on',
};

/// A guide text with the names of buttons and menus filled in.
String howToText(AppState s, String key) {
  var text = s.tr(key);
  for (final e in _names.entries) {
    text = text.replaceAll('{${e.key}}', s.tr(e.value));
  }
  return text;
}

class HowToScreen extends StatelessWidget {
  const HowToScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final ink = dark ? Colors.white : CmColors.ink;
    final dim = dark ? Colors.white70 : CmColors.inkDim;
    final card = dark ? const Color(0xFF1C1812) : Colors.white;
    final line = dark ? const Color(0xFF2E281F) : CmColors.sand;

    Widget question(String id) => Theme(
          // No lines above and below an open answer: the card already has its own.
          data: Theme.of(context).copyWith(dividerColor: Colors.transparent),
          child: ExpansionTile(
            tilePadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 2),
            childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
            expandedCrossAxisAlignment: CrossAxisAlignment.start,
            iconColor: dim,
            collapsedIconColor: dim,
            title: Text(howToText(s, 'howto_q_$id'),
                style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600, color: ink)),
            children: [
              Text(howToText(s, 'howto_a_$id'), style: TextStyle(fontSize: 16, height: 1.45, color: dim)),
            ],
          ),
        );

    return Scaffold(
      backgroundColor: dark ? const Color(0xFF12100C) : CmColors.cream,
      appBar: cmDarkAppBar(context, s.tr('howto_title')),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 32),
        children: [
          Text(s.tr('howto_intro'), style: TextStyle(fontSize: 16, height: 1.4, color: dim)),
          for (final (title, ids) in howToSections) ...[
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 24, 4, 8),
              child: Text(s.tr(title),
                  style: TextStyle(fontSize: 14, fontWeight: FontWeight.w700, letterSpacing: 0.6, color: dim)),
            ),
            Container(
              clipBehavior: Clip.antiAlias,
              decoration: BoxDecoration(color: card, borderRadius: BorderRadius.circular(16)),
              child: Material(
                color: Colors.transparent,
                child: Column(
                  children: [
                    for (var i = 0; i < ids.length; i++) ...[
                      if (i > 0) Divider(height: 1, indent: 16, endIndent: 16, color: line),
                      question(ids[i]),
                    ],
                  ],
                ),
              ),
            ),
          ],
          const SizedBox(height: 24),
          // The tour that points at the real controls, from the home screen.
          OutlinedButton.icon(
            onPressed: () async {
              Navigator.popUntil(context, (r) => r.settings.name == AppRoutes.dashboard || r.isFirst);
              await ProductTour.replay();
            },
            icon: const Icon(Icons.touch_app_outlined),
            label: Text(s.tr('ptour_replay')),
            style: OutlinedButton.styleFrom(minimumSize: const Size.fromHeight(52)),
          ),
        ],
      ),
    );
  }
}
