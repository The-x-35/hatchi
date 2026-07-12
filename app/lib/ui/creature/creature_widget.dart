import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:hatchi_chain/hatchi_chain.dart';

import '../../game/projection.dart';
import 'creature_svg.dart';

enum CreatureReaction { chomp, wiggle, snooze }

/// The living creature: breathing, blinking, and juicy reactions layered on
/// top of the procedurally drawn SVG.
class CreatureView extends StatefulWidget {
  const CreatureView({
    super.key,
    required this.pet,
    required this.mood,
    this.size = 260,
    this.reaction,
    this.crack = 0,
    this.look = Offset.zero,
  });

  final Pet pet;
  final PetMood mood;
  final double size;
  final ValueNotifier<CreatureReaction?>? reaction;
  final double crack;

  /// Where the pet is looking, each axis −1..1 (finger / device tilt).
  final Offset look;

  @override
  State<CreatureView> createState() => _CreatureViewState();
}

class _CreatureViewState extends State<CreatureView>
    with TickerProviderStateMixin {
  late final AnimationController _breathe = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 2400),
  )..repeat(reverse: true);
  late final AnimationController _react = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 550),
  );

  final _rng = Random();
  Timer? _blinkTimer;
  bool _blink = false;
  bool _chomp = false;
  double _wiggle = 0;

  @override
  void initState() {
    super.initState();
    _scheduleBlink();
    widget.reaction?.addListener(_onReaction);
  }

  @override
  void didUpdateWidget(covariant CreatureView old) {
    super.didUpdateWidget(old);
    if (old.reaction != widget.reaction) {
      old.reaction?.removeListener(_onReaction);
      widget.reaction?.addListener(_onReaction);
    }
  }

  void _scheduleBlink() {
    _blinkTimer = Timer(Duration(milliseconds: 2600 + _rng.nextInt(2600)), () {
      if (!mounted) return;
      setState(() => _blink = true);
      Timer(const Duration(milliseconds: 140), () {
        if (!mounted) return;
        setState(() => _blink = false);
        _scheduleBlink();
      });
    });
  }

  void _onReaction() {
    final r = widget.reaction?.value;
    if (r == null) return;
    switch (r) {
      case CreatureReaction.chomp:
        setState(() => _chomp = true);
        _react.forward(from: 0).then((_) {
          if (mounted) setState(() => _chomp = false);
        });
      case CreatureReaction.wiggle:
        setState(() => _wiggle = 1);
        _react.forward(from: 0).then((_) {
          if (mounted) setState(() => _wiggle = 0);
        });
      case CreatureReaction.snooze:
        _react.forward(from: 0);
    }
    widget.reaction?.value = null;
  }

  @override
  void dispose() {
    _blinkTimer?.cancel();
    widget.reaction?.removeListener(_onReaction);
    _breathe.dispose();
    _react.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final pet = widget.pet;
    final svg = creatureSvg(
      species: pet.species,
      stage: pet.stage,
      traits: pet.traits,
      mutation: pet.mutation,
      mood: widget.mood,
      blink: _blink,
      chomp: _chomp,
      crack: widget.crack,
      lookX: widget.look.dx,
      lookY: widget.look.dy,
    );
    final slow = widget.mood == PetMood.sad || widget.mood == PetMood.sleepy;
    return AnimatedBuilder(
      animation: Listenable.merge([_breathe, _react]),
      builder: (context, child) {
        final b = Curves.easeInOut.transform(_breathe.value);
        final squash = 1 + (slow ? 0.012 : 0.03) * b;
        final wob = _wiggle * sin(_react.value * pi * 4) * 0.07;
        final droop = widget.mood == PetMood.sad ? 0.04 : 0.0;
        return Transform.rotate(
          angle: wob + droop,
          alignment: Alignment.bottomCenter,
          child: Transform(
            alignment: Alignment.bottomCenter,
            transform: Matrix4.diagonal3Values(2 - squash, squash, 1),
            child: child,
          ),
        );
      },
      child: SvgPicture.string(
        svg,
        width: widget.size,
        height: widget.size,
      ),
    );
  }
}
