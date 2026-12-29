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
      'https://www.bitpont.com/bridge/solana/usdc/$slug/${symbol.toLowerCase()}/#bridgeTicket';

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
const bridgeExamples = [100, 500, 2500, 5000];

typedef BridgeEstimate = ({
  String name,
  int output,
  int minimum,
  int? etaSeconds,
  double? gasUsd,
  int? includedFee,
  int expires,
});

String formatMinimum(int amount) =>
    '${amount ~/ 1000000}.${(amount % 1000000).toString().padLeft(6, '0')}';

int? _units(dynamic value) =>
    value is String && RegExp(r'^[1-9][0-9]{0,9}$').hasMatch(value)
        ? int.tryParse(value)
        : null;

double? _gasUsd(dynamic value) {
  if (value is! String || !RegExp(r'^[0-9]{1,6}(\.[0-9]{1,18})?$').hasMatch(value)) {
    return null;
  }
  return double.tryParse(value);
}

bool _matches(dynamic token, Map<String, Object> expected) =>
    token is Map &&
    token['isVerified'] == true &&
    expected.entries.every((e) => token[e.key] == e.value);

// Use public sample sizes only. No account data or transaction.
Future<List<BridgeEstimate>> fetchMinimums(http.Client client, BridgeAsset asset,
    {int usdc = 100}) async {
  if (!bridgeExamples.contains(usdc)) throw ArgumentError.value(usdc, 'usdc');
  final amount = (usdc * 1000000).toString();
  final request =
      http.Request('POST', Uri.https('www.bitpont.com', '/api/bridge/quote'))
        ..followRedirects = false
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode({
          'inputToken': _usdc,
          'outputToken': asset.destination,
          'amount': amount,
          'slippageBps': 50
        });
  final response = await client.send(request);
  if (response.statusCode != 200) throw const FormatException();
  final result = jsonDecode(await response.stream.bytesToString());
  final echo = result['request'];
  if (!_matches(echo['inputToken'], _usdc) ||
      !_matches(echo['outputToken'], asset.destination) ||
      echo['amount'] != amount ||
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
    final minimum = _units(route['minOutAmount']);
    final output = _units(route['outAmount']);
    if (name == null ||
        expires is! int ||
        expires <= now + 5000 ||
        expires > now + 300000 ||
        minimum == null ||
        output == null ||
        minimum > output ||
        output > usdc * 1100000) {
      continue;
    }
    int? includedFee;
    if (route['provider'] == 'debridge') {
      final fee = route['affiliateFee'];
      // Only label an included charge when both fee fields match the sample.
      if (route['appFeeBps'] != 40 ||
          fee is! Map ||
          fee['basis'] != 'source-input' ||
          fee['chainId'] != _usdc['chainId'] ||
          fee['bps'] != 40 ||
          _units(fee['expectedBaseUnits']) != usdc * 4000) {
        continue;
      }
      includedFee = usdc * 4000;
    }
    final eta = route['etaSeconds'];
    estimates.add((
      name: name,
      output: output,
      minimum: minimum,
      gasUsd: _gasUsd(route['sourceGasUsd']),
      includedFee: includedFee,
      etaSeconds: eta is int && eta > 0 && eta <= 86400 ? eta : null,
      expires: expires
    ));
  }
  return estimates
    ..sort((a, b) {
      final byMinimum = b.minimum.compareTo(a.minimum);
      return byMinimum != 0 ? byMinimum : b.output.compareTo(a.output);
    });
}
