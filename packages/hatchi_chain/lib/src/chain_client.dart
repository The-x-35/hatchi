import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:solana/dto.dart' hide Instruction;
import 'package:solana/encoder.dart';
import 'package:solana/solana.dart';

import 'endpoints.dart';
import 'hatchi_program.dart';

/// Dual-connection client: base layer for init/delegate, ER for actions.
class HatchiChainClient {
  HatchiChainClient(this.endpoints)
      : baseRpc = RpcClient(endpoints.baseRpc),
        erRpc = RpcClient(endpoints.erRpc);

  final HatchiEndpoints endpoints;
  final RpcClient baseRpc;
  final RpcClient erRpc;

  /// Compile, sign (fee payer = signers.first), and send a transaction.
  /// ER transactions use skipPreflight per MagicBlock guidance.
  Future<String> signAndSend(
    RpcClient rpc,
    List<Instruction> instructions,
    List<Ed25519HDKeyPair> signers, {
    bool skipPreflight = false,
  }) async {
    final blockhash = await rpc.getLatestBlockhash(
      commitment: Commitment.confirmed,
    );
    final compiled = Message(instructions: instructions).compile(
      recentBlockhash: blockhash.value.blockhash,
      feePayer: signers.first.publicKey,
    );
    final signatures = await Future.wait(
      signers.map((s) => s.sign(compiled.toByteArray())),
    );
    final tx = SignedTx(compiledMessage: compiled, signatures: signatures);
    return rpc.sendTransaction(
      tx.encode(),
      skipPreflight: skipPreflight,
      preflightCommitment: Commitment.confirmed,
    );
  }

  /// Poll until a signature reaches `confirmed` on the given RPC.
  Future<void> confirm(RpcClient rpc, String signature,
      {Duration timeout = const Duration(seconds: 30)}) async {
    final deadline = DateTime.now().add(timeout);
    while (DateTime.now().isBefore(deadline)) {
      final statuses = await rpc.getSignatureStatuses([signature]);
      final st = statuses.value.first;
      if (st != null) {
        if (st.err != null) {
          throw Exception('Transaction $signature failed: ${st.err}');
        }
        if (st.confirmationStatus == Commitment.confirmed ||
            st.confirmationStatus == Commitment.finalized) {
          return;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    throw Exception('Timed out confirming $signature');
  }

  /// Fetch and decode the pet account from the given RPC (base or ER).
  Future<Pet?> fetchPet(RpcClient rpc, Ed25519HDPublicKey petAddress) async {
    final info = await rpc.getAccountInfo(
      petAddress.toBase58(),
      commitment: Commitment.confirmed,
      encoding: Encoding.base64,
    );
    final value = info.value;
    if (value == null) return null;
    final data = value.data;
    if (data is! BinaryAccountData) return null;
    try {
      return Pet.fromAccountData(Uint8List.fromList(data.data));
    } catch (_) {
      // Older account layout — undecodable under the current schema.
      return null;
    }
  }

  /// True when the account exists on either layer (regardless of layout).
  Future<bool> petAccountExists(Ed25519HDPublicKey address) async {
    for (final rpc in [baseRpc, erRpc]) {
      try {
        final info = await rpc.getAccountInfo(address.toBase58(),
            commitment: Commitment.confirmed, encoding: Encoding.base64);
        if (info.value != null) return true;
      } on Exception {
        // try next
      }
    }
    return false;
  }

  /// Base-layer owner of an account (delegated accounts are owned by the
  /// delegation program).
  Future<String?> baseOwnerOf(Ed25519HDPublicKey address) async {
    final info = await baseRpc.getAccountInfo(
      address.toBase58(),
      commitment: Commitment.confirmed,
      encoding: Encoding.base64,
    );
    return info.value?.owner;
  }

  /// Every pet in the world (for the Nursery). Decodes leniently — skips
  /// accounts that don't parse (e.g. after layout upgrades).
  Future<List<(Ed25519HDPublicKey, Pet)>> listAllPets(RpcClient rpc,
      {int limit = 40}) async {
    final accounts = await rpc.getProgramAccounts(
      KnownPrograms.hatchi,
      encoding: Encoding.base64,
    );
    final pets = <(Ed25519HDPublicKey, Pet)>[];
    for (final acc in accounts) {
      if (pets.length >= limit) break;
      final data = acc.account.data;
      if (data is! BinaryAccountData) continue;
      try {
        pets.add((
          Ed25519HDPublicKey.fromBase58(acc.pubkey),
          Pet.fromAccountData(Uint8List.fromList(data.data)),
        ));
      } catch (_) {
        // old-layout account — skip
      }
    }
    return pets;
  }

  /// MagicBlock router getDelegationStatus — tells whether an account is
  /// delegated and which ER validator (fqdn) hosts it.
  Future<Map<String, dynamic>> delegationStatus(
      Ed25519HDPublicKey address) async {
    final response = await http.post(
      Uri.parse(endpoints.routerRpc),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'jsonrpc': '2.0',
        'id': 1,
        'method': 'getDelegationStatus',
        'params': [address.toBase58()],
      }),
    );
    final body = jsonDecode(response.body) as Map<String, dynamic>;
    if (body['error'] != null) {
      throw Exception('getDelegationStatus error: ${body['error']}');
    }
    return (body['result'] as Map<String, dynamic>?) ?? {};
  }
}
