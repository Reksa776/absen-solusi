import 'package:material_ui/material_ui.dart';

/// Token warna aplikasi: kanvas putih lembut, hijau operasional, emas lembut.
/// Permukaan putih bersih dengan border tipis dan tanpa bayangan berat.
abstract final class AppColors {
  static const Color surface = Color(0xFFFFFFFF);
  static const Color canvas = Color(0xFFF7F9F8);
  static const Color line = Color(0xFFE2E8E4);
  static const Color tableHead = Color(0xFFF1F5F2);

  // Hijau operasional.
  static const Color primary = Color(0xFF15803D);
  static const Color primaryDark = Color(0xFF166534);
  static const Color emerald = Color(0xFF16A34A);
  static const Color teal = Color(0xFF15803D);
  static const Color green = Color(0xFF16A34A);
  static const Color greenDark = Color(0xFF166534);
  static const Color greenSoft = Color(0xFFDCFCE7);
  static const Color greenLine = Color(0xFFBBF7D0);

  // Aksen coral/merah untuk Presensi Keluar.
  static const Color crimson = Color(0xFFD32F2F);
  static const Color coralEnd = Color(0xFFE11D48);
  static const Color coralSoft = Color(0xFFFDECEC);

  // Emas lembut untuk badge waktu.
  static const Color gold = Color(0xFFEAB308);
  static const Color yellow = Color(0xFFEAB308);
  static const Color amber = Color(0xFFF59E0B);
  static const Color yellowSoft = Color(0xFFFEF9C3);
  static const Color yellowLine = Color(0xFFFDE68A);
  static const Color yellowInk = Color(0xFF92400E);

  // Tint menu aksi cepat.
  static const Color peachSoft = Color(0xFFFFF1E6);
  static const Color peachInk = Color(0xFFC2410C);
  static const Color tealSoft = Color(0xFFE3F5EF);
  static const Color tealInk = Color(0xFF0F6E56);
  static const Color indigoSoft = Color(0xFFEEF0FF);
  static const Color indigoInk = Color(0xFF4F46E5);

  static const Color ink = Color(0xFF0F172A);
  static const Color muted = Color(0xFF475569);
  static const Color danger = Color(0xFFDC2626);
  static const Color dangerSoft = Color(0xFFFEECEC);
}

const List<FontFeature> tabularFigures = [FontFeature.tabularFigures()];

ThemeData buildAppTheme() {
  final scheme = ColorScheme.fromSeed(seedColor: AppColors.primary).copyWith(
    primary: AppColors.primary,
    onPrimary: Colors.white,
    primaryContainer: AppColors.greenSoft,
    onPrimaryContainer: AppColors.primaryDark,
    secondary: AppColors.gold,
    onSecondary: AppColors.yellowInk,
    secondaryContainer: AppColors.yellowSoft,
    onSecondaryContainer: AppColors.yellowInk,
    surface: AppColors.surface,
    onSurface: AppColors.ink,
    onSurfaceVariant: AppColors.muted,
    outline: AppColors.line,
    outlineVariant: AppColors.line,
    error: AppColors.danger,
    surfaceContainerHighest: AppColors.tableHead,
  );

  final base = ThemeData(colorScheme: scheme, useMaterial3: true);
  // tabularFigures di level tema: setiap digit (jam, GPS, kuota, nominal)
  // rata lebar tanpa perlu diulang di tiap widget.
  final text = base.textTheme
      .apply(bodyColor: AppColors.ink, displayColor: AppColors.ink)
      .apply(fontFeatures: tabularFigures);

  OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
    borderRadius: BorderRadius.circular(16),
    borderSide: BorderSide(color: color, width: width),
  );

  return base.copyWith(
    scaffoldBackgroundColor: Colors.transparent,
    textTheme: text.copyWith(
      headlineMedium: text.headlineMedium?.copyWith(
        fontSize: 28,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.6,
      ),
      headlineSmall: text.headlineSmall?.copyWith(
        fontSize: 22,
        fontWeight: FontWeight.w800,
        letterSpacing: -0.4,
      ),
      titleLarge: text.titleLarge?.copyWith(
        fontSize: 18,
        fontWeight: FontWeight.w700,
      ),
      titleMedium: text.titleMedium?.copyWith(
        fontSize: 15,
        fontWeight: FontWeight.w700,
      ),
      titleSmall: text.titleSmall?.copyWith(
        fontSize: 13,
        fontWeight: FontWeight.w700,
      ),
      bodyMedium: text.bodyMedium?.copyWith(fontSize: 14, color: AppColors.ink),
      bodySmall: text.bodySmall?.copyWith(fontSize: 12, color: AppColors.muted),
      labelLarge: text.labelLarge?.copyWith(
        fontSize: 14,
        fontWeight: FontWeight.w700,
        letterSpacing: 0,
      ),
      labelSmall: text.labelSmall?.copyWith(
        fontSize: 10,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
        color: AppColors.muted,
        fontFeatures: tabularFigures,
      ),
    ),
    appBarTheme: const AppBarTheme(
      backgroundColor: Colors.transparent,
      foregroundColor: AppColors.ink,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      titleTextStyle: TextStyle(
        fontSize: 16,
        fontWeight: FontWeight.w700,
        color: AppColors.ink,
        letterSpacing: -0.2,
      ),
      iconTheme: IconThemeData(color: AppColors.ink, size: 22),
      actionsIconTheme: IconThemeData(color: AppColors.ink, size: 22),
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AppColors.surface,
      indicatorColor: AppColors.greenSoft,
      elevation: 0,
      height: 76,
      labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
      indicatorShape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(999),
      ),
      labelTextStyle: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          letterSpacing: 0.1,
          color: selected ? AppColors.primaryDark : AppColors.muted,
        );
      }),
      iconTheme: WidgetStateProperty.resolveWith((states) {
        final selected = states.contains(WidgetState.selected);
        return IconThemeData(
          size: 24,
          color: selected ? AppColors.primary : AppColors.muted,
        );
      }),
    ),
    cardTheme: CardThemeData(
      color: AppColors.surface,
      elevation: 1,
      margin: EdgeInsets.zero,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(18),
        side: const BorderSide(color: AppColors.line),
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(20),
        side: const BorderSide(color: AppColors.line),
      ),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      showDragHandle: true,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
        disabledBackgroundColor: AppColors.line,
        disabledForegroundColor: AppColors.muted,
        minimumSize: const Size.fromHeight(50),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 15, fontWeight: FontWeight.w700),
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        foregroundColor: AppColors.ink,
        side: const BorderSide(color: AppColors.line),
        minimumSize: const Size.fromHeight(48),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
        textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w700),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.primaryDark,
        textStyle: const TextStyle(fontSize: 13, fontWeight: FontWeight.w700),
      ),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surface,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 17),
      labelStyle: const TextStyle(
        color: AppColors.muted,
        fontWeight: FontWeight.w500,
      ),
      hintStyle: const TextStyle(
        color: AppColors.muted,
        fontWeight: FontWeight.w400,
      ),
      prefixIconColor: AppColors.muted,
      suffixIconColor: AppColors.muted,
      border: border(AppColors.line, 1),
      enabledBorder: border(AppColors.line, 1),
      focusedBorder: border(AppColors.primary, 1.6),
      errorBorder: border(AppColors.danger, 1),
      focusedErrorBorder: border(AppColors.danger, 1.6),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.line,
      thickness: 1,
      space: 1,
    ),
    snackBarTheme: SnackBarThemeData(
      backgroundColor: AppColors.ink,
      contentTextStyle: const TextStyle(color: Colors.white, fontSize: 13),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.primary,
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.primary
            : Colors.transparent,
      ),
      side: const BorderSide(color: AppColors.muted, width: 1.4),
    ),
  );
}
