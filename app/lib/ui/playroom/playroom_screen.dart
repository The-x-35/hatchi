import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:sensors_plus/sensors_plus.dart';

import '../../chain/pet_service.dart';
import '../../game/projection.dart';
import '../creature/creature_widget.dart';
import '../theme.dart';
import '../widgets.dart';
import 'nursery_screen.dart';
import '../screens/details_screen.dart';
import '../screens/trade_screen.dart';

const _overlayChannel = MethodChannel('hatchi/overlay');

/// The Talking-Tom-style playroom: a 3D-parallax stage where every real
/// action is a real on-chain action. Drag food from the pantry to the
/// pet's mouth (feed tx), fling the ball for it to chase (play tx), swipe
/// away poop (clean tx), lights out to rest (rest tx), claim VRF food
/// drops from the sky, and rename it on-chain.
class PlayroomScreen extends StatefulWidget {
  const PlayroomScreen({super.key});

  @override
  State<PlayroomScreen> createState() => _PlayroomScreenState();
}

class _PlayroomScreenState extends State<PlayroomScreen>
    with TickerProviderStateMixin {
  final _reaction = ValueNotifier<CreatureReaction?>(null);
  Timer? _ticker;

  // Device tilt (low-pass filtered), each axis −1..1.
  Offset _tilt = Offset.zero;
  StreamSubscription<AccelerometerEvent>? _accel;

  // Where the pet looks: finger position beats tilt.
  Offset? _fingerLook;

  // Ball physics (positions in stage-local coordinates).
  Offset _ball = const Offset(70, 0);
  Offset _ballVelocity = Offset.zero;
  bool _ballFlying = false;
  Ticker? _ballTicker;

  // Transient UI state.
  double _hopX = 0;
  String? _speech;
  Timer? _speechTimer;
  Timer? _moodChatter;
  bool _lightsOut = false;
  int? _droppedFood; // VRF drop reveal
  bool _dropFalling = false;
  final _poofs = <Offset>[];

  Size _stageSize = Size.zero;

  @override
  void initState() {
    super.initState();
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) setState(() {});
    });
    _moodChatter = Timer.periodic(const Duration(seconds: 24), (_) {
      final service = context.read<PetService>();
      final pet = service.pet;
      if (pet == null || _speech != null) return;
      final proj = PetProjection(pet);
      final lines = switch (proj.mood) {
        PetMood.happy => ['best day ever!!', 'wheee~', 'luv u 💜'],
        PetMood.sad => ['...hungy', 'pls no forget me', '*sniff*'],
        PetMood.sleepy => ['so sleepy…', 'zzz…', '5 more min…'],
        _ => ['hi!', 'watcha doing?', '*boop*', 'chain go brrr'],
      };
      _say(lines[Random().nextInt(lines.length)]);
    });
    _accel = accelerometerEventStream().listen((e) {
      // Map gravity vector to tilt; low-pass to keep it silky.
      final nx = (e.x / 9.8).clamp(-1.0, 1.0);
      final ny = ((e.y - 5.0) / 9.8).clamp(-1.0, 1.0);
      final next = Offset(
        _tilt.dx * 0.85 - nx * 0.15,
        _tilt.dy * 0.85 + ny * 0.15,
      );
      if ((next - _tilt).distance > 0.005 && mounted) {
        setState(() => _tilt = next);
      } else {
        _tilt = next;
      }
    });
  }

  void _say(String line) {
    _speechTimer?.cancel();
    setState(() => _speech = line);
    _speechTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted) setState(() => _speech = null);
    });
  }

  @override
  void dispose() {
    _ticker?.cancel();
    _speechTimer?.cancel();
    _moodChatter?.cancel();
    _accel?.cancel();
    _ballTicker?.dispose();
    _reaction.dispose();
    super.dispose();
  }

  Offset get _look {
    if (_fingerLook != null) return _fingerLook!;
    return Offset(_tilt.dx, _tilt.dy * 0.6);
  }

  // ── on-chain actions with juicy local feedback ─────────────────────────

  void _feed(PetService service, int foodType) {
    HapticFeedback.mediumImpact();
    _reaction.value = CreatureReaction.chomp;
    _say(const ['nom nom!!', 'yummy~', 'MORE.', 'chomp chomp'][foodType]);
    unawaited(service.feedFood(foodType).catchError((_) {}));
  }

  void _playFetch(PetService service) {
    HapticFeedback.lightImpact();
    _reaction.value = CreatureReaction.wiggle;
    // Hop toward the ball, then bounce back.
    setState(() => _hopX = _ball.dx.clamp(-70.0, 70.0));
    Timer(const Duration(milliseconds: 650), () {
      if (mounted) setState(() => _hopX = 0);
    });
    _say(['got it!!', 'again again!', 'zoomies!'][Random().nextInt(3)]);
    unawaited(service.act('play').catchError((_) {}));
  }

  void _clean(PetService service, Offset at) {
    HapticFeedback.mediumImpact();
    setState(() => _poofs.add(at));
    Timer(const Duration(milliseconds: 700), () {
      if (mounted) setState(() => _poofs.remove(at));
    });
    _say('much better!');
    unawaited(service.cleanPoop().catchError((_) {}));
  }

  void _rest(PetService service) {
    HapticFeedback.lightImpact();
    setState(() => _lightsOut = true);
    _reaction.value = CreatureReaction.snooze;
    unawaited(service.act('rest').catchError((_) {}));
  }

  Future<void> _claimDrop(PetService service) async {
    HapticFeedback.mediumImpact();
    setState(() {
      _dropFalling = true;
      _droppedFood = null;
    });
    final dropped = await service.requestFood().catchError((_) => null);
    if (!mounted) return;
    setState(() {
      _dropFalling = false;
      _droppedFood = dropped;
    });
    if (dropped != null) {
      HapticFeedback.heavyImpact();
      Timer(const Duration(seconds: 3), () {
        if (mounted) setState(() => _droppedFood = null);
      });
    }
  }

  // ── ball physics ────────────────────────────────────────────────────────

  void _flingBall(Velocity velocity) {
    _ballVelocity = velocity.pixelsPerSecond / 60;
    _ballFlying = true;
    _ballTicker?.dispose();
    _ballTicker = createTicker((_) => _stepBall())..start();
  }

  void _stepBall() {
    if (!_ballFlying) return;
    final half = Offset(_stageSize.width / 2 - 24, 110);
    var p = _ball + _ballVelocity;
    var v = _ballVelocity;
    if (p.dx.abs() > half.dx) {
      v = Offset(-v.dx * 0.6, v.dy);
      p = Offset(p.dx.clamp(-half.dx, half.dx), p.dy);
    }
    if (p.dy > half.dy) {
      v = Offset(v.dx * 0.8, -v.dy.abs() * 0.55);
      p = Offset(p.dx, half.dy);
    }
    v = Offset(v.dx * 0.985, v.dy + 0.9); // friction + gravity
    setState(() {
      _ball = p;
      _ballVelocity = v;
    });
    // Settled near the pet → it "catches" the ball → on-chain play.
    if (v.distance < 2.5 && p.dy >= half.dy - 4) {
      _ballFlying = false;
      _ballTicker?.dispose();
      _ballTicker = null;
      if (p.dx.abs() < 90) {
        _playFetch(context.read<PetService>());
      }
    }
  }

  // ── build ───────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final service = context.watch<PetService>();
    final pet = service.pet!;
    final proj = PetProjection(pet);
    final asleep = _lightsOut || pet.asleep;
    final name = pet.name.isEmpty ? pet.speciesName : pet.name;

    return Scaffold(
      body: LayoutBuilder(builder: (context, constraints) {
        _stageSize = constraints.biggest;
        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: _lightsOut ? () => setState(() => _lightsOut = false) : null,
          child: Stack(
            children: [
              _RoomBackground(tilt: _tilt),
              SafeArea(
                child: Column(
                  children: [
                    _TopBar(name: name, service: service, proj: proj),
                    const Spacer(),
                    // ── the stage ──
                    SizedBox(
                      height: 380,
                      child: Stack(
                        alignment: Alignment.bottomCenter,
                        clipBehavior: Clip.none,
                        children: [
                          // Poop on the floor (tap to clean — on-chain).
                          for (var i = 0; i < proj.poopCount; i++)
                            Positioned(
                              bottom: 12.0 + (i % 2) * 8,
                              left: _stageSize.width / 2 +
                                  [-130.0, 110.0, -80.0][i] +
                                  _tilt.dx * 18,
                              child: GestureDetector(
                                onTap: () => _clean(
                                    service,
                                    Offset(
                                        _stageSize.width / 2 +
                                            [-130.0, 110.0, -80.0][i],
                                        60)),
                                child: const Text('💩',
                                    style: TextStyle(fontSize: 30)),
                              ),
                            ),
                          for (final poof in _poofs)
                            Positioned(
                              bottom: 30,
                              left: poof.dx,
                              child: const _Poof(),
                            ),
                          // The pet: 3D perspective rig + drop target + poke.
                          AnimatedPositioned(
                            duration: const Duration(milliseconds: 320),
                            curve: Curves.easeOutBack,
                            bottom: 26,
                            left: _stageSize.width / 2 - 135 + _hopX,
                            child: DragTarget<int>(
                              onAcceptWithDetails: (d) =>
                                  _feed(service, d.data),
                              builder: (context, candidates, _) {
                                final hover = candidates.isNotEmpty;
                                return GestureDetector(
                                  onTapDown: (d) {
                                    HapticFeedback.selectionClick();
                                    _reaction.value =
                                        CreatureReaction.wiggle;
                                  },
                                  onPanUpdate: (d) {
                                    final box = context.findRenderObject()
                                        as RenderBox?;
                                    if (box == null) return;
                                    final local =
                                        box.globalToLocal(d.globalPosition);
                                    setState(() => _fingerLook = Offset(
                                          (local.dx / box.size.width - 0.5) *
                                              2,
                                          (local.dy / box.size.height -
                                                  0.5) *
                                              2,
                                        ));
                                  },
                                  onPanEnd: (_) =>
                                      setState(() => _fingerLook = null),
                                  child: _Perspective(
                                    tilt: _tilt,
                                    child: AnimatedScale(
                                      duration:
                                          const Duration(milliseconds: 150),
                                      scale: hover ? 1.06 : 1.0,
                                      child: CreatureView(
                                        pet: pet,
                                        mood: asleep
                                            ? PetMood.sleepy
                                            : proj.mood,
                                        reaction: _reaction,
                                        look: _look,
                                        size: 270,
                                      ),
                                    ),
                                  ),
                                );
                              },
                            ),
                          ),
                          // The ball (fling it — the catch is an on-chain play).
                          Positioned(
                            bottom: 20 - min(_ball.dy, 110) + 110,
                            left: _stageSize.width / 2 + _ball.dx - 21,
                            child: GestureDetector(
                              onPanEnd: (d) => _flingBall(d.velocity),
                              onPanUpdate: (d) => setState(() {
                                _ball += Offset(d.delta.dx, -d.delta.dy);
                              }),
                              child: const _Ball(),
                            ),
                          ),
                          if (_speech != null)
                            Positioned(
                              top: 6,
                              child: _SpeechBubble(text: _speech!),
                            ),
                          // Falling VRF drop / reveal.
                          if (_dropFalling) const _FallingDrop(),
                          if (_droppedFood != null)
                            Positioned(
                              top: 30,
                              child: _DropReveal(foodType: _droppedFood!),
                            ),
                        ],
                      ),
                    ),
                    _EvolveBanner(proj: proj, service: service),
                    _PantryBar(
                      pet: pet,
                      proj: proj,
                      onClaim:
                          proj.canClaimFood ? () => _claimDrop(service) : null,
                      onRest: () => _rest(service),
                    ),
                    const SizedBox(height: 6),
                  ],
                ),
              ),
              // Lights out for rest.
              IgnorePointer(
                ignoring: !_lightsOut,
                child: AnimatedOpacity(
                  duration: const Duration(milliseconds: 600),
                  opacity: _lightsOut ? 0.75 : 0,
                  child: Container(
                    color: const Color(0xE0060714),
                    alignment: Alignment.topRight,
                    padding: const EdgeInsets.only(top: 120, right: 48),
                    child: const Text('🌙',
                        style: TextStyle(fontSize: 44)),
                  ),
                ),
              ),
            ],
          ),
        );
      }),
    );
  }
}

// ── stage pieces ──────────────────────────────────────────────────────────

/// True 3D perspective: the creature leans with device tilt.
class _Perspective extends StatelessWidget {
  const _Perspective({required this.tilt, required this.child});
  final Offset tilt;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return Transform(
      alignment: Alignment.bottomCenter,
      transform: Matrix4.identity()
        ..setEntry(3, 2, 0.0016)
        ..rotateY(tilt.dx * 0.22)
        ..rotateX(-tilt.dy * 0.14),
      child: child,
    );
  }
}

/// Depth-parallax room: wall glow, floor, and floating dust move at
/// different rates against tilt.
class _RoomBackground extends StatelessWidget {
  const _RoomBackground({required this.tilt});
  final Offset tilt;

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        const DecoratedBox(
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [Color(0xFF171A33), Color(0xFF0E0F1A)],
            ),
          ),
        ),
        // far glow (slowest)
        Transform.translate(
          offset: Offset(-tilt.dx * 10, -tilt.dy * 6),
          child: Align(
            alignment: const Alignment(0, -0.55),
            child: Container(
              width: 340,
              height: 340,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                gradient: RadialGradient(colors: [
                  HatchiTheme.primary.withValues(alpha: 0.16),
                  Colors.transparent,
                ]),
              ),
            ),
          ),
        ),
        // floor (fastest)
        Transform.translate(
          offset: Offset(-tilt.dx * 26, 0),
          child: Align(
            alignment: Alignment.bottomCenter,
            child: Container(
              height: 130,
              margin: const EdgeInsets.only(bottom: 66),
              decoration: const BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [Color(0xFF20233E), Color(0xFF141628)],
                ),
                borderRadius:
                    BorderRadius.vertical(top: Radius.elliptical(400, 90)),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class _TopBar extends StatelessWidget {
  const _TopBar({required this.name, required this.service, required this.proj});
  final String name;
  final PetService service;
  final PetProjection proj;

  Future<void> _rename(BuildContext context) async {
    final controller = TextEditingController(text: service.pet!.name);
    final name = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Name your Hatchi'),
        content: TextField(
          controller: controller,
          maxLength: 16,
          autofocus: true,
          decoration: const InputDecoration(hintText: 'stored on-chain!'),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel')),
          FilledButton(
              onPressed: () => Navigator.pop(context, controller.text.trim()),
              child: const Text('Set on-chain')),
        ],
      ),
    );
    if (name != null && name.isNotEmpty) {
      unawaited(service.setName(name).catchError((_) {}));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pet = service.pet!;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      child: Column(children: [
        Row(
          children: [
            Expanded(
              child: GestureDetector(
                onTap: () => _rename(context),
                child: Row(children: [
                  Text(name,
                      style: const TextStyle(
                          fontSize: 24, fontWeight: FontWeight.w900)),
                  const SizedBox(width: 6),
                  const Icon(Icons.edit, size: 14, color: HatchiTheme.textDim),
                ]),
              ),
            ),
            IconButton(
              tooltip: 'The Nursery — every Hatchi on-chain',
              onPressed: () => Navigator.of(context).push(MaterialPageRoute(
                  builder: (_) => const NurseryScreen())),
              icon: const Text('🏡', style: TextStyle(fontSize: 18)),
            ),
            const GaslessBadge(),
            PopupMenuButton<String>(
              onSelected: (v) async {
                try {
                  switch (v) {
                    case 'details':
                      Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const DetailsScreen()));
                    case 'trade':
                      Navigator.of(context).push(MaterialPageRoute(
                          builder: (_) => const TradeScreen()));
                    case 'commit':
                      await service.commitPet();
                    case 'undelegate':
                      await service.undelegatePet();
                    case 'overlay':
                      try {
                        final r = await _overlayChannel
                            .invokeMethod<String>('toggle');
                        if (r == 'permission' && context.mounted) {
                          ScaffoldMessenger.of(context).showSnackBar(
                              const SnackBar(
                                  content: Text('Grant "Display over other '
                                      'apps", then toggle again')));
                        }
                      } catch (_) {}
                    case 'reset':
                      await service.resetPet();
                    case 'disconnect':
                      await service.disconnect();
                  }
                } catch (_) {}
              },
              itemBuilder: (context) => const [
                PopupMenuItem(value: 'details', child: Text('Details & proofs')),
                PopupMenuItem(value: 'trade', child: Text('Gift / trade')),
                PopupMenuItem(value: 'commit', child: Text('Commit to base layer')),
                PopupMenuItem(value: 'undelegate', child: Text('Undelegate')),
                PopupMenuItem(value: 'overlay', child: Text('🫧 Floating pet (all screens)')),
                PopupMenuItem(value: 'reset', child: Text('♻️ Start fresh (close pet)')),
                PopupMenuItem(value: 'disconnect', child: Text('Disconnect')),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Row(children: [
          _HealthRing(health: proj.health, sick: proj.isSick),
          const SizedBox(width: 10),
          Expanded(
            child: Column(children: [
              StatBar(label: 'Hunger', emoji: '🍖',
                  value: proj.hunger, color: const Color(0xFFFF8A65)),
              const SizedBox(height: 4),
              StatBar(label: 'Happy', emoji: '💜',
                  value: proj.happiness, color: HatchiTheme.primary),
              const SizedBox(height: 4),
              StatBar(label: 'Energy', emoji: '⚡',
                  value: proj.energy, color: HatchiTheme.gold),
            ]),
          ),
          const SizedBox(width: 8),
          Column(children: [
            RarityChip(rarity: pet.rarity, name: pet.rarityName),
            const SizedBox(height: 4),
            Text('${pet.stageName} · ${_careTitle(pet.careCount)}',
                style:
                    const TextStyle(fontSize: 10, color: HatchiTheme.textDim)),
            const SizedBox(height: 4),
            _HeartbeatChip(lastActionTs: pet.lastActionTs),
          ]),
        ]),
      ]),
    );
  }
}

class _HealthRing extends StatelessWidget {
  const _HealthRing({required this.health, required this.sick});
  final int health;
  final bool sick;

  @override
  Widget build(BuildContext context) {
    final color = sick
        ? Colors.redAccent
        : health > 66
            ? const Color(0xFF7BE0A8)
            : health > 33
                ? HatchiTheme.gold
                : Colors.orangeAccent;
    return SizedBox(
      width: 54,
      height: 54,
      child: Stack(alignment: Alignment.center, children: [
        TweenAnimationBuilder<double>(
          tween: Tween(end: health / 100),
          duration: const Duration(milliseconds: 600),
          builder: (context, v, _) => CircularProgressIndicator(
            value: v,
            strokeWidth: 5,
            backgroundColor: HatchiTheme.surfaceHi,
            valueColor: AlwaysStoppedAnimation(color),
          ),
        ),
        Text(sick ? '🤒' : '$health',
            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w800)),
      ]),
    );
  }
}

class _EvolveBanner extends StatelessWidget {
  const _EvolveBanner({required this.proj, required this.service});
  final PetProjection proj;
  final PetService service;

  @override
  Widget build(BuildContext context) {
    if (proj.isFullyGrown || !proj.canEvolve) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
      child: FilledButton.icon(
        style: FilledButton.styleFrom(
            backgroundColor: HatchiTheme.gold.withValues(alpha: 0.2)),
        onPressed: service.busy
            ? null
            : () => service.requestEvolve().catchError((_) {}),
        icon: const Text('✨'),
        label: Text(
          service.busy ? 'Rolling on-chain…' : 'Ready to evolve — roll VRF!',
          style: const TextStyle(color: HatchiTheme.gold),
        ),
      ),
    );
  }
}

/// The pantry: drag a food onto the pet to feed (a real on-chain tx that
/// consumes the item), claim VRF drops, or turn the lights out to rest.
class _PantryBar extends StatelessWidget {
  const _PantryBar({
    required this.pet,
    required this.proj,
    required this.onClaim,
    required this.onRest,
  });

  final dynamic pet;
  final PetProjection proj;
  final VoidCallback? onClaim;
  final VoidCallback onRest;

  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 12),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        color: HatchiTheme.surface.withValues(alpha: 0.9),
        borderRadius: BorderRadius.circular(22),
        border: Border.all(color: HatchiTheme.surfaceHi),
      ),
      child: Row(children: [
        for (var i = 0; i < 4; i++) ...[
          _FoodSlot(foodType: i, count: pet.pantry[i]),
          const SizedBox(width: 6),
        ],
        const Spacer(),
        _ClaimButton(cooldown: proj.foodClaimCooldown, onClaim: onClaim),
        const SizedBox(width: 6),
        IconButton.filledTonal(
          style: IconButton.styleFrom(backgroundColor: HatchiTheme.surfaceHi),
          onPressed: onRest,
          icon: const Text('🌙', style: TextStyle(fontSize: 18)),
          tooltip: 'Lights out (rest)',
        ),
      ]),
    );
  }
}

class _FoodSlot extends StatelessWidget {
  const _FoodSlot({required this.foodType, required this.count});
  final int foodType;
  final int count;

  static const emoji = ['🫐', '🐟', '🍰', '✨'];

  @override
  Widget build(BuildContext context) {
    final empty = count == 0;
    final chip = Container(
      width: 46,
      height: 52,
      decoration: BoxDecoration(
        color: HatchiTheme.surfaceHi,
        borderRadius: BorderRadius.circular(14),
        border: foodType == 3 && !empty
            ? Border.all(color: HatchiTheme.gold, width: 1.4)
            : null,
      ),
      child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
        Opacity(
          opacity: empty ? 0.25 : 1,
          child: Text(emoji[foodType], style: const TextStyle(fontSize: 20)),
        ),
        Text('×$count',
            style: TextStyle(
                fontSize: 10,
                fontWeight: FontWeight.w700,
                color: empty ? HatchiTheme.textDim : Colors.white)),
      ]),
    );
    if (empty) return chip;
    return Draggable<int>(
      data: foodType,
      feedback: Text(emoji[foodType], style: const TextStyle(fontSize: 40)),
      childWhenDragging: Opacity(opacity: 0.35, child: chip),
      child: chip,
    );
  }
}

class _ClaimButton extends StatelessWidget {
  const _ClaimButton({required this.cooldown, required this.onClaim});
  final int cooldown;
  final VoidCallback? onClaim;

  @override
  Widget build(BuildContext context) {
    final ready = cooldown == 0;
    return SizedBox(
      width: 52,
      height: 52,
      child: Stack(alignment: Alignment.center, children: [
        CircularProgressIndicator(
          value: ready ? 1 : 1 - cooldown / 60,
          strokeWidth: 3,
          backgroundColor: HatchiTheme.surfaceHi,
          valueColor: AlwaysStoppedAnimation(
              ready ? const Color(0xFF7BE0A8) : HatchiTheme.textDim),
        ),
        IconButton(
          onPressed: onClaim,
          tooltip: 'Claim a VRF food drop',
          icon: Text(ready ? '🎁' : '$cooldown',
              style: TextStyle(
                  fontSize: ready ? 20 : 13,
                  fontWeight: FontWeight.w800,
                  color: HatchiTheme.textDim)),
        ),
      ]),
    );
  }
}

class _Ball extends StatelessWidget {
  const _Ball();

  @override
  Widget build(BuildContext context) {
    return Container(
      width: 42,
      height: 42,
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          center: Alignment(-0.4, -0.4),
          colors: [Color(0xFFFF9E80), Color(0xFFE85A3C)],
        ),
        boxShadow: [
          BoxShadow(color: Colors.black38, blurRadius: 6, offset: Offset(0, 4))
        ],
      ),
      child: const Center(
          child: Text('⚡', style: TextStyle(fontSize: 16))),
    );
  }
}

class _Poof extends StatelessWidget {
  const _Poof();

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 600),
      builder: (context, v, _) => Opacity(
        opacity: 1 - v,
        child: Transform.scale(
          scale: 0.5 + v,
          child: const Text('💨', style: TextStyle(fontSize: 34)),
        ),
      ),
    );
  }
}

class _FallingDrop extends StatelessWidget {
  const _FallingDrop();

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: -80, end: 240),
      duration: const Duration(milliseconds: 1400),
      curve: Curves.bounceOut,
      builder: (context, y, child) => Positioned(top: y, child: child!),
      child: const Text('🎁', style: TextStyle(fontSize: 40)),
    );
  }
}

class _DropReveal extends StatelessWidget {
  const _DropReveal({required this.foodType});
  final int foodType;

  static const names = ['Berry', 'Fish', 'Cake', 'GOLDEN TONIC'];

  @override
  Widget build(BuildContext context) {
    final golden = foodType == 3;
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 500),
      curve: Curves.elasticOut,
      builder: (context, v, child) => Transform.scale(scale: v, child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: HatchiTheme.surface,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
              color: golden ? HatchiTheme.gold : HatchiTheme.surfaceHi,
              width: golden ? 2 : 1),
        ),
        child: Row(mainAxisSize: MainAxisSize.min, children: [
          Text(_FoodSlot.emoji[foodType], style: const TextStyle(fontSize: 22)),
          const SizedBox(width: 8),
          Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('VRF rolled: ${names[foodType]}!',
                style: TextStyle(
                    fontWeight: FontWeight.w800,
                    color: golden ? HatchiTheme.gold : Colors.white)),
            const Text('verifiable on-chain randomness',
                style: TextStyle(fontSize: 10, color: HatchiTheme.textDim)),
          ]),
        ]),
      ),
    );
  }
}


String _careTitle(int care) {
  const titles = ['Newbie', 'Buddy', 'Caretaker', 'Guardian', 'Legend'];
  final level = (care ~/ 8).clamp(0, titles.length - 1);
  return '${titles[level]} Lv${level + 1}';
}

/// Pulses while the autonomous on-chain heartbeat is landing ticks.
class _HeartbeatChip extends StatelessWidget {
  const _HeartbeatChip({required this.lastActionTs});
  final int lastActionTs;

  @override
  Widget build(BuildContext context) {
    final age =
        DateTime.now().millisecondsSinceEpoch ~/ 1000 - lastActionTs;
    final alive = age < 15;
    return Tooltip(
      message: alive
          ? 'Heartbeat: an ER crank ticks this pet on-chain by itself'
          : 'Heartbeat idle',
      child: Row(mainAxisSize: MainAxisSize.min, children: [
        TweenAnimationBuilder<double>(
          key: ValueKey(lastActionTs),
          tween: Tween(begin: 1.35, end: 1.0),
          duration: const Duration(milliseconds: 700),
          curve: Curves.elasticOut,
          builder: (context, v, child) =>
              Transform.scale(scale: alive ? v : 1, child: child),
          child: Text('💓',
              style: TextStyle(fontSize: alive ? 13 : 11)),
        ),
        const SizedBox(width: 3),
        Text(alive ? 'alive on-chain' : '${age}s ago',
            style: const TextStyle(
                fontSize: 9, color: HatchiTheme.textDim)),
      ]),
    );
  }
}

class _SpeechBubble extends StatelessWidget {
  const _SpeechBubble({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) {
    return TweenAnimationBuilder<double>(
      tween: Tween(begin: 0, end: 1),
      duration: const Duration(milliseconds: 300),
      curve: Curves.easeOutBack,
      builder: (context, v, child) =>
          Transform.scale(scale: v, child: child),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        decoration: BoxDecoration(
          color: Colors.white,
          borderRadius: BorderRadius.circular(16),
          boxShadow: const [
            BoxShadow(color: Colors.black26, blurRadius: 8, offset: Offset(0, 3))
          ],
        ),
        child: Text(text,
            style: const TextStyle(
                color: Color(0xFF2B2333),
                fontWeight: FontWeight.w800,
                fontSize: 14)),
      ),
    );
  }
}
