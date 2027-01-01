import 'package:flutter/material.dart';
import '../services/theme_service.dart';
import '../services/system_settings_service.dart';

Color _brand(String key, Color fallback) {
  final value = (SystemSettingsService.values['branding'] as Map?)?[key];
  if (value is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(value)) return fallback;
  return Color(0xff000000 | int.parse(value.substring(1), radix: 16));
}

double brandOpacity(Map value, String key) {
  final opacity = value['${key}_opacity'];
  return (opacity is num ? opacity.toDouble() : (key == 'primary' ? 14.0 : 100.0))
      .clamp(0.0, 100.0) / 100;
}

class AppColors {
  static const cardHues = [
    Color(0xFF168577),
    Color(0xFF386BC0),
    Color(0xFF8054B8),
    Color(0xFFB77916),
    Color(0xFFB94C70),
    Color(0xFF39824A),
  ];

  static Color cardTint(Color hue) => Color.lerp(
    background, hue, isDark ? .22 : .10,
  )!;

  static Color cardBorder(Color hue) => Color.lerp(
    background, hue, isDark ? .48 : .32,
  )!;

  static Color cardInk(Color hue) => isDark
      ? Color.lerp(hue, Colors.white, .45)!
      : Color.lerp(hue, Colors.black, .18)!;
  static double opacity(String key) => brandOpacity(
    SystemSettingsService.values['branding'] as Map? ?? const {}, key);
  static Color get brandBackground => Color.lerp(Colors.white,
    _brand('background', const Color(0xFFF1F5F9)), opacity('background'))!;
  static bool get isDark => ThemeService.isDark || brandBackground.computeLuminance() < .179;

  // === الخلفيات والأسطح (Backgrounds & Surfaces) ===
  static Color get background => ThemeService.isDark
      ? Color.lerp(brandBackground, Colors.black, .85)! : brandBackground;

  // A light tint keeps text legible while carrying the brand onto every card.
  static Color get surface => Color.lerp(
    background, primarySolid,
    opacity('primary'),
  )!;

  // Large layout panels use the secondary hue independently of product cards.
  static Color get panelSurface => Color.lerp(background,
    _brand('secondary', const Color(0xFF176E65)), opacity('secondary') * .16)!;

  static Color get surfaceVariant => isDark
      ? const Color(0xFF162032)
      : const Color(0xFFF8FAFC); // خلفية فرعية خفيفة

  static Color get border => secondary; // Borders and dividers
  static Color get button => secondary;
  static Color get onButton =>
      button.computeLuminance() > .179 ? Colors.black : Colors.white;
  static Color get selectedSurface => accent;

  // === الألوان الأساسية (Primary Colors) ===
  static Color get primarySolid => _brand('primary', const Color(0xFF0EA5E9));
  static Color get primaryLight => accent; // Interactive icons and selection
  static Color get secondary => Color.lerp(surface,
    _brand('secondary', const Color(0xFF176E65)), opacity('secondary'))!;
  static Color get accent => Color.lerp(surface,
    _brand('accent', const Color(0xFFD6AB67)), opacity('accent'))!;

  // === النصوص (Text Colors) ===
  static Color get textPrimary =>
      isDark ? Colors.white : Colors.black;
  static Color get textWhite => textPrimary; // للتوافق التلقائي مع الكود السابق

  static Color get textSecondary => isDark
      ? Colors.white70
      : Colors.black87;
  static Color get textGray => textSecondary; // للتوافق التلقائي

  static Color get textHint => isDark
      ? Colors.white70
      : Colors.black54;

  static Color get textDialog => isDark
      ? const Color(0xFFCBD5E1)
      : const Color(0xFF1E293B); // نصوص الحوارات

  // === ألوان ثابتة دائماً (Always Fixed) ===
  static const Color alwaysWhite =
      Colors.white; // نصوص الأزرار الملونة (أزرق، أحمر، أخضر)
  static const Color alwaysBlack = Colors.black;

  // === ألوان الحالات (State Colors) ===
  static const Color success = Color(0xFF22C55E); // أرباح، تأكيد، مخزون جيد
  static const Color danger = Color(0xFFEF4444); // حذف، أخطاء، إلغاء
  static const Color warning = Color(0xFFF59E0B); // تعديل، توريد، خصم

  // === ألوان الشارات والمخزون (Badges) ===
  static Color get stockHighBg =>
      isDark ? const Color(0xFF14532D) : const Color(0xFFDCFCE7);
  static Color get stockHighText =>
      isDark ? const Color(0xFF86EFAC) : const Color(0xFF15803D);

  static Color get stockLowBg =>
      isDark ? const Color(0xFF7F1D1D) : const Color(0xFFFEE2E2);
  static Color get stockLowText =>
      isDark ? const Color(0xFFFECACA) : const Color(0xFFB91C1C);

  static Color get historyIcon =>
      isDark ? const Color(0xFF10B981) : const Color(0xFF059669);

  // === الظلال (Shadows) ===
  static Color get cardShadow =>
      isDark ? Colors.black.withOpacity(0.3) : Colors.black.withOpacity(0.06);
}

class BrandHover extends StatefulWidget {
  const BrandHover({super.key, required this.builder});
  final Widget Function(bool hovered) builder;
  @override
  State<BrandHover> createState() => _BrandHoverState();
}

class _BrandHoverState extends State<BrandHover> {
  bool hovered = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => hovered = true),
    onExit: (_) => setState(() => hovered = false),
    child: widget.builder(hovered),
  );
}

class AppSizes {
  // === أحجام الخطوط (Font Sizes) ===
  static const double fontSmall = 14.0;
  static const double fontNormal = 16.0;
  static const double fontMedium = 18.0;
  static const double fontLarge = 20.0;
  static const double fontTitle = 22.0;
  static const double fontHeader = 20.0;

  static const double fontXLarge = 26.0;
  static const double fontXXLarge = 28.0;
  static const double fontHuge = 32.0;

  // === مقاسات الصور والكروت (Dimensions) ===
  static const double productImageHeight = 140.0;
  static const double cardMainAxisExtent = 430.0;

  // === الزوايا (Border Radius) ===
  static const double radiusSmall = 8.0;
  static const double radiusMedium = 12.0;
  static const double radiusLarge = 16.0;
}

class AppTextStyles {
  static TextStyle get header => TextStyle(
    color: AppColors.textPrimary,
    fontWeight: FontWeight.bold,
    fontSize: AppSizes.fontHeader,
  );

  static TextStyle get cardTitle => TextStyle(
    color: AppColors.textPrimary,
    fontWeight: FontWeight.bold,
    fontSize: AppSizes.fontTitle,
  );

  static TextStyle get subText =>
      TextStyle(color: AppColors.textSecondary, fontSize: AppSizes.fontNormal);

  static TextStyle get buttonText => const TextStyle(
    color: AppColors.alwaysWhite,
    fontWeight: FontWeight.bold,
    fontSize: AppSizes.fontLarge,
  );

  static TextStyle get cardButtonText =>
      const TextStyle(fontSize: AppSizes.fontSmall);
}

class AppTheme {
  static ThemeData get darkTheme {
    return ThemeData(
      brightness: Brightness.dark,
      fontFamily: 'NotoSansArabic',
      fontFamilyFallback: const ['Roboto'],
    ).copyWith(
      scaffoldBackgroundColor: AppColors.background,
      cardColor: AppColors.surface,
      dividerColor: AppColors.border,
      colorScheme: ColorScheme.dark(
        primary: AppColors.button,
        onPrimary: AppColors.onButton,
        secondary: AppColors.secondary,
        tertiary: AppColors.accent,
        surface: AppColors.surface,
        error: AppColors.danger,
      ),
      appBarTheme: const AppBarTheme(
        backgroundColor: Color(0xFF101010),
        elevation: 0,
        iconTheme: IconThemeData(color: Colors.white),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true, fillColor: Colors.black,
        labelStyle: TextStyle(color: Colors.white70),
        hintStyle: TextStyle(color: Colors.white70),
      ),
      textSelectionTheme: TextSelectionThemeData(selectionColor: AppColors.accent.withValues(alpha: .3),
        cursorColor: Colors.white, selectionHandleColor: AppColors.accent),
      hoverColor: AppColors.accent.withValues(alpha: .18),
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: WidgetStateProperty.all(true),
        thickness: WidgetStateProperty.all(8.0),
        radius: const Radius.circular(10),
        interactive: true,
      ),
    );
  }

  static ThemeData get lightTheme {
    return ThemeData(
      brightness: Brightness.light,
      fontFamily: 'NotoSansArabic',
      fontFamilyFallback: const ['Roboto'],
    ).copyWith(
      scaffoldBackgroundColor: AppColors.background,
      cardColor: AppColors.surface,
      dividerColor: AppColors.border,
      colorScheme: ColorScheme.light(
        primary: AppColors.button,
        onPrimary: AppColors.onButton,
        secondary: AppColors.secondary,
        tertiary: AppColors.accent,
        surface: AppColors.surface,
        error: AppColors.danger,
      ),
      appBarTheme: AppBarTheme(
        backgroundColor: AppColors.surface,
        elevation: 1,
        iconTheme: const IconThemeData(color: Colors.black),
      ),
      dialogTheme: DialogThemeData(
        backgroundColor: AppColors.surface,
        surfaceTintColor: Colors.transparent,
      ),
      inputDecorationTheme: const InputDecorationTheme(
        filled: true, fillColor: Colors.white,
        labelStyle: TextStyle(color: Colors.black87),
        hintStyle: TextStyle(color: Colors.black54),
      ),
      textSelectionTheme: TextSelectionThemeData(selectionColor: AppColors.accent.withValues(alpha: .3),
        cursorColor: Colors.black, selectionHandleColor: AppColors.accent),
      hoverColor: AppColors.accent.withValues(alpha: .18),
      textButtonTheme: TextButtonThemeData(style: TextButton.styleFrom(foregroundColor: AppColors.textPrimary,
        overlayColor: AppColors.accent.withValues(alpha: .2))),
      outlinedButtonTheme: OutlinedButtonThemeData(style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.textPrimary, side: BorderSide(color: AppColors.border),
        overlayColor: AppColors.accent.withValues(alpha: .2))),
      scrollbarTheme: ScrollbarThemeData(
        thumbVisibility: WidgetStateProperty.all(true),
        thickness: WidgetStateProperty.all(8.0),
        radius: const Radius.circular(10),
        interactive: true,
      ),
    );
  }
}
