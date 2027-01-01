import 'package:flutter/material.dart';

class BrandColorPicker extends StatefulWidget {
  const BrandColorPicker({
    super.key,
    required this.title,
    required this.initialColor,
    required this.initialOpacity,
  });

  final String title;
  final Color initialColor;
  final double initialOpacity;

  @override
  State<BrandColorPicker> createState() => _BrandColorPickerState();
}

class _BrandColorPickerState extends State<BrandColorPicker> {
  late HSVColor hsv = HSVColor.fromColor(widget.initialColor);
  late double opacity = widget.initialOpacity.clamp(0.0, 100.0);
  late final TextEditingController hex = TextEditingController(
    text: _format(hsv.toColor()),
  );
  final pattern = RegExp(r'^#?([0-9a-fA-F]{6})$');
  bool valid = true;

  String _format(Color color) =>
      '#${(color.toARGB32() & 0xffffff).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  @override
  void dispose() {
    hex.dispose();
    super.dispose();
  }

  void select(HSVColor value) {
    setState(() {
      hsv = value;
      valid = true;
      hex.text = _format(hsv.toColor());
    });
  }

  void editHex(String value) {
    final match = pattern.firstMatch(value.trim());
    setState(() {
      valid = match != null;
      if (match != null) {
        final parsed = HSVColor.fromColor(
          Color(0xff000000 | int.parse(match.group(1)!, radix: 16)),
        );
        hsv = parsed.saturation == 0 ? parsed.withHue(hsv.hue) : parsed;
      }
    });
  }

  Widget colorPlane() => LayoutBuilder(
    builder: (context, box) {
      void update(Offset point) {
        final saturation = (point.dx / box.maxWidth).clamp(0.0, 1.0);
        final brightness = 1 - (point.dy / 190).clamp(0.0, 1.0);
        select(hsv.withSaturation(saturation).withValue(brightness));
      }

      return GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTapDown: (d) => update(d.localPosition),
        onPanStart: (d) => update(d.localPosition),
        onPanUpdate: (d) => update(d.localPosition),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: 190,
            width: double.infinity,
            child: Stack(
              children: [
                Positioned.fill(
                  child: ColoredBox(
                    color: HSVColor.fromAHSV(1, hsv.hue, 1, 1).toColor(),
                  ),
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        colors: [Colors.white, Color(0x00ffffff)],
                      ),
                    ),
                  ),
                ),
                const Positioned.fill(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      gradient: LinearGradient(
                        begin: Alignment.topCenter,
                        end: Alignment.bottomCenter,
                        colors: [Color(0x00000000), Colors.black],
                      ),
                    ),
                  ),
                ),
                Positioned(
                  left: (hsv.saturation * box.maxWidth - 9).clamp(
                    0.0,
                    box.maxWidth - 18,
                  ),
                  top: ((1 - hsv.value) * 190 - 9).clamp(0.0, 172.0),
                  child: IgnorePointer(
                    child: Container(
                      width: 18,
                      height: 18,
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: hsv.toColor(),
                        border: Border.all(color: Colors.white, width: 2),
                        boxShadow: const [
                          BoxShadow(color: Colors.black54, blurRadius: 3),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  @override
  Widget build(BuildContext context) => Directionality(
    textDirection: TextDirection.rtl,
    child: Dialog(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 380),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                widget.title,
                style: Theme.of(
                  context,
                ).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 16),
              colorPlane(),
              const SizedBox(height: 12),
              Directionality(
                textDirection: TextDirection.ltr,
                child: SizedBox(
                  height: 36,
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(20),
                        child: Container(
                          height: 14,
                          margin: const EdgeInsets.symmetric(horizontal: 12),
                          decoration: const BoxDecoration(
                            gradient: LinearGradient(
                              colors: [
                                Color(0xffff0000),
                                Color(0xffffff00),
                                Color(0xff00ff00),
                                Color(0xff00ffff),
                                Color(0xff0000ff),
                                Color(0xffff00ff),
                                Color(0xffff0000),
                              ],
                            ),
                          ),
                        ),
                      ),
                      SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          activeTrackColor: Colors.transparent,
                          inactiveTrackColor: Colors.transparent,
                          thumbColor: HSVColor.fromAHSV(
                            1,
                            hsv.hue,
                            1,
                            1,
                          ).toColor(),
                        ),
                        child: Slider(
                          value: hsv.hue,
                          max: 360,
                          onChanged: (v) => select(hsv.withHue(v)),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 42,
                    decoration: BoxDecoration(
                      color: Color.lerp(
                        Colors.white,
                        hsv.toColor(),
                        opacity / 100,
                      ),
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: Colors.grey),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: TextField(
                      controller: hex,
                      textDirection: TextDirection.ltr,
                      onChanged: editHex,
                      decoration: InputDecoration(
                        labelText: 'HEX',
                        errorText: valid ? null : 'أدخل 6 خانات هيكس',
                        border: const OutlineInputBorder(),
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Text('الشفافية ${(100 - opacity).round()}٪'),
              Slider(
                value: 100 - opacity,
                max: 100,
                divisions: 100,
                onChanged: (v) => setState(() => opacity = 100 - v),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.end,
                children: [
                  TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('إلغاء'),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: valid
                        ? () => Navigator.pop(context, (
                            hex: _format(hsv.toColor()),
                            opacity: opacity.round(),
                          ))
                        : null,
                    child: const Text('اختيار'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
