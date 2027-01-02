import 'dart:convert';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:file_selector/file_selector.dart';
import 'package:flutter/material.dart';
import '../services/system_settings_service.dart';
import 'brand_color_picker.dart';

const defaultBranding = <String, dynamic>{
  'primary': '#0EA5E9',
  'secondary': '#176E65',
  'accent': '#D6AB67',
  'background': '#F1F5F9',
  'logo': '',
  'app_icon': '',
  'primary_opacity': 14,
  'secondary_opacity': 100,
  'accent_opacity': 100,
  'background_opacity': 100,
};
const brandLabels = {
  'primary': 'اللون الأساسي',
  'secondary': 'اللون الثانوي',
  'accent': 'لون التمييز',
  'background': 'الخلفية',
};

Color brandColor(dynamic hex, Color fallback) {
  if (hex is! String || !RegExp(r'^#[0-9a-fA-F]{6}$').hasMatch(hex))
    return fallback;
  return Color(0xff000000 | int.parse(hex.substring(1), radix: 16));
}

class BusinessLogo extends StatelessWidget {
  const BusinessLogo({super.key, this.size = 48});
  final double size;
  @override
  Widget build(BuildContext context) {
    final logo = (SystemSettingsService.values['branding'] as Map?)?['logo'];
    if (logo is String && logo.isNotEmpty) {
      try {
        return Image.memory(
          base64Decode(logo),
          width: size,
          height: size,
          fit: BoxFit.contain,
        );
      } catch (_) {}
    }
    return Icon(
      Icons.storefront,
      size: size,
      color: Theme.of(context).colorScheme.primary,
    );
  }
}

class BrandingEditor extends StatefulWidget {
  const BrandingEditor({
    super.key,
    required this.value,
    required this.onChanged,
    this.showLogoColorChoice = false,
  });
  final Map<String, dynamic> value;
  final ValueChanged<Map<String, dynamic>> onChanged;
  final bool showLogoColorChoice;
  @override
  State<BrandingEditor> createState() => _BrandingEditorState();
}

class _BrandingEditorState extends State<BrandingEditor> {
  String? error;
  bool useLogoColors = false;
  Map<String, dynamic> get current => {...defaultBranding, ...widget.value};
  void update(Map<String, dynamic> value) {
    if (!mounted) return;
    setState(() => error = null);
    widget.onChanged(value);
  }

  Future<void> image(String key) async {
    try {
      final file = await openFile(
        acceptedTypeGroups: [
          const XTypeGroup(
            label: 'PNG / JPG',
            extensions: ['png', 'jpg', 'jpeg'],
          ),
        ],
      );
      if (file == null) return;
      final bytes = await file.readAsBytes();
      final codec = await ui.instantiateImageCodec(bytes, targetWidth: 64, targetHeight: 64);
      final frame = await codec.getNextFrame();
      frame.image.dispose();
      codec.dispose();
      final next = {...current, key: base64Encode(bytes)};
      if (key == 'logo' && widget.showLogoColorChoice && useLogoColors) {
        next.addAll(await _colorsFromBytes(bytes));
      }
      update(next);
    } catch (e) {
      if (mounted)
        setState(
          () => error = e is FormatException ? e.message : 'تعذر قراءة الصورة',
        );
    }
  }

  Future<void> pickColor(String key) async {
    final result = await showDialog<({String hex, int opacity})>(
      context: context,
      builder: (_) => BrandColorPicker(
        title: brandLabels[key]!,
        initialColor: brandColor(current[key], Colors.blue),
        initialOpacity: (current['${key}_opacity'] as num).toDouble().clamp(
          0.0,
          100.0,
        ),
      ),
    );
    if (result != null && mounted)
      update({...current, key: result.hex, '${key}_opacity': result.opacity});
  }

  Future<void> extract() async {
    try {
      final bytes = base64Decode(current['logo'] as String);
      update({...current, ...await _colorsFromBytes(bytes)});
    } catch (_) {
      if (mounted) setState(() => error = 'تعذر استخراج الألوان');
    }
  }

  Future<Map<String, String>> _colorsFromBytes(Uint8List bytes) async {
    final codec = await ui.instantiateImageCodec(bytes, targetWidth: 48, targetHeight: 48);
    final frame = await codec.getNextFrame();
    final data = await frame.image.toByteData(
      format: ui.ImageByteFormat.rawRgba,
    );
    frame.image.dispose();
    codec.dispose();
    if (data == null) return const {};
    final counts = <int, int>{};
    for (var i = 0; i + 3 < data.lengthInBytes; i += 4) {
      final r = data.getUint8(i),
          g = data.getUint8(i + 1),
          b = data.getUint8(i + 2);
      if (data.getUint8(i + 3) < 128 || (r > 235 && g > 235 && b > 235))
        continue;
      final c = ((r & 0xe0) << 16) | ((g & 0xe0) << 8) | (b & 0xe0);
      counts[c] = (counts[c] ?? 0) + 1;
    }
    final ranked = counts.keys.toList()
      ..sort((a, b) => counts[b]!.compareTo(counts[a]!));
    if (ranked.isEmpty) return const {};
    String colorAt(int i) =>
        '#${ranked[i % ranked.length].toRadixString(16).padLeft(6, '0').toUpperCase()}';
    return {
      'primary': colorAt(0),
      'secondary': colorAt(1),
      'accent': colorAt(2),
    };
  }

  @override
  Widget build(BuildContext context) {
    final value = current;
    final primary = brandColor(value['primary'], Colors.blue);
    double opacity(String key) =>
        (value['${key}_opacity'] as num).toDouble() / 100;
    final background = Color.lerp(
      Colors.white,
      brandColor(value['background'], Colors.white),
      opacity('background'),
    )!;
    final card = Color.lerp(background, primary, opacity('primary'))!;
    final secondary = Color.lerp(
      card,
      brandColor(value['secondary'], Colors.teal),
      opacity('secondary'),
    )!;
    final accent = Color.lerp(
      card,
      brandColor(value['accent'], Colors.amber),
      opacity('accent'),
    )!;
    final pageInk = background.computeLuminance() > .179
        ? Colors.black
        : Colors.white;
    final buttonInk = secondary.computeLuminance() > .179
        ? Colors.black
        : Colors.white;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.showLogoColorChoice)
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('اعتماد ألوان الشعار كهوية بصرية'),
            subtitle: const Text(
              'يستخرج الألوان الأساسية والثانوية ولون التمييز عند اختيار الشعار.',
            ),
            value: useLogoColors,
            onChanged: (value) {
              setState(() => useLogoColors = value);
              if (value && (current['logo'] as String).isNotEmpty) extract();
            },
          ),
        Wrap(
          spacing: 8,
          runSpacing: 8,
          children: [
            for (final entry in brandLabels.entries)
              OutlinedButton.icon(
                onPressed: () => pickColor(entry.key),
                icon: CircleAvatar(
                  radius: 10,
                  backgroundColor: brandColor(
                    value[entry.key],
                    Colors.blue,
                  ).withValues(alpha: opacity(entry.key)),
                ),
                label: Text(entry.value),
              ),
          ],
        ),
        for (final key in ['logo', 'app_icon'])
          Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            children: [
              if ((value[key] as String).isNotEmpty)
                Image.memory(
                  base64Decode(value[key]),
                  width: 40,
                  height: 40,
                  fit: BoxFit.contain,
                ),
              Text(key == 'logo' ? 'شعار النشاط' : 'أيقونة التطبيق'),
              TextButton(
                onPressed: () => image(key),
                child: const Text('اختيار صورة'),
              ),
              if ((value[key] as String).isNotEmpty)
                TextButton(
                  onPressed: () => update({...value, key: ''}),
                  child: const Text('إزالة'),
                ),
            ],
          ),
        Wrap(
          spacing: 8,
          children: [
        if ((value['logo'] as String).isNotEmpty && !widget.showLogoColorChoice)
              TextButton(
                onPressed: extract,
                child: const Text('استخراج ألوان من الشعار'),
              ),
            TextButton(
              onPressed: () => update({...defaultBranding}),
              child: const Text('استعادة الافتراضي'),
            ),
          ],
        ),
        if (error != null)
          Text(
            error!,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        const Text('معاينة الهوية'),
        Container(
          padding: const EdgeInsets.all(12),
          color: background,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if ((value['logo'] as String).isNotEmpty)
                Image.memory(
                  base64Decode(value['logo']),
                  height: 40,
                  fit: BoxFit.contain,
                ),
              Text(
                'Moon POS',
                style: TextStyle(
                  color: pageInk,
                  fontSize: 20,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: card,
                  border: Border.all(color: secondary),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Wrap(
                  spacing: 12,
                  runSpacing: 8,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    const Text(
                      'كارت المنتج',
                      style: TextStyle(
                        color: Colors.black,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(8),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        border: Border.all(color: secondary),
                      ),
                      child: const Text(
                        'الكمية',
                        style: TextStyle(color: Colors.black),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(8),
                      color: secondary,
                      child: Text(
                        'إضافة للسلة',
                        style: TextStyle(color: buttonInk),
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.all(8),
                      color: accent,
                      child: Text(
                        'محدد / هوفر',
                        style: TextStyle(
                          color: accent.computeLuminance() > .179
                              ? Colors.black
                              : Colors.white,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
