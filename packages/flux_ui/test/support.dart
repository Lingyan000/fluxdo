import 'package:flux_ui/flux_ui.dart';
import 'package:flutter/widgets.dart';

Widget progressHost(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: FluxTheme(
      data: testTheme,
      child: Center(child: child),
    ),
  ),
);

const testTheme = FluxThemeData(
  brightness: Brightness.light,
  colors: (
    surface: Color(0xffeeeeee),
    page: Color(0xfff8f9fa),
    blurTint: Color(0xfffafafa),
    inverseSurface: Color(0xff333333),
    onInverseSurface: Color(0xffeeeeee),
    panel: Color(0xffffffff),
    panelHigh: Color(0xffe5e5e5),
    panelHighest: Color(0xffdddddd),
    outline: Color(0xff767676),
    shadow: Color(0xff000000),
    tonal: Color(0xffe2e6ef),
    onTonal: Color(0xff273347),
    foreground: Color(0xff222222),
    secondary: Color(0xff555555),
    border: Color(0xffdddddd),
    accent: Color(0xff111111),
    accentForeground: Color(0xff111111),
    onAccent: Color(0xffffffff),
    selected: Color(0xff003399),
    selectedForeground: Color(0xff003399),
    onSelected: Color(0xffeeeeee),
    inactiveTrack: Color(0xffe2e6ef),
    progress: Color(0xff126393),
    link: Color(0xff0066ff),
    danger: Color(0xffcc0000),
    disabled: Color(0x61222222),
  ),
  text: (
    title: TextStyle(fontSize: 16),
    rowTitle: TextStyle(fontSize: 16),
    body: TextStyle(fontSize: 14),
    label: TextStyle(fontSize: 13),
    detail: TextStyle(fontSize: 12),
  ),
);
