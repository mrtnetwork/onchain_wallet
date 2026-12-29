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
  final ValueChanged<BridgeInput> openMarket;
  final http.Client Function() createClient;

  @override
  State<ReceiveBridgeView> createState() => _ReceiveBridgeViewState();
}

class _ReceiveBridgeViewState extends State<ReceiveBridgeView> {
  http.Client? _client;
  Timer? _expiry;
  BridgeInput _input = BridgeInput.usdc;
  late int _size = widget.asset.examples.first;

  @override
  void didUpdateWidget(ReceiveBridgeView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.asset != widget.asset || oldWidget.recipient != widget.recipient) {
      _clear();
      _input = BridgeInput.usdc;
      _size = widget.asset.examples.first;
    }
  }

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
          await fetchMinimums(client, widget.asset, size: _size, input: _input)
              .timeout(const Duration(seconds: 15));
      if (!mounted || client != _client) return;
      _quotes = results;
      if (results.isNotEmpty) {
        final firstExpiry =
            results.map((q) => q.expires).reduce((a, b) => a < b ? a : b);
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

  Widget _value(String label, String value) => Row(children: [
        Expanded(child: Text(label)),
        Expanded(flex: 2, child: Text(value, textAlign: TextAlign.end)),
      ]);

  String _gas(double? usd) {
    if (usd == null) return 'bridge_unknown'.tr;
    if (usd > 0 && usd < 0.01) return '< 0.01 USD';
    return '${usd.toStringAsFixed(2)} USD';
  }

  @override
  Widget build(BuildContext context) {
    final asset = widget.asset;
    final quotes = _quotes;
    return ExpansionTile(
      title: Text((asset.fromBnb ? 'bridge_bnb_usdc' : 'bridge_sol_usdc').tr),
      onExpansionChanged: (open) {
        if (!open) setState(_clear);
      },
      childrenPadding: const EdgeInsets.all(12),
      children: [
        if (asset.fromBnb) ...[
          Wrap(spacing: 8, children: [
            for (final token in BridgeInput.values)
              ChoiceChip(
                label: Text(token.symbol),
                selected: token == _input,
                onSelected: (selected) {
                  if (!selected || token == _input) return;
                  setState(() {
                    _clear();
                    _input = token;
                  });
                },
              ),
          ]),
          Text('bridge_bnb_review'.tr.replaceOne(_input.symbol)),
        ] else
          Text('bridge_review'.tr.replaceOne(asset.symbol).replaceTwo(
              (asset.chain == '1' ? 'bridge_ethereum' : 'bridge_avalanche').tr)),
        const SizedBox(height: 8),
        SelectableText(widget.recipient, style: Theme.of(context).textTheme.titleSmall),
        if (!kIsWeb) ...[
          const SizedBox(height: 8),
          Text('bridge_example'.tr),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 6,
            children: [
              for (final size in asset.examples)
                ChoiceChip(
                  showCheckmark: false,
                  label: Text(size.toString()),
                  selected: size == _size,
                  onSelected: (selected) {
                    if (!selected) return;
                    setState(() {
                      _clear();
                      _size = size;
                    });
                  },
                ),
            ],
          ),
          const SizedBox(height: 4),
          OutlinedButton(
            onPressed: _client == null ? _compare : null,
            child: Text(_client == null
                ? 'bridge_check'
                    .tr
                    .replaceOne(_size.toString())
                    .replaceTwo(_input.symbol)
                : 'bridge_checking'.tr),
          ),
          if (_expired) Text('bridge_expired'.tr),
          if (quotes != null && quotes.isEmpty) Text('bridge_unavailable'.tr),
          if (quotes != null && quotes.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text(
                'bridge_sort'.tr.replaceOne(_size.toString()).replaceTwo(_input.symbol),
                style: Theme.of(context).textTheme.labelLarge),
            for (final quote in quotes) ...[
              const Divider(),
              Row(children: [
                Expanded(
                    child: Text(quote.name,
                        style: Theme.of(context).textTheme.titleSmall)),
                if (quote.etaSeconds != null)
                  Text('bridge_eta'.tr.replaceOne(quote.etaSeconds.toString())),
              ]),
              _value('bridge_estimate'.tr,
                  '${formatMinimum(quote.output)} ${asset.symbol}'),
              _value('bridge_minimum'.tr,
                  '${formatMinimum(quote.minimum)} ${asset.symbol}'),
              _value('bridge_gas'.tr, _gas(quote.gasUsd)),
              if (quote.includedFee case final fee?)
                _value('bridge_included'.tr,
                    '${(fee / 1000000).toStringAsFixed(2)} ${_input.symbol}'),
            ],
            const Divider(),
          ],
        ],
        const SizedBox(height: 8),
        Text('bridge_costs'.tr, style: Theme.of(context).textTheme.bodySmall),
        TextButton.icon(
          onPressed: () => widget.openMarket(_input),
          icon: const Icon(Icons.open_in_new),
          label: Text('bridge_review_market'.tr),
        )
      ],
    );
  }
}
