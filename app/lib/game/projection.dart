import 'package:hatchi_chain/hatchi_chain.dart';

/// Client-side projection of on-chain state between refreshes. Mirrors the
/// program's deterministic decay + evolution gates exactly (see
/// program/programs/hatchi/src/lib.rs consts).
class PetProjection {
  static const decayHungerPerMin = 2;
  static const decayHappinessPerMin = 2;
  static const decayEnergyPerMin = 1;
  static const evolveMinStageSeconds = 90;
  static const evolveMinAvgStats = 40;

  PetProjection(this.pet, {DateTime? at})
      : now = (at ?? DateTime.now()).millisecondsSinceEpoch ~/ 1000;

  final Pet pet;
  final int now;

  int get _elapsedMin {
    final dt = now - pet.lastActionTs;
    return dt > 0 ? dt ~/ 60 : 0;
  }

  int _decayed(int stat, int rate) =>
      (stat - _elapsedMin * rate).clamp(0, 100);

  int get hunger => _decayed(pet.hunger, decayHungerPerMin);
  int get happiness => _decayed(pet.happiness, decayHappinessPerMin);
  int get energy => _decayed(pet.energy, decayEnergyPerMin);

  int get avgStats => (hunger + happiness + energy) ~/ 3;

  /// Age since hatch, seconds (0 for eggs).
  int get ageSeconds => pet.birthTs == 0 ? 0 : now - pet.birthTs;

  int get stageElapsed => now - pet.stageStartedTs;
  int get secondsUntilEvolveGate =>
      (evolveMinStageSeconds - stageElapsed).clamp(0, evolveMinStageSeconds);

  bool get isFullyGrown => pet.stage >= PetStage.adult;
  bool get careGateMet => avgStats >= evolveMinAvgStats;
  bool get canEvolve =>
      pet.stage >= PetStage.hatchling &&
      !isFullyGrown &&
      !pet.vrfPending &&
      secondsUntilEvolveGate == 0 &&
      careGateMet;

  /// Poop accrues every 2 minutes since the last clean (max 3 on screen).
  int get poopCount =>
      ((now - pet.lastCleanedTs) ~/ 120).clamp(0, 3);

  /// Seconds until the next VRF food drop can be claimed (60s cooldown).
  int get foodClaimCooldown =>
      (60 - (now - pet.lastFoodClaimTs)).clamp(0, 60);

  bool get canClaimFood => !pet.vrfPending && foodClaimCooldown == 0;

  int get totalPantry => pet.pantry.fold(0, (a, b) => a + b);

  /// Derived health: average of the three stats, dinged by mess.
  int get health =>
      ((hunger + happiness + energy) ~/ 3 - poopCount * 5).clamp(0, 100);

  bool get isSick => hunger == 0 || happiness == 0 || energy == 0;

  /// Mood drives the creature's expression + animation.
  PetMood get mood {
    if (pet.stage == PetStage.egg) return PetMood.egg;
    if (isSick) return PetMood.sad;
    if (energy < 25) return PetMood.sleepy;
    if (hunger < 25 || happiness < 25) return PetMood.sad;
    if (happiness > 75 && energy > 50) return PetMood.happy;
    return PetMood.content;
  }
}

enum PetMood { egg, happy, content, sad, sleepy }
