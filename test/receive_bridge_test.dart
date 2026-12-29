import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:on_chain_wallet/future/wallet/network/ethereum/account/pages/bridge_estimate.dart';
import 'package:on_chain_wallet/future/wallet/network/ethereum/account/pages/receive_bridge.dart';

const asset = BridgeAsset.avalancheUsdt;

Map<String, dynamic> route(String provider, String minimum) => {
      'provider': provider,
      'minOutAmount': minimum,
      'outAmount': '99900000',
      'executable': false,
      if (provider == 'debridge') ...{
        'appFeeBps': 40,
        'affiliateFee': {
          'bps': 40,
          'basis': 'source-input',
          'chainId': 'solana:mainnet',
          'expectedBaseUnits': '400000',
        },
      },
      'expiresAt': DateTime.now().millisecondsSinceEpoch + 30000
    };

http.Response response(http.Request request, {bool wrongChain = false}) {
  final echo = jsonDecode(request.body);
  echo['inputToken']['isVerified'] = true;
  echo['outputToken']['isVerified'] = true;
  if (wrongChain) echo['outputToken']['chainId'] = 'evm:1';
  return http.Response(
      jsonEncode({
        'request': echo,
        'routes': [
          route('debridge', '99123456'),
          route('relay', '99500000'),
          route('relay', '99900000')..['expiresAt'] = 0,
          route('mayan', '100000000'),
          route('relay', '42')..['executable'] = true,
          route('debridge', '42')..['appFeeBps'] = 50,
          route('mayan', '42')..['additionalSourceFee'] = {'amount': '123'},
          route('unknown', '99900000')
        ]
      }),
      200);
}

void main() {
  test('Only the built-in mainnet and exact six-decimal token match', () {
    BridgeAsset? match(
            {String chain = '43114',
            String contract = '0x9702230A8EA53601F5CD2DC00FDBC13D4DF4A8C7',
            int decimals = 6,
            bool mainnet = true}) =>
        BridgeAsset.match(
            chain: chain,
            contract: contract,
            symbol: 'USDT',
            decimals: decimals,
            builtInMainnet: mainnet);
    expect(match(), asset);
    expect(match(chain: '1'), isNull);
    expect(match(mainnet: false), isNull);
    expect(match(decimals: 18), isNull);
    expect(match(contract: '0xc7198437980c041c805a1edcba50c1ce5db95118'),
        isNull); // USDT.e
    expect(BridgeAsset.values.map((token) => token.reviewUrl(BridgeInput.usdc)), [
      'https://www.bitpont.com/bridge/solana/usdc/avalanche/usdt/#bridgeTicket',
      'https://www.bitpont.com/bridge/solana/usdc/ethereum/usdt/#bridgeTicket',
      'https://www.bitpont.com/bridge/solana/usdc/ethereum/pyusd/#bridgeTicket',
      'https://www.bitpont.com/bridge/evm-56/usdc/solana/usdc/#bridgeTicket',
    ]);
    for (final token in BridgeAsset.values) {
      expect(
          BridgeAsset.match(
              chain: token.chain,
              contract: token.contract,
              symbol: token.symbol,
              decimals: 6,
              builtInMainnet: true),
          token);
    }
  });

  test('Reject a response for a different destination', () async {
    final client = MockClient((request) async => response(request, wrongChain: true));
    await expectLater(fetchMinimums(client, asset), throwsFormatException);
  });

  test('Public example excludes account data and ranks only valid minimums', () async {
    final client = MockClient((request) async {
      expect(request.url.toString(), 'https://www.bitpont.com/api/bridge/quote');
      expect(request.followRedirects, isFalse);
      expect(jsonDecode(request.body), {
        'inputToken': {
          'chainId': 'solana:mainnet',
          'address': 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v',
          'symbol': 'USDC',
          'decimals': 6,
          'isNative': false
        },
        'outputToken': asset.destination,
        'amount': '100000000',
        'slippageBps': 50
      });
      return response(request);
    });
    final quotes = await fetchMinimums(client, asset);
    expect(quotes.map((q) => q.name), ['Relay', 'deBridge']);
    expect(formatMinimum(quotes.last.minimum), '99.123456');
  });

  testWidgets(
      'No automatic request or launch. Estimates expire and refresh fails closed',
      (tester) async {
    int requests = 0, opens = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
                    asset: asset,
                    recipient: '0x1111111111111111111111111111111111111111',
                    openMarket: (_) {
                      opens++;
                    },
                    createClient: () => MockClient((r) async =>
                        ++requests == 1 ? response(r) : http.Response('', 503)))))));
    await tester.tap(find.text('Receive from Solana USDC'));
    await tester.pumpAndSettle();
    expect(requests, 0);
    expect(find.byType(SelectableText), findsOneWidget);
    await tester.tap(find.text('Compare 100 USDC'));
    await tester.pumpAndSettle();
    expect(requests, 1);
    expect(find.text('99.500000 USDT'), findsOneWidget);
    expect(opens, 0);
    await tester.pump(const Duration(seconds: 31));
    expect(find.textContaining('99.500000'), findsNothing);
    expect(find.textContaining('expired'), findsOneWidget);
    await tester.tap(find.text('Compare 100 USDC'));
    await tester.pumpAndSettle();
    expect(find.textContaining('No current estimates'), findsOneWidget);
    await tester.ensureVisible(find.text('Review routes on Bitpont'));
    await tester.tap(find.text('Review routes on Bitpont'));
    expect(opens, 1);
  });

  testWidgets('Collapsing discards a pending quote', (tester) async {
    final pending = Completer<http.Response>();
    late http.Request request;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
                    asset: asset,
                    recipient: '0x1111111111111111111111111111111111111111',
                    openMarket: (_) {
                      fail('unexpected launch');
                    },
                    createClient: () => MockClient((r) {
                          request = r;
                          return pending.future;
                        }))))));
    final title = find.text('Receive from Solana USDC');
    await tester.tap(title);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare 100 USDC'));
    await tester.pumpAndSettle();
    expect(find.text('Checking quotes…'), findsOneWidget);
    await tester.tap(title);
    await tester.pumpAndSettle();
    pending.complete(response(request));
    await tester.pumpAndSettle();
    await tester.tap(title);
    await tester.pumpAndSettle();
    expect(find.textContaining('99.500000'), findsNothing);
    expect(find.text('Compare 100 USDC'), findsOneWidget);
  });

  test('Reject an unoffered size before contacting the service', () async {
    final client = MockClient((_) async => fail('unexpected request'));
    await expectLater(fetchMinimums(client, asset, size: 101), throwsArgumentError);
  });

  test('Skip malformed or conflicting fees without dropping the other offers',
      () async {
    final client = MockClient((r) async {
      final result = jsonDecode(response(r).body);
      result['routes'] = [
        route('debridge', '99000000')..['affiliateFee']['expectedBaseUnits'] = '400001',
        route('debridge', '99000000')..['affiliateFee']['chainId'] = 'evm:1',
        route('debridge', '99000000')..remove('affiliateFee'),
        route('debridge', '99000000')..['affiliateFee']['bps'] = 41,
        route('debridge', '99000000')..['affiliateFee']['basis'] = 'output',
        route('mayan', '99000000')..['minOutAmount'] = 99000000,
        route('relay', '99000000')..['sourceGasUsd'] = 'NaN',
      ];
      return http.Response(jsonEncode(result), 200);
    });
    final quotes = await fetchMinimums(client, asset);
    expect(quotes.map((q) => q.name), ['Relay']);
  });

  test('Reject a response for a previous sample size', () async {
    final client = MockClient((r) async {
      final result = jsonDecode(response(r).body);
      result['request']['amount'] = '100000000';
      return http.Response(jsonEncode(result), 200);
    });
    await expectLater(fetchMinimums(client, asset, size: 2500), throwsFormatException);
  });

  testWidgets('Each public amount is opt-in. Show output and minimum separately',
      (tester) async {
    final sent = <String>[];
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
                    asset: BridgeAsset.ethereumPyusd,
                    recipient: 'sample',
                    openMarket: (_) => fail('unexpected open'),
                    createClient: () => MockClient((r) async {
                          sent.add(jsonDecode(r.body)['amount']);
                          final result = jsonDecode(response(r).body);
                          result['routes'] = [
                            route('mayan', '2484328595')
                              ..['outAmount'] = '2496812658'
                              ..['etaSeconds'] = 6
                              ..['sourceGasUsd'] = '0.1333',
                            route('debridge', '2484514611')
                              ..['outAmount'] = '2484514611'
                              ..['etaSeconds'] = 21
                              ..['affiliateFee']['expectedBaseUnits'] = '10000000',
                            route('relay', '2400000000')
                              ..['outAmount'] = '2470000000'
                              ..['etaSeconds'] = -1
                              ..['sourceGasUsd'] = '0.00029',
                          ];
                          return http.Response(jsonEncode(result), 200);
                        }))))));
    await tester.tap(find.text('Receive from Solana USDC'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('2500'));
    await tester.pumpAndSettle();
    expect(sent, isEmpty);
    await tester.tap(find.text('Compare 2500 USDC'));
    await tester.pumpAndSettle();
    expect(sent, ['2500000000']);
    expect(find.text('2496.812658 PYUSD'), findsOneWidget);
    expect(find.text('2484.328595 PYUSD'), findsOneWidget);
    expect(find.text('About 6 s'), findsOneWidget);
    expect(find.text('About 21 s'), findsOneWidget);
    expect(find.text('10.00 USDC'), findsOneWidget);
    expect(find.text('0.13 USD'), findsOneWidget);
    expect(find.text('< 0.01 USD'), findsOneWidget);
    expect(find.text('Unknown'), findsOneWidget);
    expect(find.text('About -1 s'), findsNothing);
    expect(tester.getTopLeft(find.text('deBridge')).dy,
        lessThan(tester.getTopLeft(find.text('Mayan')).dy));
    await tester.tap(find.text('5000'));
    await tester.pumpAndSettle();
    expect(find.text('Mayan'), findsNothing);
    expect(find.text('Compare 5000 USDC'), findsOneWidget);
    expect(sent, hasLength(1));
  });

  testWidgets(
      'Changing the sample discards an earlier response without requesting another',
      (tester) async {
    final pending = Completer<http.Response>();
    late http.Request request;
    int calls = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
                    asset: asset,
                    recipient: 'sample',
                    openMarket: (_) => fail('unexpected launch'),
                    createClient: () => MockClient((r) {
                          calls++;
                          request = r;
                          return pending.future;
                        }))))));
    await tester.tap(find.text('Receive from Solana USDC'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Compare 100 USDC'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('500'));
    await tester.pumpAndSettle();
    pending.complete(response(request));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Compare 500 USDC'), findsOneWidget);
    expect(find.text('Relay'), findsNothing);
    expect(find.text('deBridge'), findsNothing);
  });

  test('Solana USDC requires mainnet, the case-sensitive mint and six decimals', () {
    const mint = 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v';
    BridgeAsset? match(
            {String chain = 'solana:mainnet',
            String address = mint,
            int decimals = 6,
            String symbol = 'USDC',
            bool builtIn = true}) =>
        BridgeAsset.match(
            chain: chain,
            builtInMainnet: builtIn,
            contract: address,
            symbol: symbol,
            decimals: decimals);
    expect(match(), BridgeAsset.solanaUsdc);
    expect(match(chain: 'solana:devnet'), isNull);
    expect(match(chain: 'solana:testnet'), isNull);
    expect(match(address: mint.toLowerCase()), isNull);
    expect(match(address: 'So11111111111111111111111111111111111111112'), isNull);
    expect(match(symbol: 'USDC.e'), isNull);
    expect(match(decimals: 18), isNull);
    expect(match(builtIn: false), isNull);
  });

  test('BNB Smart Chain samples preserve 18 decimals and verify the included fee',
      () async {
    const receive = BridgeAsset.solanaUsdc;
    for (final pair in const {
      500: '2000000000000000000',
      1000: '4000000000000000000',
      2500: '10000000000000000000'
    }.entries) {
      final client = MockClient((request) async {
        final echo = jsonDecode(request.body);
        expect(echo, {
          'inputToken': {
            'address': '0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d',
            'chainId': 'evm:56',
            'symbol': 'USDC',
            'decimals': 18,
            'isNative': false
          },
          'outputToken': {
            'address': 'EPjFWdd5AufqSSqeM2qN1xzybapC8G4wEGGkZwyTDt1v',
            'chainId': 'solana:mainnet',
            'symbol': 'USDC',
            'decimals': 6,
            'isNative': false
          },
          'amount': '${pair.key}000000000000000000',
          'slippageBps': 50
        });
        echo['inputToken']['isVerified'] = true;
        echo['outputToken']['isVerified'] = true;
        final correct = route('debridge', '99000000');
        correct['affiliateFee']['chainId'] = 'evm:56';
        correct['affiliateFee']['expectedBaseUnits'] = pair.value;
        final wrongUnits = route('debridge', '99100000');
        wrongUnits['affiliateFee']['chainId'] = 'evm:56';
        final wrongChain = route('debridge', '99200000');
        wrongChain['affiliateFee']['expectedBaseUnits'] = pair.value;
        return http.Response(
            jsonEncode({
              'request': echo,
              'routes': [wrongChain, wrongUnits, correct]
            }),
            200);
      });
      final quotes = await fetchMinimums(client, receive, size: pair.key);
      expect(quotes.single.minimum, 99000000);
      expect(quotes.single.includedFee, pair.key * 4000);
    }
  });

  test('Reject a mislabeled BNB source even if the destination matches', () async {
    final client = MockClient((request) async {
      final echo = jsonDecode(request.body);
      echo['inputToken']['isVerified'] = true;
      echo['inputToken']['decimals'] = 6;
      echo['outputToken']['isVerified'] = true;
      return http.Response(jsonEncode({'request': echo, 'routes': []}), 200);
    });
    await expectLater(fetchMinimums(client, BridgeAsset.solanaUsdc, size: 500),
        throwsFormatException);
  });

  testWidgets('Solana recipients get an opt-in BNB comparison and a local address',
      (tester) async {
    int calls = 0;
    int opened = 0;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
                    asset: BridgeAsset.solanaUsdc,
                    recipient: 'wallet-only',
                    openMarket: (_) => opened++,
                    createClient: () => MockClient((request) async {
                          calls++;
                          expect(request.body, isNot(contains('wallet-only')));
                          expect(jsonDecode(request.body)['amount'],
                              '1000000000000000000000');
                          return response(request);
                        }))))));
    await tester.tap(find.text('Receive from BNB Smart Chain'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Binance-Peg USDC'), findsOneWidget);
    expect(find.text('wallet-only'), findsOneWidget);
    expect(calls, 0);
    await tester.tap(find.text('1000'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Compare 1000 USDC'));
    await tester.tap(find.text('Compare 1000 USDC'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text('Relay'), findsOneWidget);
    expect(find.text('deBridge'), findsNothing);
    expect(opened, 0);
    await tester.ensureVisible(find.text('Review routes on Bitpont'));
    await tester.tap(find.text('Review routes on Bitpont'));
    expect(opened, 1);
  });

  test('Only native Solana USDC can receive a Binance-Peg USDT quote', () async {
    const tether = BridgeInput.usdt;
    const receive = BridgeAsset.solanaUsdc;
    expect(receive.reviewUrl(tether),
        'https://www.bitpont.com/bridge/evm-56/usdt/solana/usdc/#bridgeTicket');
    for (final destination in BridgeAsset.values.where((token) => !token.fromBnb)) {
      expect(() => destination.reviewUrl(tether), throwsArgumentError);
      await expectLater(
          fetchMinimums(MockClient((_) => fail('unexpected request')), destination,
              input: tether),
          throwsArgumentError);
    }
    for (final patch in [
      {'symbol': 'USDC'},
      {'address': '0x8ac76a51cc950d9822d68b83fe1ad97b32cd580d'},
      {'decimals': 6},
    ]) {
      final client = MockClient((req) async {
        final echo = jsonDecode(req.body);
        echo['inputToken'] = {...echo['inputToken'], 'isVerified': true, ...patch};
        echo['outputToken']['isVerified'] = true;
        return http.Response(jsonEncode({'request': echo, 'routes': []}), 200);
      });
      await expectLater(
          fetchMinimums(client, receive, input: tether), throwsFormatException);
    }
  });

  testWidgets(
      'Switching sources invalidates pending and displayed quotes and changes the review form',
      (tester) async {
    final pending = Completer<http.Response>();
    final sent = <http.Request>[];
    final opened = <String>[];
    const receive = BridgeAsset.solanaUsdc;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: ReceiveBridgeView(
      asset: receive,
      recipient: 'local-only',
      openMarket: (source) => opened.add(receive.reviewUrl(source)),
      createClient: () => MockClient((request) async {
        sent.add(request);
        if (sent.length == 1) return pending.future;
        final echo = jsonDecode(request.body);
        echo['inputToken']['isVerified'] = true;
        echo['outputToken']['isVerified'] = true;
        final offer = route('debridge', '993000000')..['outAmount'] = '993000000';
        offer['affiliateFee']['chainId'] = 'evm:56';
        offer['affiliateFee']['expectedBaseUnits'] = '4000000000000000000';
        return http.Response(
            jsonEncode({
              'request': echo,
              'routes': [offer]
            }),
            200);
      }),
    )))));
    Future<void> tap(String label) async {
      final target = find.text(label);
      await tester.ensureVisible(target);
      await tester.pumpAndSettle();
      await tester.tap(target);
      await tester.pumpAndSettle();
    }

    await tap('Receive from BNB Smart Chain');
    await tap('1000');
    await tap('Compare 1000 USDC');
    await tap('USDT');
    expect(sent, hasLength(1));
    pending.complete(response(sent.first));
    await tester.pumpAndSettle();
    expect(find.text('Relay'), findsNothing);
    await tap('Compare 1000 USDT');
    expect(sent, hasLength(2));
    expect(sent.last.body, isNot(contains('local-only')));
    final request = jsonDecode(sent.last.body);
    expect(request['inputToken'], {
      'chainId': 'evm:56',
      'address': '0x55d398326f99059ff775485246999027b3197955',
      'symbol': 'USDT',
      'decimals': 18,
      'isNative': false
    });
    expect(request['amount'], '1000000000000000000000');
    expect(request['outputToken'], receive.destination);
    expect(find.text('4.00 USDT'), findsOneWidget);
    expect(find.text('993.000000 USDC'), findsNWidgets(2));
    await tap('Review routes on Bitpont');
    await tap('USDC');
    expect(find.text('4.00 USDT'), findsNothing);
    expect(find.text('deBridge'), findsNothing);
    await tap('Review routes on Bitpont');
    expect(opened,
        [receive.reviewUrl(BridgeInput.usdt), receive.reviewUrl(BridgeInput.usdc)]);
    expect(sent, hasLength(2));
  });
}
