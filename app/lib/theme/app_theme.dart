import 'package:material_ui/material_ui.dart';

/// 简约蓝白粉风格的调色板（浅色 / 深色两套）。
///
/// 蓝色用于主操作、激活项与进度；粉色只用于「正在播放 / 已选中 / 状态徽标」等强调；
/// 其余由白色画布和浅灰蓝面板承担。
class AppPalette extends ThemeExtension<AppPalette> {
  const AppPalette({
    required this.bg,
    required this.panel,
    required this.panel2,
    required this.ink,
    required this.ink2,
    required this.ink3,
    required this.line,
    required this.lineStrong,
    required this.track,
    required this.blue,
    required this.blueText,
    required this.blueSoft,
    required this.blueSoft2,
    required this.pink,
    required this.pinkText,
    required this.pinkSoft,
    required this.pinkSoft2,
    required this.pinkSoft3,
    required this.jade,
    required this.jadeSoft,
    required this.danger,
    required this.dangerSoft,
    required this.warning,
    required this.warningSoft,
    required this.sidebarBg,
    required this.btnSoftBg,
    required this.btnSoftBorder,
    required this.btnSoftInk,
    required this.segActive,
    required this.coverBgs,
    required this.coverInks,
    required this.skyTop,
    required this.skyBottom,
    required this.sun,
    required this.vChar,
  });

  final Color bg;
  final Color panel;
  final Color panel2;
  final Color ink;
  final Color ink2;
  final Color ink3;
  final Color line;
  final Color lineStrong;
  final Color track;
  final Color blue;
  final Color blueText;
  final Color blueSoft;
  final Color blueSoft2;
  final Color pink;
  final Color pinkText;
  final Color pinkSoft;
  final Color pinkSoft2;
  final Color pinkSoft3;
  final Color jade;
  final Color jadeSoft;
  final Color danger;
  final Color dangerSoft;
  final Color warning;
  final Color warningSoft;
  final Color sidebarBg;
  final Color btnSoftBg;
  final Color btnSoftBorder;
  final Color btnSoftInk;
  final Color segActive;
  final List<Color> coverBgs;
  final List<Color> coverInks;
  final Color skyTop;
  final Color skyBottom;
  final Color sun;
  final Color vChar;

  static AppPalette of(BuildContext context) {
    final theme = Theme.of(context);
    return theme.extension<AppPalette>() ??
        (theme.brightness == Brightness.dark ? AppPalette.dark() : AppPalette.light());
  }

  ({Color background, Color foreground}) coverFor(int index) {
    final i = index.abs() % coverBgs.length;
    return (background: coverBgs[i], foreground: coverInks[i]);
  }

  factory AppPalette.light() => const AppPalette(
    bg: Color(0xFFFFFFFF),
    panel: Color(0xFFF6F8FB),
    panel2: Color(0xFFEDF1F6),
    ink: Color(0xFF111827),
    ink2: Color(0xFF4B5563),
    ink3: Color(0xFF6B7280),
    line: Color(0xFFE8ECF2),
    lineStrong: Color(0xFFD5DBE3),
    track: Color(0xFFE3E8EF),
    blue: Color(0xFF2563EB),
    blueText: Color(0xFF1D4ED8),
    blueSoft: Color(0xFFEAF2FE),
    blueSoft2: Color(0xFFEFF6FF),
    pink: Color(0xFFEC4899),
    pinkText: Color(0xFFBE185D),
    pinkSoft: Color(0xFFFDF2F8),
    pinkSoft2: Color(0xFFFFF9FC),
    pinkSoft3: Color(0xFFFCE7F3),
    jade: Color(0xFF0B7350),
    jadeSoft: Color(0xFFE7F6EF),
    danger: Color(0xFFDC2626),
    dangerSoft: Color(0xFFFDECEC),
    warning: Color(0xFFB45309),
    warningSoft: Color(0xFFFEF3E2),
    sidebarBg: Color(0xFFFAFBFD),
    btnSoftBg: Color(0xFFFFFFFF),
    btnSoftBorder: Color(0xFFDDE2EA),
    btnSoftInk: Color(0xFF374151),
    segActive: Color(0xFFFFFFFF),
    coverBgs: [
      Color(0xFFFEF3E2),
      Color(0xFFE8F0FE),
      Color(0xFFE6F7F1),
      Color(0xFFFDECE8),
      Color(0xFFE6F6FA),
      Color(0xFFFCE7F3),
      Color(0xFFFFEEE0),
    ],
    coverInks: [
      Color(0xFFB45309),
      Color(0xFF2563EB),
      Color(0xFF0F8A5F),
      Color(0xFFC2410C),
      Color(0xFF0E7490),
      Color(0xFFBE185D),
      Color(0xFFC2410C),
    ],
    skyTop: Color(0xFFD6EBFF),
    skyBottom: Color(0xFFFFE1EC),
    sun: Color(0xFFFFD166),
    vChar: Color(0xFF1F2937),
  );

  factory AppPalette.dark() => const AppPalette(
    bg: Color(0xFF0E1218),
    panel: Color(0xFF161B23),
    panel2: Color(0xFF1D232D),
    ink: Color(0xFFF3F5F8),
    ink2: Color(0xFFC5CCD7),
    ink3: Color(0xFF98A3B3),
    line: Color(0xFF242B36),
    lineStrong: Color(0xFF323B49),
    track: Color(0xFF2A3340),
    blue: Color(0xFF2563EB),
    blueText: Color(0xFF7DB4FF),
    blueSoft: Color(0xFF1A2B46),
    blueSoft2: Color(0xFF15233A),
    pink: Color(0xFFEC4899),
    pinkText: Color(0xFFF9A8D4),
    pinkSoft: Color(0xFF2A1924),
    pinkSoft2: Color(0xFF1F161C),
    pinkSoft3: Color(0xFF3A2030),
    jade: Color(0xFF4ADE9E),
    jadeSoft: Color(0xFF12291F),
    danger: Color(0xFFF87171),
    dangerSoft: Color(0xFF2E1618),
    warning: Color(0xFFF5C06B),
    warningSoft: Color(0xFF2A2418),
    sidebarBg: Color(0xFF0B0E13),
    btnSoftBg: Color(0xFF1B212B),
    btnSoftBorder: Color(0xFF2F3846),
    btnSoftInk: Color(0xFFE5EAF1),
    segActive: Color(0xFF232B36),
    coverBgs: [
      Color(0xFF2A2418),
      Color(0xFF1A2942),
      Color(0xFF132A24),
      Color(0xFF30201C),
      Color(0xFF122A31),
      Color(0xFF2E1B28),
      Color(0xFF2E2418),
    ],
    coverInks: [
      Color(0xFFF5C06B),
      Color(0xFF7DB4FF),
      Color(0xFF5EE0B0),
      Color(0xFFFF9A85),
      Color(0xFF67D7EE),
      Color(0xFFF9A8D4),
      Color(0xFFFBBF6B),
    ],
    skyTop: Color(0xFFD6EBFF),
    skyBottom: Color(0xFFFFE1EC),
    sun: Color(0xFFFFD166),
    vChar: Color(0xFF1F2937),
  );

  @override
  AppPalette copyWith({
    Color? bg,
    Color? panel,
    Color? panel2,
    Color? ink,
    Color? ink2,
    Color? ink3,
    Color? line,
    Color? lineStrong,
    Color? track,
    Color? blue,
    Color? blueText,
    Color? blueSoft,
    Color? blueSoft2,
    Color? pink,
    Color? pinkText,
    Color? pinkSoft,
    Color? pinkSoft2,
    Color? pinkSoft3,
    Color? jade,
    Color? jadeSoft,
    Color? danger,
    Color? dangerSoft,
    Color? warning,
    Color? warningSoft,
    Color? sidebarBg,
    Color? btnSoftBg,
    Color? btnSoftBorder,
    Color? btnSoftInk,
    Color? segActive,
    List<Color>? coverBgs,
    List<Color>? coverInks,
    Color? skyTop,
    Color? skyBottom,
    Color? sun,
    Color? vChar,
  }) {
    return AppPalette(
      bg: bg ?? this.bg,
      panel: panel ?? this.panel,
      panel2: panel2 ?? this.panel2,
      ink: ink ?? this.ink,
      ink2: ink2 ?? this.ink2,
      ink3: ink3 ?? this.ink3,
      line: line ?? this.line,
      lineStrong: lineStrong ?? this.lineStrong,
      track: track ?? this.track,
      blue: blue ?? this.blue,
      blueText: blueText ?? this.blueText,
      blueSoft: blueSoft ?? this.blueSoft,
      blueSoft2: blueSoft2 ?? this.blueSoft2,
      pink: pink ?? this.pink,
      pinkText: pinkText ?? this.pinkText,
      pinkSoft: pinkSoft ?? this.pinkSoft,
      pinkSoft2: pinkSoft2 ?? this.pinkSoft2,
      pinkSoft3: pinkSoft3 ?? this.pinkSoft3,
      jade: jade ?? this.jade,
      jadeSoft: jadeSoft ?? this.jadeSoft,
      danger: danger ?? this.danger,
      dangerSoft: dangerSoft ?? this.dangerSoft,
      warning: warning ?? this.warning,
      warningSoft: warningSoft ?? this.warningSoft,
      sidebarBg: sidebarBg ?? this.sidebarBg,
      btnSoftBg: btnSoftBg ?? this.btnSoftBg,
      btnSoftBorder: btnSoftBorder ?? this.btnSoftBorder,
      btnSoftInk: btnSoftInk ?? this.btnSoftInk,
      segActive: segActive ?? this.segActive,
      coverBgs: coverBgs ?? this.coverBgs,
      coverInks: coverInks ?? this.coverInks,
      skyTop: skyTop ?? this.skyTop,
      skyBottom: skyBottom ?? this.skyBottom,
      sun: sun ?? this.sun,
      vChar: vChar ?? this.vChar,
    );
  }

  @override
  AppPalette lerp(covariant ThemeExtension<AppPalette>? other, double t) {
    if (other is! AppPalette) return this;
    return t < 0.5 ? this : other;
  }
}

ThemeData buildAppTheme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final p = dark ? AppPalette.dark() : AppPalette.light();
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.blue,
    onPrimary: Colors.white,
    primaryContainer: p.blueSoft,
    onPrimaryContainer: p.blueText,
    secondary: p.pink,
    onSecondary: Colors.white,
    secondaryContainer: p.pinkSoft3,
    onSecondaryContainer: p.pinkText,
    tertiary: p.blue,
    onTertiary: Colors.white,
    tertiaryContainer: p.blueSoft2,
    onTertiaryContainer: p.blueText,
    error: p.danger,
    onError: Colors.white,
    errorContainer: p.dangerSoft,
    onErrorContainer: dark ? const Color(0xFFFCA5A5) : const Color(0xFFB91C1C),
    surface: p.bg,
    onSurface: p.ink,
    onSurfaceVariant: p.ink3,
    surfaceContainerLowest: p.bg,
    surfaceContainerLow: p.panel,
    surfaceContainer: p.panel,
    surfaceContainerHigh: p.bg,
    surfaceContainerHighest: p.panel2,
    outline: p.lineStrong,
    outlineVariant: p.line,
    inverseSurface: p.ink,
    onInverseSurface: p.bg,
    surfaceTint: Colors.transparent,
    shadow: Colors.black,
    scrim: Colors.black,
  );
  // 显式指定中文字体：不指定时 Flutter 会自行回退到黑体/Noto 等字体，
  // 与系统界面不一致且中文粗细观感异常。
  final base = ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    visualDensity: VisualDensity.compact,
    fontFamily: 'Microsoft YaHei UI',
    fontFamilyFallback: const <String>['Microsoft YaHei', 'Segoe UI', 'sans-serif'],
  );
  final text = base.textTheme.apply(bodyColor: p.ink, displayColor: p.ink);
  final textTheme = text.copyWith(
    headlineSmall: text.headlineSmall?.copyWith(
      fontSize: 26,
      fontWeight: FontWeight.w700,
      letterSpacing: -0.3,
      height: 1.25,
    ),
    titleLarge: text.titleLarge?.copyWith(fontSize: 18, fontWeight: FontWeight.w700),
    titleMedium: text.titleMedium?.copyWith(fontSize: 16, fontWeight: FontWeight.w600),
    titleSmall: text.titleSmall?.copyWith(fontSize: 14, fontWeight: FontWeight.w600),
    bodyLarge: text.bodyLarge?.copyWith(fontSize: 14),
    bodyMedium: text.bodyMedium?.copyWith(fontSize: 13, height: 1.5),
    bodySmall: text.bodySmall?.copyWith(fontSize: 12, color: p.ink3),
    labelLarge: text.labelLarge?.copyWith(fontSize: 13, fontWeight: FontWeight.w600),
    labelMedium: text.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w600),
    labelSmall: text.labelSmall?.copyWith(fontSize: 11, fontWeight: FontWeight.w500),
  );
  final buttonText = textTheme.labelLarge;
  final pill = const StadiumBorder();

  return base.copyWith(
    scaffoldBackgroundColor: p.bg,
    canvasColor: p.bg,
    textTheme: textTheme,
    extensions: <ThemeExtension<dynamic>>[p],
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: p.panel,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 13),
      hintStyle: textTheme.bodyMedium?.copyWith(fontSize: 13.5, color: p.ink3),
      prefixIconColor: p.ink3,
      suffixIconColor: p.ink3,
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      disabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide.none,
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: p.blue, width: 1.5),
      ),
      errorBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(12),
        borderSide: BorderSide(color: p.danger),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
        backgroundColor: p.blue,
        foregroundColor: Colors.white,
        disabledBackgroundColor: p.panel2,
        disabledForegroundColor: p.ink3,
        shape: pill,
        textStyle: buttonText,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 42),
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
        backgroundColor: p.btnSoftBg,
        foregroundColor: p.btnSoftInk,
        disabledForegroundColor: p.ink3,
        side: BorderSide(color: p.btnSoftBorder),
        shape: pill,
        textStyle: buttonText,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 34),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        foregroundColor: p.blueText,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
        textStyle: buttonText,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(p.ink2),
        overlayColor: WidgetStatePropertyAll(p.panel2),
        shape: const WidgetStatePropertyAll(
          RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(8))),
        ),
      ),
    ),
    cardTheme: CardThemeData(
      elevation: 0,
      color: p.panel,
      margin: EdgeInsets.zero,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
    ),
    chipTheme: ChipThemeData(
      shape: pill,
      side: BorderSide.none,
      backgroundColor: p.panel,
      selectedColor: p.blue,
      disabledColor: p.panel,
      showCheckmark: false,
      elevation: 0,
      pressElevation: 0,
      labelStyle: textTheme.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w500, color: p.ink2),
      secondaryLabelStyle: textTheme.labelMedium?.copyWith(fontSize: 12, fontWeight: FontWeight.w600, color: Colors.white),
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
    ),
    dividerTheme: DividerThemeData(color: p.line, thickness: 1, space: 1),
    dialogTheme: DialogThemeData(
      backgroundColor: p.bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      titleTextStyle: textTheme.titleMedium?.copyWith(fontSize: 17, fontWeight: FontWeight.w600, color: p.ink),
      contentTextStyle: textTheme.bodyMedium?.copyWith(fontSize: 13.5, color: p.ink2, height: 1.6),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.ink,
      contentTextStyle: textTheme.bodyMedium?.copyWith(color: p.bg),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      elevation: 2,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: dark ? const Color(0xFF2B3442) : const Color(0xFF1F2937),
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: const TextStyle(color: Colors.white, fontSize: 12),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: p.blue,
      linearTrackColor: p.track,
      linearMinHeight: 6,
      borderRadius: BorderRadius.circular(999),
    ),
    sliderTheme: SliderThemeData(
      trackHeight: 4,
      activeTrackColor: p.pink,
      inactiveTrackColor: p.track,
      thumbColor: p.pink,
      overlayColor: p.pink.withValues(alpha: 0.12),
      thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 6),
      overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
    ),
    scrollbarTheme: ScrollbarThemeData(
      thickness: WidgetStateProperty.all(6),
      radius: const Radius.circular(999),
      thumbColor: WidgetStateProperty.all(p.lineStrong),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(5)),
      side: BorderSide(color: p.lineStrong, width: 1.5),
      fillColor: WidgetStateProperty.resolveWith((states) {
        if (states.contains(WidgetState.selected)) return p.pink;
        if (states.contains(WidgetState.disabled)) return p.panel2;
        return p.bg;
      }),
      checkColor: const WidgetStatePropertyAll(Colors.white),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
      visualDensity: const VisualDensity(horizontal: -1, vertical: -1),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: const WidgetStatePropertyAll(Colors.white),
      trackColor: WidgetStateProperty.resolveWith((states) {
        return states.contains(WidgetState.selected) ? p.blue : p.lineStrong;
      }),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: p.ink3,
      titleTextStyle: textTheme.bodyLarge?.copyWith(fontSize: 13.5, fontWeight: FontWeight.w600, color: p.ink),
      subtitleTextStyle: textTheme.bodySmall?.copyWith(fontSize: 12, color: p.ink3),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: p.bg,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
  );
}

/// 取标题首字符作为封面字母。
String monogramOf(String text, {String fallback = '♪'}) {
  final trimmed = text.trim();
  if (trimmed.isEmpty) return fallback;
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

/// 列表与播放条里使用的浅色字母封面。
class CoverTile extends StatelessWidget {
  const CoverTile({
    super.key,
    required this.label,
    required this.background,
    required this.foreground,
    this.size = 42,
    this.radius = 11,
    this.fontSize,
  });

  final String label;
  final Color background;
  final Color foreground;
  final double size;
  final double radius;
  final double? fontSize;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        color: background,
        borderRadius: BorderRadius.circular(radius),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: fontSize ?? size * 0.43,
          fontWeight: FontWeight.w700,
          color: foreground,
          height: 1,
        ),
      ),
    );
  }
}
