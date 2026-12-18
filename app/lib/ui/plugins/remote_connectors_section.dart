// Deploy & services: Cloudflare, Vercel, GitHub, Notion and Supabase as
// real one-tap connectors (official remote MCP + OAuth). Connect opens the
// service's official authorize page; Connected shows only after a real
// MCP test call answers. The same flow backs the in-chat connect card.

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../connectors/connector_connect.dart';
import '../../connectors/remote_connectors.dart';
import '../../feel/feel.dart';
import '../common/brief_notice.dart';
import '../common/fade_in.dart';
import '../common/list_page_row.dart';
import '../theme/theme.dart';

class RemoteConnectorsSection extends ConsumerStatefulWidget {
  const RemoteConnectorsSection({super.key});

  @override
  ConsumerState<RemoteConnectorsSection> createState() => _RemoteConnectorsSectionState();
}

class _RemoteConnectorsSectionState extends ConsumerState<RemoteConnectorsSection> {
  final _busy = <String>{};

  Future<void> _connect(RemoteConnector connector) async {
    Feel.tick();
    setState(() => _busy.add(connector.id));
    final result = await connectRemoteConnector(ref, connector);
    if (!mounted) return;
    setState(() => _busy.remove(connector.id));
    showBriefNotice(context, switch (result) {
      ConnectSucceeded(:final toolCount) =>
        '${connector.title} connected${toolCount > 0 ? ' · $toolCount tools ready' : ''}',
      ConnectCancelled() => '${connector.title} sign-in cancelled — not connected',
      ConnectFailed(:final message) => message,
    });
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 24),
      child: ListPageCard(
        title: 'Deploy & services',
        children: FadeInList.wrap([for (final connector in RemoteConnector.values) _row(context, connector)]),
      ),
    );
  }

  Widget _row(BuildContext context, RemoteConnector connector) {
    final dsh = DshColors.of(context);
    final state = ref.watch(remoteConnectorStateProvider(connector));
    final busy = _busy.contains(connector.id);
    final (subtitle, color) = switch (state) {
      RemoteConnectorState.connected => ('Connected', dsh.success),
      RemoteConnectorState.engineOffline => ('Engine offline — start it to connect', dsh.warning),
      RemoteConnectorState.notConnected => (connector.blurb, null),
    };
    return ListPageRow(
      key: ValueKey('remote-connector-${connector.id}'),
      leading: DecoratedBox(
        decoration: ShapeDecoration(
          color: Colors.white,
          shape: Squircle.border(9, side: BorderSide(color: Theme.of(context).colorScheme.outlineVariant)),
        ),
        child: Image.asset(connector.mark, width: 36, height: 36, filterQuality: FilterQuality.medium),
      ),
      leadingWidth: 40,
      title: connector.title,
      subtitle: subtitle,
      subtitleColor: color,
      subtitleMaxLines: 2,
      trailing: busy
          ? const SizedBox.square(dimension: 16, child: CircularProgressIndicator(strokeWidth: 1.8))
          : state == RemoteConnectorState.connected
          ? Icon(Icons.check_circle, size: 20, color: dsh.success)
          : OutlinedButton(
              style: OutlinedButton.styleFrom(
                minimumSize: const Size(0, 32),
                padding: const EdgeInsets.symmetric(horizontal: 14),
                visualDensity: VisualDensity.compact,
              ),
              onPressed: state == RemoteConnectorState.engineOffline ? null : () => unawaited(_connect(connector)),
              child: const Text('Connect'),
            ),
    );
  }
}
