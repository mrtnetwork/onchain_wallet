import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:on_chain_wallet/future/state_managment/extension/extension.dart';

import 'bridge_estimate.dart';

class ReceiveBridgeView extends StatefulWidget {
  const ReceiveBridgeView(
      {required this.asset,
      required this.recipient,
      required this.openMarket,
      this.createClient = http.Client.new,
      super.key});

  final BridgeAsset asset;
  final String recipient;
  final VoidCallback openMarket;
  final http.Client Function() createClient;

  @override
  State<ReceiveBridgeView> createState() => _ReceiveBridgeViewState();
}

class _ReceiveBridgeViewState extends State<ReceiveBridgeView> {
  http.Client? _client;
  Timer? _expiry;
  List<BridgeEstimate>? _quotes;
  bool _expired = false;

  void _clear() {
    _expiry?.cancel();
    _client?.close();
    _client = null;
    _quotes = null;
    _expired = false;
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  Future<void> _compare() async {
    if (_client != null) return;
    final client = widget.createClient();
    setState(() {
      _clear();
      _client = client;
    });
    try {
      final results =
          await fetchMinimums(client, widget.asset).timeout(const Duration(seconds: 15));
      if (!mounted || client != _client) return;
      _quotes = results;
      if (results.isNotEmpty) {
        final firstExpiry = results.map((q) => q.expires).reduce((a, b) => a < b ? a : b);
        _expiry = Timer(
            Duration(milliseconds: firstExpiry - DateTime.now().millisecondsSinceEpoch),
            () {
          setState(() {
            _quotes = null;
            _expired = true;
          });
        });
      }
    } catch (_) {
      if (client == _client) _quotes = const [];
    } finally {
      client.close();
      if (mounted && client == _client) setState(() => _client = null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final quotes = _quotes;
    return ExpansionTile(
      title: Text('bridge_sol_usdc'.tr),
      onExpansionChanged: (open) {
        if (!open) setState(_clear);
      },
      childrenPadding: const EdgeInsets.all(12),
      children: [
        Text('bridge_review'.tr.replaceOne(asset.symbol).replaceTwo(
            (asset.chain == '1' ? 'bridge_ethereum' : 'bridge_avalanche').tr)),
        const SizedBox(height: 8),
        SelectableText(widget.recipient, style: Theme.of(context).textTheme.titleSmall),
        if (!kIsWeb) ...[
          const SizedBox(height: 8),
          Text('bridge_example'.tr),
          const SizedBox(height: 4),
          OutlinedButton(
            onPressed: _client == null ? _compare : null,
            child: Text((_client == null ? 'bridge_check' : 'bridge_checking').tr),
          ),
          if (_expired) Text('bridge_expired'.tr),
          if (quotes != null && quotes.isEmpty) Text('bridge_unavailable'.tr),
          if (quotes != null && quotes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('bridge_minimum'.tr, style: Theme.of(context).textTheme.labelLarge),
            const Divider(),
            for (final quote in quotes)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 3),
                child: Row(children: [
                  Expanded(child: Text(quote.name)),
                  const SizedBox(width: 8),
                  Expanded(
                      flex: 2,
                      child: Text('${formatMinimum(quote.minimum)} ${asset.symbol}',
                          textAlign: TextAlign.end,
                          style: Theme.of(context).textTheme.titleSmall)),
                ]),
              ),
            const Divider(),
          ],
        ],
        const SizedBox(height: 8),
        Text('bridge_costs'.tr, style: Theme.of(context).textTheme.bodySmall),
        TextButton.icon(
          onPressed: widget.openMarket,
          icon: const Icon(Icons.open_in_new),
          label: Text('bridge_review_market'.tr),
        )
      ],
    );
  }
}
