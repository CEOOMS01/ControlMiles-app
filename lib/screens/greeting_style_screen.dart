// Olympus Mont Systems LLC - ControlMiles
// lib/screens/greeting_style_screen.dart
//
// Menu > Greeting color: the greeting as the driver will see it, at any time of day, and
// the colors to choose from. A tap applies it at once; it is saved on this phone.

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../logic/app_state.dart';
import '../theme/cm_colors.dart';
import '../theme/greeting_style.dart';
import '../widgets/dashboard_home.dart';
import '../widgets/full_bleed.dart';
import '../widgets/greeting_icon.dart';

class GreetingStyleScreen extends StatefulWidget {
  const GreetingStyleScreen({super.key});

  @override
  State<GreetingStyleScreen> createState() => _GreetingStyleScreenState();
}

class _GreetingStyleScreenState extends State<GreetingStyleScreen> {
  // Opens on the hour it is now.
  GreetingMoment _moment = GreetingMoment.of(DateTime.now());

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppState>();
    final dark = Theme.of(context).brightness == Brightness.dark;
    final dim = dark ? const Color(0xFFB5AB97) : CmColors.inkDim;
    final border = dark ? CmColors.inkStrong : CmColors.sand;
    final fixed = GreetingStyle.values.where((v) => v != GreetingStyle.byTime).toList();

    return Scaffold(
      appBar: AppBar(title: Text(s.tr('gs_title'))),
      body: SafeArea(
        top: false,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(kPageGutter, 8, kPageGutter, 24),
          children: [
            Text(s.tr('gs_subtitle'), style: TextStyle(fontSize: 16, color: dim)),
            const SizedBox(height: 16),
            // The real header, not a copy of it.
            DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: border),
              ),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(20),
                child: Container(
                  height: DashboardHeader.height + 18,
                  alignment: Alignment.topCenter,
                  color: dark ? CmColors.night : CmColors.cream,
                  child: SizedBox(
                    height: DashboardHeader.height,
                    child: DashboardHeader(
                      primary: false,
                      name: (s.firstName ?? '').trim().isEmpty ? null : s.firstName!.trim(),
                      moment: _moment,
                      miles: null,
                      period: s.headerMilesPeriod,
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: double.infinity,
              child: SegmentedButton<GreetingMoment>(
                showSelectedIcon: false,
                segments: [
                  for (final m in GreetingMoment.values)
                    ButtonSegment(
                      value: m,
                      label: FittedBox(fit: BoxFit.scaleDown, child: Text(s.tr(m.labelKey), maxLines: 1)),
                    ),
                ],
                selected: {_moment},
                onSelectionChanged: (v) => setState(() => _moment = v.first),
              ),
            ),
            const SizedBox(height: 24),
            _option(s, GreetingStyle.byTime, dark, border),
            for (var i = 0; i < fixed.length; i += 2) ...[
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(child: _option(s, fixed[i], dark, border)),
                  const SizedBox(width: 12),
                  Expanded(
                      child: i + 1 < fixed.length ? _option(s, fixed[i + 1], dark, border) : const SizedBox()),
                ],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _option(AppState s, GreetingStyle style, bool dark, Color border) {
    final selected = s.greetingStyle == style;
    final c = style.colors(_moment, dark: dark);
    final ring = dark ? CmColors.blueBright : CmColors.blue;
    final radius = BorderRadius.circular(18);
    return Semantics(
      button: true,
      selected: selected,
      child: Material(
        color: style == GreetingStyle.byTime ? Colors.transparent : c.background,
        clipBehavior: Clip.antiAlias,
        shape: RoundedRectangleBorder(
          borderRadius: radius,
          side: BorderSide(color: selected ? ring : border, width: selected ? 3 : 1),
        ),
        child: Ink(
          // "By time of day" shows its three colors side by side.
          decoration: style != GreetingStyle.byTime
              ? null
              : BoxDecoration(
                  gradient: LinearGradient(
                    colors: [
                      for (final m in GreetingMoment.values) ...[
                        style.colors(m, dark: dark).background,
                        style.colors(m, dark: dark).background,
                      ],
                    ],
                    stops: const [0, 1 / 3, 1 / 3, 2 / 3, 2 / 3, 1],
                  ),
                ),
          child: InkWell(
            onTap: () => s.setGreetingStyle(style),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 14, 12, 14),
              child: Row(
                children: [
                  if (style == GreetingStyle.byTime) ...[
                    for (final m in GreetingMoment.values) ...[
                      GreetingIcon(moment: m, size: 22, color: style.colors(m, dark: dark).accent),
                      const SizedBox(width: 8),
                    ],
                    const SizedBox(width: 4),
                  ] else ...[
                    GreetingIcon(moment: _moment, size: 22, color: c.accent),
                    const SizedBox(width: 10),
                  ],
                  Expanded(
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      alignment: Alignment.centerLeft,
                      child: Text(
                        s.tr(style.labelKey),
                        maxLines: 1,
                        style: TextStyle(
                          fontSize: 17,
                          fontWeight: FontWeight.w700,
                          color: c.text,
                          decoration: style.isLine ? TextDecoration.underline : null,
                          decorationColor: CmColors.sandDeep,
                        ),
                      ),
                    ),
                  ),
                  // Keeps its place, so nothing moves on a tap.
                  Opacity(
                    opacity: selected ? 1 : 0,
                    child: Icon(Icons.check_circle_rounded, size: 24, color: c.text),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
