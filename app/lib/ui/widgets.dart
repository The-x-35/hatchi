import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import 'theme.dart';

class StatBar extends StatelessWidget {
  const StatBar({
    super.key,
    required this.label,
    required this.emoji,
    required this.value,
    required this.color,
  });

  final String label;
  final String emoji;
  final int value;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: [
        Text(emoji, style: const TextStyle(fontSize: 18)),
        const SizedBox(width: 8),
        SizedBox(
          width: 76,
          child: Text(label,
              style: const TextStyle(
                  color: HatchiTheme.textDim, fontWeight: FontWeight.w600)),
        ),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: TweenAnimationBuilder<double>(
              tween: Tween(end: value / 100),
              duration: const Duration(milliseconds: 500),
              curve: Curves.easeOutCubic,
              builder: (context, v, _) => LinearProgressIndicator(
                value: v,
                minHeight: 12,
                backgroundColor: HatchiTheme.surfaceHi,
                valueColor: AlwaysStoppedAnimation(color),
              ),
            ),
          ),
        ),
        const SizedBox(width: 10),
        SizedBox(
          width: 30,
          child: Text('$value',
              textAlign: TextAlign.right,
              style: const TextStyle(fontWeight: FontWeight.w700)),
        ),
      ],
    );
  }
}

/// "Running on Ephemeral Rollup — gasless" indicator.
class GaslessBadge extends StatelessWidget {
  const GaslessBadge({super.key, this.active = true});
  final bool active;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        color: active
            ? const Color(0xFF1F3D2B)
            : HatchiTheme.surfaceHi,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(
            color: active ? const Color(0xFF4CAF7D) : HatchiTheme.textDim,
            width: 1),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(active ? '⚡' : '⏸', style: const TextStyle(fontSize: 12)),
          const SizedBox(width: 4),
          Text(
            active ? 'ER · gasless' : 'base layer',
            style: TextStyle(
              fontSize: 11,
              fontWeight: FontWeight.w700,
              color: active ? const Color(0xFF7BE0A8) : HatchiTheme.textDim,
            ),
          ),
        ],
      ),
    );
  }
}

class RarityChip extends StatelessWidget {
  const RarityChip({super.key, required this.rarity, required this.name});
  final int rarity;
  final String name;

  @override
  Widget build(BuildContext context) {
    final color = HatchiTheme.rarityColors[rarity.clamp(0, 4)];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.16),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color, width: 1.4),
      ),
      child: Text(
        name.toUpperCase(),
        style: TextStyle(
          color: color,
          fontWeight: FontWeight.w800,
          fontSize: 12,
          letterSpacing: 1.4,
        ),
      ),
    );
  }
}

/// Solana Explorer links: base-layer entities directly; ER transactions via
/// the custom-RPC cluster parameter so judges can verify them too.
abstract class ExplorerLinks {
  static Uri baseAddress(String address) => Uri.parse(
      'https://explorer.solana.com/address/$address?cluster=devnet');
  static Uri baseTx(String sig) =>
      Uri.parse('https://explorer.solana.com/tx/$sig?cluster=devnet');
  static Uri erTx(String sig, String erRpc) => Uri.parse(
      'https://explorer.solana.com/tx/$sig?cluster=custom&customUrl=${Uri.encodeComponent(erRpc)}');

  static Future<void> open(Uri uri) =>
      launchUrl(uri, mode: LaunchMode.externalApplication);
}

class LinkTile extends StatelessWidget {
  const LinkTile({super.key, required this.title, required this.uri, this.subtitle});
  final String title;
  final String? subtitle;
  final Uri uri;

  @override
  Widget build(BuildContext context) {
    return ListTile(
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      title: Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
      subtitle: subtitle == null
          ? null
          : Text(subtitle!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: HatchiTheme.textDim, fontSize: 12)),
      trailing: const Icon(Icons.open_in_new, size: 16,
          color: HatchiTheme.textDim),
      onTap: () => ExplorerLinks.open(uri),
    );
  }
}
