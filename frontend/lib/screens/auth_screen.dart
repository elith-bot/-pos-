import 'package:flutter/material.dart';
import '../core/app_theme.dart';
import '../services/api_service.dart';
import '../services/session_service.dart';
import '../services/theme_service.dart';
import 'main_navigation_screen.dart';
import 'activation_screen.dart';

class AuthScreen extends StatefulWidget {
  const AuthScreen({super.key});

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  bool _isLogin = true;
  bool _isLoading = false;
  bool _cashierLinkOffline = false;
  String? _errorMessage;
  String? _successMessage;

  final _usernameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _fullNameController = TextEditingController();
  final _usernameFocus = FocusNode();
  final _passwordFocus = FocusNode();

  @override
  void dispose() {
    _usernameController.dispose();
    _passwordController.dispose();
    _fullNameController.dispose();
    _usernameFocus.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    final fullName = _fullNameController.text.trim();

    if (username.isEmpty ||
        password.isEmpty ||
        (!_isLogin && fullName.isEmpty)) {
      setState(() {
        _errorMessage = 'يرجى إدخال جميع البيانات المطلوبة';
      });
      return;
    }

    setState(() {
      _isLoading = true;
      _errorMessage = null;
      _successMessage = null;
    });

    if (_isLogin) {
      final res = await ApiService.login(username, password);
      if (mounted) {
        setState(() => _isLoading = false);
        if (res['status'] == 'success' && ApiService.currentUser != null) {
          await SessionService.saveSession(
            ApiService.currentUser!,
            token: ApiService.authToken,
          );
          if (mounted) {
            Navigator.pushReplacement(
              context,
              MaterialPageRoute(builder: (_) => const MainNavigationScreen()),
            );
          }
        } else {
          if (res['code'] == 'license_required') {
            Navigator.pushReplacement(context, MaterialPageRoute(builder: (_) => const ActivationScreen()));
            return;
          }
          setState(() {
            _errorMessage = res['message'] ?? 'فشل تسجيل الدخول';
            _cashierLinkOffline = res['code'] == 'cashier_link_offline';
          });
        }
      }
    } else {
      final res = await ApiService.register(username, password, fullName);
      if (mounted) {
        setState(() => _isLoading = false);
        if (res['status'] == 'success') {
          setState(() {
            _isLogin = true;
            _successMessage =
                'تم إنشاء الحساب كـ "كاشير" بنجاح. يمكنك الآن تسجيل الدخول.';
          });
        } else {
          setState(() {
            _errorMessage = res['message'] ?? 'فشل إنشاء الحساب';
          });
        }
      }
    }
  }

  Future<void> _recoverCashierLink() async {
    final username = _usernameController.text.trim();
    final password = _passwordController.text;
    if (username.isEmpty || password.isEmpty) {
      setState(() => _errorMessage = 'أدخل اسم المستخدم وكلمة المرور لحساب هذا الجهاز.');
      return;
    }
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('فصل ربط الكاشير'),
        content: const Text(
          'تأكد أن البيانات المكتوبة تخص حساباً مخوّلاً على هذا الجهاز. '
          'بعد الفصل ترجع لقاعدة بيانات الجهاز، والأجهزة التابعة تحتاج ربطاً جديداً.',
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(dialog), child: const Text('إلغاء')),
          FilledButton(onPressed: () => Navigator.pop(dialog, true), child: const Text('فصل الربط')),
        ],
      ),
    );
    if (accepted != true || !mounted) return;
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      await ApiService.businessRequest(
        '/api/cashier-link/recover',
        method: 'POST',
        body: {'username': username, 'password': password},
      );
      if (!mounted) return;
      setState(() {
        _cashierLinkOffline = false;
        _successMessage = 'تم فصل الربط. سجل الدخول بحساب هذا الجهاز.';
      });
    } catch (_) {
      if (mounted) setState(() => _errorMessage = ApiService.lastError);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  void _showOtpResetDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('استعادة الحساب'),
        content: const Text(
          'راجع الإدارة لإعادة تعيين كلمة المرور من صفحة الموظفين.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('إغلاق'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: Directionality(
        textDirection: TextDirection.rtl,
        child: Stack(
          children: [
            // Theme toggle button at the top corner
            Positioned(
              top: 20,
              left: 20,
              child: ValueListenableBuilder<ThemeMode>(
                valueListenable: ThemeService.themeModeNotifier,
                builder: (context, mode, _) {
                  final isDark = mode == ThemeMode.dark;
                  return Container(
                    decoration: BoxDecoration(
                      color: AppColors.surface,
                      borderRadius: BorderRadius.circular(12),
                      border: Border.all(color: AppColors.border),
                    ),
                    child: IconButton(
                      icon: Icon(
                        isDark ? Icons.light_mode : Icons.dark_mode_outlined,
                        color: isDark
                            ? const Color(0xFFFBBF24)
                            : AppColors.primaryLight,
                      ),
                      tooltip: isDark
                          ? 'التحويل للوضع النهاري'
                          : 'التحويل للوضع الليلي',
                      onPressed: () {
                        ThemeService.toggleTheme();
                      },
                    ),
                  );
                },
              ),
            ),

            Center(
              child: SingleChildScrollView(
                child: Container(
                  width: 420,
                  padding: const EdgeInsets.all(28),
                  margin: const EdgeInsets.all(20),
                  decoration: BoxDecoration(
                    color: AppColors.surface,
                    borderRadius: BorderRadius.circular(24),
                    boxShadow: [
                      BoxShadow(
                        color: AppColors.cardShadow,
                        blurRadius: 20,
                        spreadRadius: 2,
                      ),
                    ],
                    border: Border.all(color: AppColors.border),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        padding: const EdgeInsets.all(16),
                        decoration: BoxDecoration(
                          color: AppColors.background,
                          shape: BoxShape.circle,
                          border: Border.all(
                            color: AppColors.primaryLight,
                            width: 2,
                          ),
                        ),
                        child: Icon(
                          Icons.storefront,
                          size: 48,
                          color: AppColors.primaryLight,
                        ),
                      ),
                      const SizedBox(height: 16),
                      Text(
                        _isLogin ? 'تسجيل الدخول للنظام' : 'إنشاء حساب جديد',
                        style: TextStyle(
                          color: AppColors.textPrimary,
                          fontSize: AppSizes.fontHuge,
                          fontWeight: FontWeight.bold,
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        _isLogin
                            ? 'أدخل اسم المستخدم وكلمة المرور'
                            : 'سيتم إنشاء الحساب بصفة كاشير افتراضياً',
                        style: TextStyle(
                          color: AppColors.textGray,
                          fontSize: AppSizes.fontMedium,
                        ),
                      ),
                      const SizedBox(height: 20),

                      if (_errorMessage != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.stockLowBg.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _errorMessage!,
                            style: TextStyle(
                              color: AppColors.stockLowText,
                              fontSize: AppSizes.fontMedium,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      if (_isLogin && _cashierLinkOffline)
                        TextButton(
                          onPressed: _isLoading ? null : _recoverCashierLink,
                          child: const Text('فصل الربط بحساب هذا الجهاز'),
                        ),

                      if (_successMessage != null) ...[
                        Container(
                          width: double.infinity,
                          padding: const EdgeInsets.all(10),
                          decoration: BoxDecoration(
                            color: AppColors.stockHighBg.withOpacity(0.5),
                            borderRadius: BorderRadius.circular(10),
                          ),
                          child: Text(
                            _successMessage!,
                            style: TextStyle(
                              color: AppColors.stockHighText,
                              fontSize: AppSizes.fontMedium,
                            ),
                            textAlign: TextAlign.center,
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      if (!_isLogin) ...[
                        TextField(
                          controller: _fullNameController,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) => _usernameFocus.requestFocus(),
                          style: TextStyle(color: AppColors.textPrimary),
                          decoration: InputDecoration(
                            labelText: 'الاسم الكامل',
                            prefixIcon: Icon(
                              Icons.person,
                              color: AppColors.primaryLight,
                            ),
                            labelStyle: TextStyle(color: AppColors.textGray),
                            filled: true,
                            fillColor: AppColors.background,
                            border: OutlineInputBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                        ),
                        const SizedBox(height: 14),
                      ],

                      TextField(
                        controller: _usernameController,
                        focusNode: _usernameFocus,
                        textInputAction: TextInputAction.next,
                        onSubmitted: (_) => _passwordFocus.requestFocus(),
                        style: TextStyle(color: AppColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'اسم المستخدم',
                          prefixIcon: Icon(
                            Icons.account_circle,
                            color: AppColors.primaryLight,
                          ),
                          labelStyle: TextStyle(color: AppColors.textGray),
                          filled: true,
                          fillColor: AppColors.background,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),
                      const SizedBox(height: 14),

                      TextField(
                        controller: _passwordController,
                        focusNode: _passwordFocus,
                        textInputAction: TextInputAction.done,
                        onSubmitted: (_) {
                          if (!_isLoading) _submit();
                        },
                        obscureText: true,
                        style: TextStyle(color: AppColors.textPrimary),
                        decoration: InputDecoration(
                          labelText: 'كلمة المرور',
                          prefixIcon: Icon(
                            Icons.lock,
                            color: AppColors.primaryLight,
                          ),
                          labelStyle: TextStyle(color: AppColors.textGray),
                          filled: true,
                          fillColor: AppColors.background,
                          border: OutlineInputBorder(
                            borderRadius: BorderRadius.circular(12),
                          ),
                        ),
                      ),

                      if (_isLogin) ...[
                        Align(
                          alignment: Alignment.centerLeft,
                          child: TextButton(
                            onPressed: _showOtpResetDialog,
                            child: Text(
                              'نسيت كلمة المرور؟',
                              style: TextStyle(
                                color: AppColors.primaryLight,
                                fontSize: AppSizes.fontNormal,
                              ),
                            ),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),

                      SizedBox(
                        width: double.infinity,
                        height: 48,
                        child: ElevatedButton(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: AppColors.primarySolid,
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(12),
                            ),
                          ),
                          onPressed: _isLoading ? null : _submit,
                          child: _isLoading
                              ? const CircularProgressIndicator(
                                  color: Colors.white,
                                )
                              : Text(
                                  _isLogin ? 'تسجيل الدخول' : 'إنشاء الحساب',
                                  style: const TextStyle(
                                    color: Colors.white,
                                    fontSize: AppSizes.fontHeader,
                                    fontWeight: FontWeight.bold,
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 16),

                      TextButton(
                        onPressed: () {
                          setState(() {
                            _isLogin = true;
                            _successMessage =
                                'إضافة الحسابات تتم بواسطة الإدارة من صفحة الموظفين.';
                            _errorMessage = null;
                          });
                        },
                        child: Text(
                          _isLogin
                              ? 'إنشاء حساب عبر الإدارة'
                              : 'لديك حساب بالفعل؟ سجل دخولك',
                          style: TextStyle(
                            color: AppColors.textGray,
                            fontSize: AppSizes.fontMedium,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
