// Olympus Mont Systems LLC - ControlMiles
// lib/theme/greeting_style.dart
//
// The look of the greeting at the top of the home screen. The driver picks it in the menu
// (owner's idea, 2026-12-15): it can change with the time of day, or stay one color.

import 'package:flutter/material.dart';

import 'cm_colors.dart';

enum GreetingMoment {
  morning('greeting_morning', 'gs_morning'),
  afternoon('greeting_afternoon', 'gs_afternoon'),
  evening('greeting_evening', 'gs_evening');

  /// Text keys: the greeting itself, and the name of this part of the day.
  final String greetingKey, labelKey;
  const GreetingMoment(this.greetingKey, this.labelKey);

  static GreetingMoment of(DateTime t) => t.hour >= 5 && t.hour < 12
      ? morning
      : t.hour >= 12 && t.hour < 19
          ? afternoon
          : evening;
}

/// What the greeting is painted with.
typedef GreetingColors = ({Color background, Color text, Color dim, Color accent});

enum GreetingStyle {
  byTime('by_time'),
  peach('peach'),
  pink('pink'),
  yellow('yellow'),
  green('green'),
  sky('sky'),
  blue('blue'),
  neutral('neutral'),
  line('line');

  /// Saved on the phone: never rename one.
  final String id;
  const GreetingStyle(this.id);

  String get labelKey => 'gs_$id';

  static GreetingStyle fromId(String? id) =>
      values.firstWhere((s) => s.id == id, orElse: () => GreetingStyle.byTime);

  /// A thin line under the greeting instead of a panel of color.
  bool get isLine => this == line;

  GreetingColors colors(GreetingMoment moment, {required bool dark}) {
    final text = dark ? CmColors.cream : CmColors.ink;
    final dim = dark ? const Color(0xFFC4BBA9) : const Color(0xFF5E5646);
    GreetingColors c(int light, int night, int lightAccent, int nightAccent) => (
          background: Color(dark ? night : light),
          text: text,
          dim: dim,
          accent: Color(dark ? nightAccent : lightAccent),
        );
    // Without a color of their own, these two take the accent of the hour.
    final hour = moment == GreetingMoment.evening ? (0xFF2C6C99, 0xFF7DB9E0) : (0xFFB0521F, 0xFFF2B48C);
    return switch (this) {
      byTime => switch (moment) {
          GreetingMoment.morning => peach,
          GreetingMoment.afternoon => yellow,
          GreetingMoment.evening => sky,
        }
            .colors(moment, dark: dark),
      peach => c(0xFFF8E1D0, 0xFF3A2619, 0xFFA2481A, 0xFFF2B48C),
      pink => c(0xFFFADDE6, 0xFF3B1F2A, 0xFFA8345F, 0xFFF3A9C2),
      yellow => c(0xFFF5E6C2, 0xFF352C17, 0xFF8F4A12, 0xFFEBC777),
      green => c(0xFFDDEBD9, 0xFF1C2F22, 0xFF2A6B43, 0xFF8FD3A6),
      sky => c(0xFFDCE9F2, 0xFF172B3A, 0xFF24608A, 0xFF7DB9E0),
      neutral => c(0xFFFFFFFF, 0xFF2A241B, hour.$1, hour.$2),
      line => c(0xFFFAF6EE, 0xFF12100C, hour.$1, hour.$2), // the page itself
      // The logo's blue (2026-12-17, owner: "more vivid, like the logo"): #0275F4 itself
      // reads 4.3:1 with white, so a hair deeper to pass 4.5:1; deeper still at night.
      blue => (
          background: Color(dark ? 0xFF0B57B8 : 0xFF0269DE),
          text: Colors.white,
          dim: const Color(0xFFF2F7FF),
          accent: const Color(0xFFFFF0E6),
        ),
    };
  }
}
