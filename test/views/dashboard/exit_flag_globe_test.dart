import 'dart:ui' as ui;

import 'package:fl_clash/views/dashboard/widgets/exit_flag_globe.dart';
import 'package:flutter/animation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets(
    'Android draws the two original flags upright without reuploading',
    (tester) async {
      final images = <ui.Image>[];
      final onCreate = ui.Image.onCreate;
      ui.Image.onCreate = images.add;
      final FlagGlobe? globe;
      try {
        globe = await tester.runAsync<FlagGlobe?>(
          () => FlagGlobe.load(
            bundle: rootBundle,
            useShader: false,
            from: 'id',
            to: 'pl',
            pixels: 64,
          ),
        );
      } finally {
        ui.Image.onCreate = onCreate;
      }

      final sphere = globe!;
      try {
        expect(images, hasLength(2));
        expect(await tester.runAsync(() => _halves(sphere, 0)), (
          'red',
          'white',
        ));
        expect(await tester.runAsync(() => _halves(sphere, 1)), (
          'white',
          'red',
        ));
      } finally {
        sphere.dispose();
      }
      expect(images.where((image) => !image.debugDisposed), isEmpty);
    },
  );
}

Future<(String, String)> _halves(FlagGlobe globe, double progress) async {
  final recorder = ui.PictureRecorder();
  FlagGlobePainter(
    globe: globe,
    progress: AlwaysStoppedAnimation(progress),
    shadows: const [],
    devicePixelRatio: 1,
  ).paint(ui.Canvas(recorder), const ui.Size.square(32));
  final picture = recorder.endRecording();
  try {
    final image = await picture.toImage(32, 32);
    try {
      final data = (await image.toByteData())!;
      String color(int row) {
        final index = (row * 32 + 16) * 4;
        final red = data.getUint8(index);
        final green = data.getUint8(index + 1);
        if (red > 140 && green < 50) return 'red';
        if (red > 200 && green > 200) return 'white';
        return 'unexpected';
      }

      return (color(8), color(24));
    } finally {
      image.dispose();
    }
  } finally {
    picture.dispose();
  }
}
