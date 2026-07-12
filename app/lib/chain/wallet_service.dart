import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:solana/encoder.dart';
import 'package:solana/solana.dart';
import 'package:solana_mobile_client/solana_mobile_client.dart';

/// Mobile Wallet Adapter connection + signing.
///
/// IMPORTANT ordering (deadlock otherwise): create() →
/// startActivityForResult(null) fired WITHOUT await → await start() (boots
/// the local association server the wallet connects back to) → authorize.
class WalletService {
  Ed25519HDPublicKey? _publicKey;
  String? _authToken;

  Ed25519HDPublicKey? get publicKey => _publicKey;
  bool get isConnected => _publicKey != null;

  static const _prefsKeyPubkey = 'wallet_pubkey';
  static const _prefsKeyToken = 'wallet_auth_token';

  Future<void> restore() async {
    final prefs = await SharedPreferences.getInstance();
    final pubkey = prefs.getString(_prefsKeyPubkey);
    _authToken = prefs.getString(_prefsKeyToken);
    if (pubkey != null) {
      _publicKey = Ed25519HDPublicKey.fromBase58(pubkey);
    }
  }

  Future<Ed25519HDPublicKey> connect() async {
    // Always a full authorize with an explicit devnet cluster — legacy
    // reauthorize has no cluster field and reads as mainnet on MWA 2.0
    // wallets (see signTransaction).
    final result = await _withScenario(
      (client) => client.authorize(
        identityUri: _identityUri,
        iconUri: _iconUri,
        identityName: _identityName,
        cluster: _chain,
      ),
    );
    if (result == null) {
      throw Exception('Wallet declined authorization');
    }
    _authToken = result.authToken;
    _publicKey = Ed25519HDPublicKey(result.publicKey.toList());
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsKeyPubkey, _publicKey!.toBase58());
    await prefs.setString(_prefsKeyToken, _authToken!);
    return _publicKey!;
  }

  Future<void> disconnect() async {
    _publicKey = null;
    _authToken = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_prefsKeyPubkey);
    await prefs.remove(_prefsKeyToken);
  }

  /// Have the wallet sign a compiled message; returns the signed transaction
  /// ready to submit to any RPC (base layer or ER).
  ///
  /// NOTE: uses a full authorize(cluster: devnet) per session, NOT
  /// reauthorize — the legacy MWA 1.x reauthorize request carries no cluster,
  /// and MWA 2.0 wallets (Seeker) map that to solana:mainnet, making the
  /// sign sheet claim the app is requesting mainnet.
  Future<SignedTx> signTransaction(CompiledMessage compiled) async {
    final wallet = _publicKey;
    if (wallet == null) throw Exception('Wallet not connected');
    // MWA expects fully serialized transaction bytes; use a zeroed signature
    // placeholder for the wallet to replace.
    final unsigned = SignedTx(
      compiledMessage: compiled,
      signatures: [Signature(List.filled(64, 0), publicKey: wallet)],
    );
    final signed = await _withScenario((client) async {
      final auth = await client.authorize(
        identityUri: _identityUri,
        iconUri: _iconUri,
        identityName: _identityName,
        cluster: _chain,
      );
      if (auth != null) _authToken = auth.authToken;
      return client.signTransactions(
        transactions: [Uint8List.fromList(unsigned.toByteArray().toList())],
      );
    });
    if (signed == null || signed.signedPayloads.isEmpty) {
      throw Exception('Wallet declined to sign');
    }
    return SignedTx.fromBytes(signed.signedPayloads.first.toList());
  }

  /// Runs [action] against a fresh MWA session with the fixed
  /// fire-then-start ordering, always closing the scenario.
  Future<T?> _withScenario<T>(
      Future<T> Function(MobileWalletAdapterClient client) action) async {
    debugPrint('hatchi: creating MWA scenario…');
    final scenario = await LocalAssociationScenario.create();
    // Fire-and-forget: launches the wallet. Awaiting this before start()
    // deadlocks — start() is what boots the association server.
    unawaited(scenario.startActivityForResult(null));
    debugPrint('hatchi: wallet intent fired, starting association…');
    try {
      final client = await scenario.start();
      debugPrint('hatchi: association up — requesting authorization…');
      return await action(client);
    } finally {
      await scenario.close();
    }
  }

  // Shown in the wallet's approval sheet. Override with your real domain:
  //   --dart-define=APP_IDENTITY_URI=https://yourdomain.com
  static final _identityUri = Uri.parse(const String.fromEnvironment(
    'APP_IDENTITY_URI',
    defaultValue: 'https://example.com',
  ));
  static final _iconUri = Uri.parse('favicon.ico');
  static const _identityName = 'Hatchi';

  // MWA 2.0 chain identifier. Older wallets accept legacy 'devnet' in this
  // field; the Seeker wallet ignores the legacy value and defaults to
  // mainnet, but honors the 2.0-style chain id.
  static const _chain = 'devnet';
}
