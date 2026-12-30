import 'dart:ui';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'core/app_theme.dart';
import 'services/api_service.dart';
import 'services/session_service.dart';
import 'services/theme_service.dart';
import 'services/system_settings_service.dart';
import 'screens/auth_screen.dart';
import 'screens/main_navigation_screen.dart';
import 'screens/activation_screen.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  ThemeService.init();
  runApp(const StartupApp());
  if (kIsWeb && const bool.fromEnvironment('POS_CLIENT_EXPORT')) {
    SemanticsBinding.instance.ensureSemantics();
  }
}

class StartupApp extends StatefulWidget {
  const StartupApp({super.key});
  @override
  State<StartupApp> createState() => _StartupAppState();
}

class _StartupAppState extends State<StartupApp> {
  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handleFieldEnter);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handleFieldEnter);
    super.dispose();
  }

  bool _handleFieldEnter(KeyEvent event) {
    if (event is! KeyDownEvent ||
        (event.logicalKey != LogicalKeyboardKey.enter &&
         event.logicalKey != LogicalKeyboardKey.numpadEnter)) return false;
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isControlPressed || keyboard.isAltPressed || keyboard.isMetaPressed) return false;
    final focus = FocusManager.instance.primaryFocus;
    final field = focus?.context?.findAncestorWidgetOfExactType<EditableText>();
    if (field == null || field.readOnly) return false;
    final multiline = field.maxLines == null || field.maxLines! > 1;
    if (keyboard.isShiftPressed) {
      if (!multiline) return false;
      final controller = field.controller;
      final value = controller.value;
      final selection = value.selection;
      final start = selection.isValid ? selection.start : value.text.length;
      final end = selection.isValid ? selection.end : value.text.length;
      controller.value = value.copyWith(
        text: value.text.replaceRange(start, end, '\n'),
        selection: TextSelection.collapsed(offset: start + 1),
        composing: TextRange.empty,
      );
      return true;
    }
    // Preserve field-specific submit actions such as barcode and login.
    if (field.onSubmitted != null) return false;
    focus?.nextFocus();
    return true;
  }

  late final Future<bool> session = restoreSession();
  bool activationRequired = false;
  Future<bool> restoreSession() async {
    try {
      ApiService.baseUrl = SessionService.serverUrl;
      ApiService.authToken = SessionService.token;
      try {
        SystemSettingsService.apply(await ApiService.businessRequest('/branding'));
      } catch (_) {
        // Older servers can still be used with the default colors.
      }
      final license = await ApiService.businessRequest('/api/license');
      activationRequired = license['active'] != true;
      if (activationRequired) return false;
      return await ApiService.validateSession() != null;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) => FutureBuilder<bool>(
    future: session,
    builder: (context, snapshot) => MyApp(
      isLoggedIn: snapshot.data == true,
      activationRequired: activationRequired,
      loading: snapshot.connectionState != ConnectionState.done,
    ),
  );
}

class AppScrollBehavior extends MaterialScrollBehavior {
  @override
  Set<PointerDeviceKind> get dragDevices => {
    PointerDeviceKind.touch,
    PointerDeviceKind.mouse,
    PointerDeviceKind.trackpad,
  };
}

class MyApp extends StatelessWidget {
  final bool isLoggedIn;
  final bool loading;
  final bool activationRequired;
  const MyApp({
    super.key,
    required this.isLoggedIn,
    this.loading = false,
    this.activationRequired = false,
  });

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<ThemeMode>(
      valueListenable: ThemeService.themeModeNotifier,
      builder: (context, themeMode, _) {
        return ValueListenableBuilder<int>(
          valueListenable: SystemSettingsService.revision,
          builder: (context, _, child) => MaterialApp(
          title: 'نظام الكاشير والمبيعات المتكامل',
          debugShowCheckedModeBanner: false,
          scrollBehavior: AppScrollBehavior(),
          themeMode: AppColors.isDark ? ThemeMode.dark : themeMode,
          theme: AppTheme.lightTheme,
          darkTheme: AppTheme.darkTheme,
          home: loading
              ? const Scaffold(
                  body: Center(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 20),
                        Text(
                          'جارٍ الاتصال بالنظام…',
                          textDirection: TextDirection.rtl,
                        ),
                      ],
                    ),
                  ),
                )
              : activationRequired
              ? const ActivationScreen()
              : isLoggedIn
              ? const MainNavigationScreen()
              : const AuthScreen(),
        ));
      },
    );
  }
}
