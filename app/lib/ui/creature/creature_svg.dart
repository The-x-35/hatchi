/// Procedural layered SVG creatures. Every Hatchi is drawn from composable
/// parts — body, crest, ears, eyes, mouth, pattern, accessory — tinted and
/// varied by the VRF-assigned traits, so each roll looks distinct.
///
/// traits: [color, pattern, eyes, mouth, ears, accessory] (raw VRF bytes).
/// Species: 0 Embera (flame) · 1 Aquari (water) · 2 Verdil (leaf).
/// Mutations: 1 golden aura · 2 crystal horns · 3 star-marked.
library;

import '../../game/projection.dart';

class CreaturePalette {
  const CreaturePalette(this.body, this.shade, this.crest, this.accent);
  final String body;
  final String shade;
  final String crest;
  final String accent;
}

const _palettes = <List<CreaturePalette>>[
  // Embera — warm flame tones.
  [
    CreaturePalette('#FF8A65', '#E85A3C', '#FFC94D', '#FFE0B2'),
    CreaturePalette('#F4633F', '#C93E22', '#FFB74D', '#FFD8C2'),
    CreaturePalette('#FF7043', '#D84315', '#FFD54F', '#FFE8CC'),
    CreaturePalette('#F48FB1', '#E45C86', '#FFB74D', '#FFE3EC'),
    CreaturePalette('#B0699F', '#8E4585', '#FFA726', '#EDD0E8'),
  ],
  // Aquari — cool water tones.
  [
    CreaturePalette('#4FC3F7', '#2E9FD6', '#81D4FA', '#E1F5FE'),
    CreaturePalette('#4DB6AC', '#2E8B80', '#80CBC4', '#D9F2EF'),
    CreaturePalette('#7986CB', '#5163B0', '#9FA8DA', '#E8EAF6'),
    CreaturePalette('#4DD0E1', '#26A9BC', '#80DEEA', '#E0F7FA'),
    CreaturePalette('#5C9CE6', '#3D77C2', '#90CAF9', '#E3F0FD'),
  ],
  // Verdil — leafy green tones.
  [
    CreaturePalette('#81C784', '#579E5B', '#AED581', '#E8F5E9'),
    CreaturePalette('#9CCC65', '#75A83F', '#C5E1A5', '#F1F8E9'),
    CreaturePalette('#66BB6A', '#3E8E42', '#FFD54F', '#E8F5E9'),
    CreaturePalette('#4DB6AC', '#33897F', '#AED581', '#E0F2F1'),
    CreaturePalette('#AFB83B', '#8A9324', '#DCE775', '#F5F7DC'),
  ],
];

CreaturePalette paletteFor(int species, List<int> traits) =>
    _palettes[species % 3][(traits.isNotEmpty ? traits[0] : 0) % 5];

/// Full creature SVG for the given on-chain state.
String creatureSvg({
  required int species,
  required int stage,
  required List<int> traits,
  int mutation = 0,
  PetMood mood = PetMood.content,
  bool blink = false,
  bool chomp = false,
  double crack = 0,
  double lookX = 0,
  double lookY = 0,
}) {
  if (stage == 0) return eggSvg(species: species, crack: crack);
  final p = paletteFor(species, traits);
  final t = List<int>.generate(6, (i) => i < traits.length ? traits[i] : 0);
  // Stage scale: hatchling small and babyish, adult full presence.
  final scale = switch (stage) { 1 => 0.72, 2 => 0.88, _ => 1.0 };
  final uid = '$species-$stage-${t0(traits)}-$mutation';
  final parts = StringBuffer();

  if (mutation == 1) {
    parts.write(_goldenAura(uid));
  }
  parts.write(_tail(species, stage, p));
  parts.write(_ears(species, stage, t[4], p, mutation));
  parts.write(_body(p, uid));
  parts.write(_pattern(t[1], p));
  parts.write(_belly(p));
  if (mutation == 2) parts.write(_crystals(p));
  parts.write(_crest(species, stage, p));
  if (mutation == 3) parts.write(_starMark(p));
  parts.write(_face(t, p, mood: mood, blink: blink, chomp: chomp, lookX: lookX, lookY: lookY));
  parts.write(_feet(p));
  if (stage >= 2) parts.write(_arms(p));
  if (stage >= 2) parts.write(_accessory(t[5], stage, p));
  if (mood == PetMood.sleepy) parts.write(_zzz());

  return '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240">
  <defs>
    <radialGradient id="bodyGrad-$uid" cx="0.38" cy="0.32" r="1.0">
      <stop offset="0%" stop-color="${p.accent}"/>
      <stop offset="55%" stop-color="${p.body}"/>
      <stop offset="100%" stop-color="${p.shade}"/>
    </radialGradient>
    <radialGradient id="auraGrad-$uid" cx="0.5" cy="0.5" r="0.5">
      <stop offset="60%" stop-color="#FFD54F" stop-opacity="0"/>
      <stop offset="85%" stop-color="#FFD54F" stop-opacity="0.35"/>
      <stop offset="100%" stop-color="#FFECB3" stop-opacity="0"/>
    </radialGradient>
  </defs>
  <ellipse cx="120" cy="206" rx="${52 * scale}" ry="${10 * scale}" fill="#000000" opacity="0.18"/>
  <g transform="translate(120 206) scale($scale) translate(-120 -206)">
${parts.toString()}
  </g>
</svg>''';
}

/// Species-tinted egg with progressive cracking (0..3).
String eggSvg({required int species, double crack = 0}) {
  final p = _palettes[species % 3][0];
  final cracks = StringBuffer();
  if (crack >= 1) {
    cracks.write(
        '<path d="M104 96 l10 12 l-7 10 l11 9" stroke="#8D6E63" stroke-width="2.6" fill="none" stroke-linecap="round"/>');
  }
  if (crack >= 2) {
    cracks.write(
        '<path d="M136 88 l-8 14 l10 8 l-6 12" stroke="#8D6E63" stroke-width="2.6" fill="none" stroke-linecap="round"/>');
  }
  if (crack >= 3) {
    cracks.write(
        '<path d="M112 140 l14 -8 l8 12 M120 76 l6 10" stroke="#795548" stroke-width="3" fill="none" stroke-linecap="round"/>');
  }
  return '''
<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 240 240">
  <defs>
    <radialGradient id="eggGrad" cx="0.38" cy="0.3" r="1.0">
      <stop offset="0%" stop-color="#FFFDF5"/>
      <stop offset="70%" stop-color="#F6EDD9"/>
      <stop offset="100%" stop-color="#E3D3B4"/>
    </radialGradient>
  </defs>
  <ellipse cx="120" cy="204" rx="50" ry="10" fill="#000000" opacity="0.18"/>
  <path d="M120 62 C90 62 70 104 70 142 C70 178 92 200 120 200 C148 200 170 178 170 142 C170 104 150 62 120 62 Z" fill="url(#eggGrad)" stroke="#D7C4A0" stroke-width="2"/>
  <ellipse cx="98" cy="118" rx="9" ry="12" fill="${p.body}" opacity="0.55"/>
  <ellipse cx="140" cy="150" rx="11" ry="13" fill="${p.body}" opacity="0.45"/>
  <ellipse cx="118" cy="172" rx="7" ry="8" fill="${p.crest}" opacity="0.5"/>
  <ellipse cx="103" cy="88" rx="12" ry="16" fill="#FFFFFF" opacity="0.5"/>
  ${cracks.toString()}
</svg>''';
}

// ── parts ─────────────────────────────────────────────────────────────────

String _body(CreaturePalette p, String uid) =>
    // Chunky pear blob: wide hips, soft head.
    '<path d="M120 58 C86 58 62 92 60 132 C58 172 80 202 120 202 C160 202 182 172 180 132 C178 92 154 58 120 58 Z" '
    'fill="url(#bodyGrad-$uid)" stroke="${p.shade}" stroke-width="3"/>';

String _belly(CreaturePalette p) =>
    '<ellipse cx="120" cy="158" rx="38" ry="32" fill="${p.accent}" opacity="0.9"/>';

String _pattern(int patternTrait, CreaturePalette p) {
  switch (patternTrait % 4) {
    case 1: // spots
      return '<g fill="${p.shade}" opacity="0.5">'
          '<circle cx="88" cy="112" r="7"/><circle cx="152" cy="104" r="6"/>'
          '<circle cx="164" cy="140" r="5"/><circle cx="78" cy="146" r="5"/></g>';
    case 2: // back stripes
      return '<g fill="${p.shade}" opacity="0.55">'
          '<path d="M76 92 q14 -8 28 -4 l-4 10 q-12 -3 -22 2 Z"/>'
          '<path d="M164 92 q-14 -8 -28 -4 l4 10 q12 -3 22 2 Z"/>'
          '<path d="M70 124 q10 -6 20 -3 l-3 9 q-8 -2 -15 1 Z"/></g>';
    case 3: // crown cap
      return '<path d="M120 58 C96 58 78 76 70 100 C86 88 100 84 120 84 C140 84 154 88 170 100 C162 76 144 58 120 58 Z" '
          'fill="${p.shade}" opacity="0.45"/>';
    default:
      return '';
  }
}

String _crest(int species, int stage, CreaturePalette p) {
  final grow = stage >= 3 ? 1.25 : (stage == 2 ? 1.0 : 0.8);
  switch (species % 3) {
    case 0: // Embera — flame tuft
      return '<g transform="translate(120 60) scale($grow) translate(-120 -60)">'
          '<path d="M120 24 C112 38 106 44 110 56 C104 50 102 46 100 40 C94 54 98 64 120 66 C142 64 146 54 140 40 C138 46 136 50 130 56 C134 44 128 38 120 24 Z" '
          'fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5" stroke-linejoin="round"/></g>';
    case 1: // Aquari — dorsal fin splash
      return '<g transform="translate(120 60) scale($grow) translate(-120 -60)">'
          '<path d="M120 30 C108 40 104 52 108 62 L132 62 C136 50 132 40 120 30 Z" '
          'fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5"/>'
          '<circle cx="120" cy="26" r="5" fill="${p.crest}" stroke="${p.shade}" stroke-width="2"/></g>';
    default: // Verdil — sprout leaf
      return '<g transform="translate(120 60) scale($grow) translate(-120 -60)">'
          '<path d="M120 62 C120 48 120 40 120 30" stroke="${p.shade}" stroke-width="3.5" fill="none" stroke-linecap="round"/>'
          '<path d="M120 34 C108 30 100 20 102 10 C114 12 122 22 120 34 Z" fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5"/>'
          '<path d="M120 40 C130 34 140 34 146 40 C140 48 128 48 120 40 Z" fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5"/></g>';
  }
}

String _ears(int species, int stage, int earTrait, CreaturePalette p, int mutation) {
  if (stage < 2) return '';
  final v = earTrait % 3;
  final fill = mutation == 2 ? '#B3E5FC' : p.body;
  switch (species % 3) {
    case 0:
      return v == 0
          ? '<g fill="$fill" stroke="${p.shade}" stroke-width="3">'
              '<path d="M84 76 C74 58 76 44 86 34 C96 46 98 62 94 74 Z"/>'
              '<path d="M156 76 C166 58 164 44 154 34 C144 46 142 62 146 74 Z"/></g>'
          : '<g fill="$fill" stroke="${p.shade}" stroke-width="3">'
              '<ellipse cx="86" cy="62" rx="13" ry="${v == 1 ? 18 : 26}" transform="rotate(-20 86 62)"/>'
              '<ellipse cx="154" cy="62" rx="13" ry="${v == 1 ? 18 : 26}" transform="rotate(20 154 62)"/></g>';
    case 1:
      return '<g fill="$fill" stroke="${p.shade}" stroke-width="3">'
          '<path d="M80 84 C62 76 52 ${v == 0 ? 60 : 48} 58 40 C74 48 84 64 88 78 Z"/>'
          '<path d="M160 84 C178 76 188 ${v == 0 ? 60 : 48} 182 40 C166 48 156 64 152 78 Z"/></g>';
    default:
      return '<g fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5">'
          '<path d="M84 70 C70 58 62 ${v == 0 ? 48 : 38} 68 28 C82 36 90 52 92 66 Z"/>'
          '<path d="M156 70 C170 58 178 ${v == 0 ? 48 : 38} 172 28 C158 36 150 52 148 66 Z"/></g>';
  }
}

String _tail(int species, int stage, CreaturePalette p) {
  if (stage < 2) return '';
  switch (species % 3) {
    case 0: // ember flame tail
      return '<path d="M176 160 C196 152 206 136 202 118 C212 130 216 150 206 166 C220 164 226 156 230 148 C230 170 214 186 190 182 C180 180 174 172 176 160 Z" '
          'fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5"/>';
    case 1: // fin tail
      return '<path d="M178 156 C198 148 208 136 210 120 C218 138 214 158 200 170 C210 172 218 168 224 162 C220 180 202 188 186 180 C178 176 174 166 178 156 Z" '
          'fill="${p.body}" stroke="${p.shade}" stroke-width="3"/>';
    default: // leafy tail
      return '<g fill="${p.crest}" stroke="${p.shade}" stroke-width="2.5">'
          '<path d="M178 158 C198 150 214 152 224 164 C210 176 192 176 180 168 Z"/>'
          '<path d="M180 148 C192 132 208 126 222 130 C216 146 200 156 184 156 Z"/></g>';
  }
}

String _face(List<int> t, CreaturePalette p,
    {required PetMood mood,
    required bool blink,
    required bool chomp,
    double lookX = 0,
    double lookY = 0}) {
  final buf = StringBuffer();
  buf.write('<g>');
  // Cheeks.
  buf.write('<ellipse cx="86" cy="128" rx="10" ry="6" fill="#FF8A80" opacity="0.45"/>'
      '<ellipse cx="154" cy="128" rx="10" ry="6" fill="#FF8A80" opacity="0.45"/>');
  buf.write(_eyes(t[2], mood: mood, blink: blink, lookX: lookX, lookY: lookY));
  buf.write(_mouth(t[3], mood: mood, chomp: chomp, p: p));
  buf.write('</g>');
  return buf.toString();
}

String _eyes(int eyeTrait,
    {required PetMood mood,
    required bool blink,
    double lookX = 0,
    double lookY = 0}) {
  // Pupils/highlights shift toward where the pet is looking (finger/tilt).
  final dx = (lookX * 4).clamp(-4.0, 4.0);
  final dyEye = (lookY * 3).clamp(-3.0, 3.0);
  if (blink || mood == PetMood.sleepy) {
    // Closed: content arcs (sleepy droops slightly).
    final dy = mood == PetMood.sleepy ? 3 : 0;
    return '<g stroke="#2B2333" stroke-width="4" fill="none" stroke-linecap="round">'
        '<path d="M88 ${108 + dy} q10 8 20 0"/>'
        '<path d="M132 ${108 + dy} q10 8 20 0"/></g>';
  }
  final v = eyeTrait % 4;
  final buf = StringBuffer();
  for (final cx in [98, 142]) {
    buf.write('<ellipse cx="${cx + dx * 0.5}" cy="${108 + dyEye * 0.5}" rx="13" ry="15" fill="#2B2333"/>');
    if (mood == PetMood.sad) {
      buf.write('<path d="M${cx - 14} 96 l28 8" stroke="#2B2333" stroke-width="5" stroke-linecap="round" '
          'transform="${cx > 120 ? 'scale(-1 1) translate(-${2 * cx} 0)' : ''}"/>');
    }
    switch (v) {
      case 1: // sparkle: double highlight
        buf.write('<circle cx="${cx + 4}" cy="103" r="4.5" fill="#FFFFFF"/>'
            '<circle cx="${cx - 4}" cy="112" r="2.5" fill="#FFFFFF" opacity="0.9"/>');
      case 2: // sleepy lids
        buf.write('<path d="M${cx - 13} 101 a13 10 0 0 1 26 0 Z" fill="#2B2333"/>'
            '<circle cx="${cx + 4}" cy="108" r="3.5" fill="#FFFFFF"/>');
      case 3: // star highlight
        buf.write('<path d="M$cx 100 l2.2 5 5 .7 -3.6 3.6 .9 5.2 -4.5 -2.5 -4.5 2.5 .9 -5.2 -3.6 -3.6 5 -.7 Z" fill="#FFFFFF"/>');
      default:
        buf.write(
            '<circle cx="${cx + 4 + dx}" cy="${103 + dyEye}" r="4.5" fill="#FFFFFF"/>');
    }
  }
  return buf.toString();
}

String _mouth(int mouthTrait, {required PetMood mood, required bool chomp, required CreaturePalette p}) {
  if (chomp) {
    return '<ellipse cx="120" cy="136" rx="12" ry="10" fill="#5D3A4A"/>'
        '<ellipse cx="120" cy="140" rx="7" ry="4" fill="#FF8A80"/>';
  }
  if (mood == PetMood.sad) {
    return '<path d="M110 142 q10 -8 20 0" stroke="#2B2333" stroke-width="4" fill="none" stroke-linecap="round"/>';
  }
  if (mood == PetMood.sleepy) {
    return '<circle cx="120" cy="138" r="4.5" fill="#5D3A4A"/>';
  }
  switch (mouthTrait % 4) {
    case 1: // open happy
      return '<path d="M108 132 q12 14 24 0 q-2 12 -12 12 q-10 0 -12 -12 Z" fill="#5D3A4A"/>'
          '<path d="M113 141 q7 5 14 0 q-3 5 -7 5 q-4 0 -7 -5 Z" fill="#FF8A80"/>';
    case 2: // fang
      return '<path d="M106 134 q14 10 28 0" stroke="#2B2333" stroke-width="4" fill="none" stroke-linecap="round"/>'
          '<path d="M112 137 l5 8 l4 -7 Z" fill="#FFFFFF" stroke="#2B2333" stroke-width="1.5"/>';
    case 3: // cat w
      return '<path d="M104 134 q8 8 16 0 q8 8 16 0" stroke="#2B2333" stroke-width="4" fill="none" stroke-linecap="round"/>';
    default:
      return '<path d="M108 134 q12 10 24 0" stroke="#2B2333" stroke-width="4" fill="none" stroke-linecap="round"/>';
  }
}

String _feet(CreaturePalette p) =>
    '<g fill="${p.shade}">'
    '<ellipse cx="98" cy="200" rx="14" ry="8"/>'
    '<ellipse cx="142" cy="200" rx="14" ry="8"/></g>';

String _arms(CreaturePalette p) =>
    '<g fill="${p.body}" stroke="${p.shade}" stroke-width="2.5">'
    '<ellipse cx="66" cy="152" rx="9" ry="15" transform="rotate(18 66 152)"/>'
    '<ellipse cx="174" cy="152" rx="9" ry="15" transform="rotate(-18 174 152)"/></g>';

String _accessory(int accTrait, int stage, CreaturePalette p) {
  final v = accTrait % 4;
  if (v == 0 || (v == 3 && stage < 3)) return '';
  switch (v) {
    case 1: // bow
      return '<g transform="translate(154 74) rotate(24)" stroke="#C2185B" stroke-width="2" fill="#F06292">'
          '<path d="M0 0 C-12 -8 -18 2 -8 8 C-4 10 0 6 0 0 Z"/>'
          '<path d="M0 0 C12 -8 18 2 8 8 C4 10 0 6 0 0 Z"/>'
          '<circle cx="0" cy="2" r="3.5" fill="#EC407A"/></g>';
    case 2: // scarf
      return '<path d="M84 170 C104 182 136 182 156 170 L154 184 C134 194 106 194 86 184 Z" '
          'fill="#7E57C2" stroke="#5E35B1" stroke-width="2.5"/>'
          '<path d="M144 180 l6 16 l10 -4 l-6 -16 Z" fill="#7E57C2" stroke="#5E35B1" stroke-width="2.5"/>';
    default: // tiny crown (adults only)
      return '<g fill="#FFD54F" stroke="#F9A825" stroke-width="2">'
          '<path d="M100 40 L104 24 L112 34 L120 20 L128 34 L136 24 L140 40 Z"/>'
          '<circle cx="104" cy="24" r="2.5"/><circle cx="120" cy="20" r="2.5"/><circle cx="136" cy="24" r="2.5"/></g>';
  }
}

// ── mutation flourishes ───────────────────────────────────────────────────

String _goldenAura(String uid) =>
    '<circle cx="120" cy="130" r="96" fill="url(#auraGrad-$uid)"/>'
    '<g fill="#FFD54F" opacity="0.9">'
    '<circle cx="52" cy="86" r="3"/><circle cx="192" cy="98" r="2.5"/>'
    '<circle cx="66" cy="182" r="2.5"/><circle cx="184" cy="176" r="3"/></g>';

String _crystals(CreaturePalette p) =>
    '<g fill="#B3E5FC" stroke="#4FC3F7" stroke-width="2" stroke-linejoin="round" opacity="0.95">'
    '<path d="M92 66 l7 -18 l7 16 l-7 8 Z"/>'
    '<path d="M134 64 l6 -14 l6 12 l-6 8 Z"/>'
    '<path d="M118 58 l5 -22 l6 20 l-6 8 Z" fill="#E1F5FE"/></g>';

String _starMark(CreaturePalette p) =>
    '<path d="M120 78 l3.5 8 8 1.1 -5.8 5.7 1.4 8.2 -7.1 -4 -7.1 4 1.4 -8.2 -5.8 -5.7 8 -1.1 Z" '
    'fill="#FFF59D" stroke="#FBC02D" stroke-width="2"/>'
    '<g fill="#FFF59D" opacity="0.9">'
    '<circle cx="74" cy="96" r="2.5"/><circle cx="168" cy="90" r="2"/>'
    '<circle cx="182" cy="128" r="2.5"/></g>';

String _zzz() =>
    '<g fill="#B0BEC5" font-family="sans-serif" font-weight="bold" opacity="0.9">'
    '<text x="168" y="72" font-size="20">z</text>'
    '<text x="182" y="56" font-size="15">z</text>'
    '<text x="193" y="44" font-size="11">z</text></g>';

int t0(List<int> traits) => traits.isNotEmpty ? traits[0] : 0;
