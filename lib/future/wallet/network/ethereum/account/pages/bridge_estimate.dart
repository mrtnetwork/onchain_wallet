import 'dart:convert';

import 'package:http/http.dart' as http;

// Pin both chain and issuer. USDT.e and similarly named imports are different assets.
// https://tether.to/en/supported-protocols/
// https://docs.paxos.com/guides/stablecoin/pyusd/mainnet
enum BridgeAsset {
  avalancheUsdt(
      'avalanche', '43114', 'USDT', '0x9702230a8ea53601f5cd2dc00fdbc13d4df4a8c7'),
  ethereumUsdt('ethereum', '1', 'USDT', '0xdac17f958d2ee523a2206206994597c13d831ec7'),
  ethereumPyusd('ethereum', '1', 'PYUSD', '0x6c3ea9036406852006290770bedfcaba0e23a0e8');

  const BridgeAsset(this.slug, this.chain, this.symbol, this.contract);
  final String slug;
  final String chain;
  final String symbol;
  final String contract;

  String get reviewUrl =>
      'https://www.bitpont.com/bridge/solana/usdc/$slug/${symbol.toLowerCase()}/';

  static BridgeAsset? match(
      {required String chain,
      required bool builtInMainnet,
      required String contract,
      required String symbol,
      required int decimals}) {
    if (!builtInMainnet || decimals != 6) return null;
    return values
        .where((a) =>
            a.chain == chain &&
            a.contract == contract.toLowerCase() &&
            a.symbol == symbol)
        .firstOrNull;
  }

  Map<String, Object> get destination => {
        'address': contract,
        'symbol': symbol,
        'chainId': 'evm:$chain',
        'decimals': 6,
        'isNative': false
      };
}

const _usdc = {
  'chainId': 'solana:mainnet',
  'address': 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v',
  'symbol': 'USDC',
  'decimals': 6,
  'isNative': false
};
const _names = {
  'debridge': 'deBridge',
  'relay': 'Relay',
  'mayan': 'Mayan',
  'near-intents': 'NEAR Intents',
  'layerswap': 'Layerswap'
};
typedef BridgeEstimate = ({String name, int minimum, int expires});

String formatMinimum(int amount) =>
    '${amount ~/ 1000000}.${(amount % 1000000).toString().padLeft(6, '0')}';

bool _matches(dynamic token, Map<String, Object> expected) =>
    token is Map &&
    token['isVerified'] == true &&
    expected.entries.every((e) => token[e.key] == e.value);

// A fixed public example. Never include a wallet, balance or transaction.
Future<List<BridgeEstimate>> fetchMinimums(http.Client client, BridgeAsset asset) async {
  final request = http.Request('POST', Uri.https('www.bitpont.com', '/api/bridge/quote'))
    ..followRedirects = false
    ..headers['Content-Type'] = 'application/json'
    ..body = jsonEncode({
      'inputToken': _usdc,
      'outputToken': asset.destination,
      'amount': '100000000',
      'slippageBps': 50
    });
  final response = await client.send(request);
  if (response.statusCode != 200) throw const FormatException();
  final result = jsonDecode(await response.stream.bytesToString());
  final echo = result['request'];
  if (!_matches(echo['inputToken'], _usdc) ||
      !_matches(echo['outputToken'], asset.destination) ||
      echo['amount'] != '100000000' ||
      echo['slippageBps'] != 50) {
    throw const FormatException();
  }
  final now = DateTime.now().millisecondsSinceEpoch;
  final estimates = <BridgeEstimate>[];
  for (final route in result['routes'] as List) {
    if (route is! Map ||
        route['executable'] != false ||
        route['additionalSourceFee'] != null) {
      continue;
    }
    final name = _names[route['provider']];
    final expires = route['expiresAt'];
    final minimum = int.tryParse('${route['minOutAmount']}', radix: 10);
    final output = int.tryParse('${route['outAmount']}', radix: 10);
    if (name == null ||
        expires is! int ||
        expires <= now + 5000 ||
        expires > now + 300000 ||
        minimum == null ||
        output == null ||
        minimum <= 0 ||
        minimum > output ||
        output > 110000000) {
      continue;
    }
    if (name == 'deBridge' && route['appFeeBps'] != 40) continue;
    estimates.add((name: name, minimum: minimum, expires: expires));
  }
  return estimates..sort((a, b) => b.minimum.compareTo(a.minimum));
}
