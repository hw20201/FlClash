import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:fl_clash/common/constant.dart';
import 'package:flutter_test/flutter_test.dart';

String _androidAttribute(String source, String element, String attribute) {
  final elementTag = RegExp('<$element\\b[^>]*>').firstMatch(source)!.group(0)!;
  return RegExp(
    'android:$attribute="([^"]+)"',
  ).firstMatch(elementTag)!.group(1)!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('TV launcher icons meet density-specific minimum sizes', () async {
    const expectedSizes = {
      'mdpi': 80,
      'hdpi': 120,
      'xhdpi': 160,
      'xxhdpi': 240,
      'xxxhdpi': 320,
    };

    for (final MapEntry(key: density, value: size) in expectedSizes.entries) {
      final file = File(
        'android/app/src/main/res/'
        'mipmap-television-$density/ic_launcher.webp',
      );
      expect(file.existsSync(), isTrue, reason: 'missing ${file.path}');

      final codec = await ui.instantiateImageCodec(await file.readAsBytes());
      final frame = await codec.getNextFrame();
      expect(
        (frame.image.width, frame.image.height),
        (size, size),
        reason: file.path,
      );
      frame.image.dispose();
      codec.dispose();
    }
  });

  test('TV adaptive launcher icon stays centered in the safe zone', () async {
    final adaptiveIcon = File(
      'android/app/src/main/res/'
      'mipmap-television-anydpi-v26/ic_launcher.xml',
    ).readAsStringSync();
    expect(
      _androidAttribute(adaptiveIcon, 'foreground', 'drawable'),
      '@drawable/ic_launcher_foreground_tv',
    );
    expect(
      _androidAttribute(adaptiveIcon, 'background', 'drawable'),
      '@drawable/ic_launcher_plate',
    );

    final (bounds, _) = await _foregroundGlyph(
      'ic_launcher_foreground_tv',
      108,
    );
    const safeZone = ui.Rect.fromLTWH(18, 18, 72, 72);

    expect(bounds.left, greaterThanOrEqualTo(safeZone.left));
    expect(bounds.top, greaterThanOrEqualTo(safeZone.top));
    expect(bounds.right, lessThanOrEqualTo(safeZone.right));
    expect(bounds.bottom, lessThanOrEqualTo(safeZone.bottom));
    expect(bounds.center.dx, closeTo(safeZone.center.dx, 0.5));
    expect(bounds.center.dy, closeTo(safeZone.center.dy, 0.5));
    expect(bounds.height, closeTo(70.12, 0.5));
  });

  test('phone adaptive launcher glyph stays centered at its size', () async {
    final (bounds, radius) = await _foregroundGlyph(
      'ic_launcher_foreground',
      108,
    );
    expect(bounds.center.dx, closeTo(54, 0.5));
    expect(bounds.center.dy, closeTo(54, 0.5));
    expect(bounds.height, closeTo(45.69, 0.5));
    expect(radius, lessThanOrEqualTo(33));
  });

  test('the launcher keeps the fork cat bitmap layers', () {
    for (final foreground in [
      'ic_launcher_foreground',
      'ic_launcher_foreground_tv',
    ]) {
      expect(_inset(foreground).drawable, 'ic_launcher_art');
    }
    expect(
      File('$_res/drawable-xxxhdpi/ic_launcher_art.webp').existsSync(),
      isTrue,
    );
    expect(
      File('$_res/drawable-xxxhdpi/ic_launcher_plate.webp').existsSync(),
      isTrue,
    );
    expect(File('$_res/drawable/ic_launcher_art.xml').existsSync(), isFalse);
    expect(File('$_res/drawable/ic_launcher_plate.xml').existsSync(), isFalse);
  });

  test('the splash screen uses the fork cat art inside its circle', () async {
    for (final styles in ['values-v27', 'values-night-v27']) {
      final source = _resource('$styles/styles');
      expect(
        RegExp(
          r'name="android:windowSplashScreenAnimatedIcon"[^>]*>([^<]+)<',
        ).firstMatch(source)![1],
        '@drawable/ic_splash',
        reason: styles,
      );
    }
    expect(_inset('ic_splash').drawable, 'ic_launcher_art');

    final (bounds, radius) = await _foregroundGlyph('ic_splash', 288);
    expect(bounds.center.dx, closeTo(144, 0.5));
    expect(bounds.center.dy, closeTo(144, 0.5));
    expect(bounds.height, closeTo(45.69 / 108 * 288, 0.5));
    expect(radius, lessThanOrEqualTo(96));
  });

  test('launcher shortcuts sit on the default primary color', () {
    final color = RegExp(
      r'<color name="shortcut_background">#([0-9A-F]{6})</color>',
    ).firstMatch(_resource('values/colors'))![1]!;
    expect(int.parse('FF$color', radix: 16), defaultPrimaryColor);
    for (final action in ['start', 'stop', 'toggle']) {
      final circle = RegExp(
        r'<path\b[^>]*>',
      ).firstMatch(_resource('drawable/ic_shortcut_$action'))![0]!;
      expect(
        _androidAttribute(circle, 'path', 'fillColor'),
        '@color/shortcut_background',
        reason: action,
      );
    }
  });
}

const _res = 'android/app/src/main/res';

String _resource(String name) => File('$_res/$name.xml').readAsStringSync();

({String drawable, double fraction}) _inset(String drawable) {
  final source = _resource('drawable/$drawable');
  final child = _androidAttribute(source, 'inset', 'drawable');
  expect(child, startsWith('@drawable/'));
  final inset = _androidAttribute(source, 'inset', 'inset');
  expect(inset, endsWith('%'));
  return (
    drawable: child.substring('@drawable/'.length),
    fraction: double.parse(inset.substring(0, inset.length - 1)) / 100,
  );
}

/// The visible bitmap of the fork art under [drawable]'s inset, in dp of a
/// [canvas] dp square: its bounds and how far it reaches from the canvas center.
Future<(ui.Rect, double)> _foregroundGlyph(
  String drawable,
  double canvas,
) async {
  final (drawable: art, :fraction) = _inset(drawable);
  final imageFile = File('$_res/drawable-xxxhdpi/$art.webp');
  final codec = await ui.instantiateImageCodec(await imageFile.readAsBytes());
  addTearDown(codec.dispose);
  final image = (await codec.getNextFrame()).image;
  addTearDown(image.dispose);
  final pixels = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  final offset = canvas * fraction;
  final size = canvas - 2 * offset;
  var maxRadiusSquared = 0.0;
  var left = image.width;
  var top = image.height;
  var right = 0;
  var bottom = 0;
  for (var y = 0; y < image.height; y++) {
    for (var x = 0; x < image.width; x++) {
      final alpha = pixels.getUint8((y * image.width + x) * 4 + 3);
      if (alpha == 0) continue;
      final dx = ((x + 0.5 - image.width / 2).abs() + 0.5) * size / image.width;
      final dy =
          ((y + 0.5 - image.height / 2).abs() + 0.5) * size / image.height;
      maxRadiusSquared = math.max(maxRadiusSquared, dx * dx + dy * dy);
      if (alpha < 128) continue;
      if (x < left) left = x;
      if (y < top) top = y;
      if (x + 1 > right) right = x + 1;
      if (y + 1 > bottom) bottom = y + 1;
    }
  }
  expect(right, greaterThan(left));
  expect(bottom, greaterThan(top));
  final bounds = ui.Rect.fromLTRB(
    offset + size * left / image.width,
    offset + size * top / image.height,
    offset + size * right / image.width,
    offset + size * bottom / image.height,
  );
  return (bounds, math.sqrt(maxRadiusSquared));
}
