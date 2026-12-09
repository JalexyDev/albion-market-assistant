import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const background = Color(0xffecd0ae);
const panel = Color(0xffe6c39e);
const paperLight = Color(0xfff4dbc0);
const paperInset = Color(0xfff7e5cc);
const paperEdge = Color(0xffd5ac83);
const warmBorder = Color(0xff9c6c49);
const accentInk = Color(0xff633723);
const ink = Color(0xff332117);
const muted = Color(0xff583d2b);
const positiveInk = Color(0xff2e491b);
const negativeInk = Color(0xff7c252c);
const burgundy = Color(0xff752d32);
const leather = Color(0xff38261e);
const brass = Color(0xffd6a96c);
const cream = Color(0xffffebce);
const _overlayShadow = Color(0x6638261e);
const formControlHeight = 48.0;

const controlShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(6)),
);
const panelShape = RoundedRectangleBorder(
  borderRadius: BorderRadius.all(Radius.circular(9)),
  side: BorderSide(color: warmBorder),
);
const fieldBorder = OutlineInputBorder(
  borderRadius: BorderRadius.all(Radius.circular(6)),
  borderSide: BorderSide(color: warmBorder),
);
const _scheme = ColorScheme.light(
  primary: burgundy,
  onPrimary: cream,
  primaryContainer: Color(0xffeec4a0),
  onPrimaryContainer: Color(0xff462018),
  secondary: accentInk,
  onSecondary: cream,
  secondaryContainer: Color(0xffe7bc8e),
  onSecondaryContainer: ink,
  error: negativeInk,
  onError: cream,
  errorContainer: Color(0xfff4c8b2),
  onErrorContainer: Color(0xff632027),
  surface: panel,
  onSurface: ink,
  onSurfaceVariant: muted,
  surfaceContainerLowest: paperInset,
  surfaceContainerLow: Color(0xfff2d5b5),
  surfaceContainer: background,
  surfaceContainerHigh: paperLight,
  surfaceContainerHighest: paperEdge,
  surfaceTint: Colors.transparent,
  outline: warmBorder,
  outlineVariant: Color(0xffbd946d),
  inverseSurface: leather,
  onInverseSurface: cream,
  inversePrimary: Color(0xffffcf9d),
);

ThemeData marketTheme() {
  final base = ThemeData.from(colorScheme: _scheme, useMaterial3: true);
  return base.copyWith(
    scaffoldBackgroundColor: background,
    canvasColor: paperInset,
    dividerColor: _scheme.outlineVariant,
    appBarTheme: AppBarTheme(
      backgroundColor: leather,
      foregroundColor: cream,
      elevation: 0,
      scrolledUnderElevation: 0,
      surfaceTintColor: Colors.transparent,
      shape: const Border(bottom: BorderSide(color: brass, width: 2)),
      titleTextStyle: base.textTheme.titleLarge?.copyWith(
        color: cream,
        fontWeight: FontWeight.w700,
      ),
      systemOverlayStyle: const SystemUiOverlayStyle(
        statusBarColor: leather,
        statusBarIconBrightness: Brightness.light,
        statusBarBrightness: Brightness.dark,
        systemNavigationBarColor: paperEdge,
        systemNavigationBarIconBrightness: Brightness.dark,
      ),
    ),
    navigationRailTheme: const NavigationRailThemeData(
      backgroundColor: paperEdge,
      indicatorColor: burgundy,
      indicatorShape: controlShape,
      selectedIconTheme: IconThemeData(color: cream),
      unselectedIconTheme: IconThemeData(color: accentInk),
      selectedLabelTextStyle:
          TextStyle(color: burgundy, fontWeight: FontWeight.w700),
      unselectedLabelTextStyle:
          TextStyle(color: ink, fontWeight: FontWeight.w500),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: panel,
      elevation: 0,
      surfaceTintColor: Colors.transparent,
      indicatorColor: burgundy,
      indicatorShape: controlShape,
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected) ? cream : accentInk,
        ),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          color: ink,
          fontWeight: states.contains(WidgetState.selected)
              ? FontWeight.w700
              : FontWeight.w500,
        ),
      ),
    ),
    filledButtonTheme: const FilledButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(controlShape)),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        backgroundColor: paperInset,
        foregroundColor: accentInk,
        side: const BorderSide(color: warmBorder),
        shape: controlShape,
      ),
    ),
    segmentedButtonTheme: const SegmentedButtonThemeData(
      style: ButtonStyle(shape: WidgetStatePropertyAll(controlShape)),
    ),
    chipTheme: base.chipTheme.copyWith(
      shape: controlShape,
      backgroundColor: paperInset,
      selectedColor: _scheme.secondaryContainer,
      secondarySelectedColor: _scheme.secondaryContainer,
      side: const BorderSide(color: warmBorder),
      checkmarkColor: accentInk,
      color: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.disabled)) return background;
        if (states.contains(WidgetState.selected))
          return _scheme.secondaryContainer;
        return paperInset;
      }),
    ),
    inputDecorationTheme: const InputDecorationTheme(
      filled: true,
      fillColor: paperInset,
      border: fieldBorder,
      enabledBorder: fieldBorder,
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.all(Radius.circular(6)),
        borderSide: BorderSide(color: burgundy, width: 2),
      ),
      contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 12),
      constraints: BoxConstraints(minHeight: formControlHeight),
    ),
    dialogTheme: const DialogThemeData(
      backgroundColor: panel,
      elevation: 4,
      shadowColor: _overlayShadow,
      surfaceTintColor: Colors.transparent,
      insetPadding: EdgeInsets.symmetric(horizontal: 16, vertical: 18),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.all(Radius.circular(10)),
        side: BorderSide(color: warmBorder, width: 2),
      ),
    ),
    datePickerTheme: DatePickerThemeData(
      backgroundColor: panel,
      elevation: 4,
      shadowColor: _overlayShadow,
      rangePickerBackgroundColor: paperLight,
      rangePickerElevation: 4,
      rangePickerShadowColor: _overlayShadow,
      rangePickerHeaderBackgroundColor: leather,
      rangePickerHeaderForegroundColor: cream,
      rangeSelectionBackgroundColor: _scheme.secondaryContainer,
      shape: panelShape,
    ),
    listTileTheme: const ListTileThemeData(
      selectedColor: burgundy,
      selectedTileColor: Color(0xffeed1ae),
      shape: controlShape,
    ),
    tooltipTheme: const TooltipThemeData(
      decoration: ShapeDecoration(color: leather, shape: controlShape),
      textStyle: TextStyle(color: cream, fontSize: 12),
    ),
  );
}
