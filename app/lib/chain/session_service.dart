import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';
import 'package:solana/solana.dart';

/// Device-local ephemeral session keypair. The wallet authorizes it once
/// (create_session); afterwards feed/play/rest are signed locally with no
/// wallet prompt and pay zero fees on the ER.
class SessionService {
  Ed25519HDKeyPair? _keypair;
  int _expiry = 0;

  Ed25519HDKeyPair? get keypair => _keypair;
  int get expiry => _expiry;

  bool get isLikelyValid =>
      _keypair != null &&
      DateTime.now().millisecondsSinceEpoch ~/ 1000 < _expiry - 60;

  static const _prefsKeySeed = 'session_seed';
  static const _prefsKeyExpiry = 'session_expiry';

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final seed = prefs.getString(_prefsKeySeed);
    _expiry = prefs.getInt(_prefsKeyExpiry) ?? 0;
    if (seed != null) {
      _keypair = await Ed25519HDKeyPair.fromPrivateKeyBytes(
        privateKey: base64Decode(seed),
      );
    }
  }

  /// Create a fresh keypair to be authorized on-chain until [expiryTs].
  Future<Ed25519HDKeyPair> rotate(int expiryTs) async {
    final random = await Ed25519HDKeyPair.random();
    final data = await random.extract();
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKeySeed, base64Encode(data.bytes));
    await prefs.setInt(_prefsKeyExpiry, expiryTs);
    _keypair = random;
    _expiry = expiryTs;
    return random;
  }

  Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKeySeed);
    await prefs.remove(_prefsKeyExpiry);
    _keypair = null;
    _expiry = 0;
  }
}
