// Olympus Mont Systems LLC - ControlMiles
// lib/widgets/dashboard_bottom_bar.dart
//
// The bar at the bottom of the home screen (2026-12-15): Trips, Reports and Menu (Home
// until 2026-12-17: it only led to the screen the bar is on).
// SafeArea adds the height of Android's own buttons under it; the labels shrink rather
// than wrap, for long words in other languages and large system text.

import 'package:flutter/material.dart';

import '../theme/cm_colors.dart';

class DashboardBarItem {
  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool selected;

  /// Puts the product tour's spotlight around the item.
  final Widget Function(Widget child)? wrap;

  const DashboardBarItem({
    required this.icon,
    required this.label,
    required this.onTap,
    this.selected = false,
    this.wrap,
  });
}

class DashboardBottomBar extends StatelessWidget {
  final List<DashboardBarItem> items;
  const DashboardBottomBar({super.key, required this.items});

  /// How many buttons the bar's width is split into, whatever the number shown.
  static const int slots = 4;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final on = dark ? const Color(0xFF7DB9E0) : CmColors.blue;
    final off = dark ? const Color(0xFFB5AB97) : CmColors.inkDim;

    Widget item(DashboardBarItem i) {
      final color = i.selected ? on : off;
      final child = Semantics(
        button: true,
        selected: i.selected,
        label: i.label,
        excludeSemantics: true,
        child: InkWell(
          onTap: i.onTap,
          borderRadius: BorderRadius.circular(16),
          child: SizedBox(
            height: 68,
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Icon(i.icon, size: 27, color: color),
                const SizedBox(height: 3),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 4),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Text(
                      i.label,
                      maxLines: 1,
                      style: TextStyle(
                        fontSize: 14,
                        color: color,
                        fontWeight: i.selected ? FontWeight.w700 : FontWeight.w500,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
      return i.wrap == null ? child : i.wrap!(child);
    }

    return Material(
      color: dark ? CmColors.nightCard : Colors.white,
      child: DecoratedBox(
        decoration: BoxDecoration(
          border: Border(top: BorderSide(color: dark ? CmColors.ink : const Color(0xFFEBE3D3))),
        ),
        child: SafeArea(
          top: false,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            // Each button keeps the width it had when the bar held four (2026-12-17: Home was
            // dropped, the owner wants the others the same size): the three spread out evenly.
            child: LayoutBuilder(
              builder: (context, box) => Row(
                mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                children: [
                  for (final i in items) SizedBox(width: box.maxWidth / slots, child: item(i)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
