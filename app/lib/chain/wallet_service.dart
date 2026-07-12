import 'dart:async';
import 'dart:typed_data';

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
    final result = await _withScenario((client) async {
      if (_authToken != null) {
        try {
          return await client.reauthorize(
            identityUri: _identityUri,
            iconUri: _iconUri,
            identityName: _identityName,
            authToken: _authToken!,
          );
        } on Exception {
          // Token expired/revoked — fall through to a fresh authorize.
        }
      }
      return client.authorize(
        identityUri: _identityUri,
        iconUri: _iconUri,
        identityName: _identityName,
        cluster: 'devnet',
      );
    });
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
      await client.reauthorize(
        identityUri: _identityUri,
        iconUri: _iconUri,
        identityName: _identityName,
        authToken: _authToken!,
      );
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
    final scenario = await LocalAssociationScenario.create();
    // Fire-and-forget: launches the wallet. Awaiting this before start()
    // deadlocks — start() is what boots the association server.
    unawaited(scenario.startActivityForResult(null));
    try {
      final client = await scenario.start();
      return await action(client);
    } finally {
      await scenario.close();
    }
  }

  static final _identityUri = Uri.parse('https://hatchi.avici.club');
  static final _iconUri = Uri.parse('favicon.ico');
  static const _identityName = 'Hatchi';
}
