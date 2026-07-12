import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:home_widget/home_widget.dart';

import 'game/projection.dart';
import 'ui/creature/creature_svg.dart';

/// Pushes a live snapshot of the pet to the Android home-screen widget:
/// a rendered PNG of the creature plus its name and projected stats.
class WidgetSync {
  static DateTime _last = DateTime.fromMillisecondsSinceEpoch(0);
  static String _lastFingerprint = '';

  static Future<void> update(dynamic pet, PetProjection proj) async {
    // Throttle: redraw only when visible state changes or every minute.
    final fingerprint =
        '${pet.stage}-${pet.species}-${pet.mutation}-${proj.mood}-'
        '${proj.hunger ~/ 5}-${proj.happiness ~/ 5}-${proj.energy ~/ 5}';
    final now = DateTime.now();
    if (fingerprint == _lastFingerprint &&
        now.difference(_last) < const Duration(minutes: 1)) {
      return;
    }
    _last = now;
    _lastFingerprint = fingerprint;

    try {
      final svg = creatureSvg(
        species: pet.species,
        stage: pet.stage,
        traits: pet.traits,
        mutation: pet.mutation,
        mood: proj.mood,
      );
      await HomeWidget.renderFlutterWidget(
        SizedBox(
          width: 300,
          height: 300,
          child: SvgPicture.string(svg),
        ),
        key: 'petImage',
        logicalSize: const Size(300, 300),
      );
      final name = (pet.name as String).isEmpty
          ? (pet.speciesName as String)
          : pet.name as String;
      await HomeWidget.saveWidgetData<String>('petName', name);
      await HomeWidget.saveWidgetData<String>(
          'petStage', '${pet.stageName} · ${pet.rarityName}');
      await HomeWidget.saveWidgetData<int>('hunger', proj.hunger);
      await HomeWidget.saveWidgetData<int>('happiness', proj.happiness);
      await HomeWidget.saveWidgetData<int>('energy', proj.energy);
      await HomeWidget.updateWidget(
        name: 'HatchiWidgetProvider',
        qualifiedAndroidName: 'com.example.hatchi.HatchiWidgetProvider',
      );
    } catch (e) {
      debugPrint('hatchi: widget sync failed: $e');
    }
  }
}
