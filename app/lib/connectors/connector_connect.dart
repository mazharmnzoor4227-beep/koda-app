// Connecting a RemoteConnector for real: add its official MCP endpoint as
// a custom MCP server row on the Host, start the account's connect
// operation (the service's official authorize page opens in the browser),
// wait for the grant, then prove it with a real MCP probe (test call).
// "Connected" is reported only after that probe answers — never before,
// and a cancelled/failed authorize is reported as exactly that.
//
// The OAuth grant and tokens live on the Host under the account key
// (mcp:<id>); the app never sees or asks for a password or token.

import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../state/connection_state.dart' show activeConnectionProvider;
import '../state/custom_mcp_state.dart';
import '../ui/plugins/connector_accounts.dart';
import 'remote_connectors.dart';

/// MCP servers the Host manages, live (same stream the Connectors page
/// watches; kept here so chat cards can read status without that page).
final remoteMcpServersProvider = StreamProvider.autoDispose<List<McpManagedServer>?>((ref) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  return client == null ? Stream.value(null) : client.watchMcpServers();
}, retry: (_, _) => null);

enum RemoteConnectorState {
  /// No row yet, or a row whose account is not signed in.
  notConnected,

  /// Row exists and the Host reports the server connected.
  connected,

  /// The local engine is offline, so nothing can be checked or connected.
  engineOffline,
}

/// Live state of one remote connector, from the Host's own lists.
final remoteConnectorStateProvider = Provider.autoDispose.family<RemoteConnectorState, RemoteConnector>((
  ref,
  connector,
) {
  final client = ref.watch(activeConnectionProvider.select((c) => c.value?.client));
  if (client == null) return RemoteConnectorState.engineOffline;
  final servers = ref.watch(remoteMcpServersProvider).value ?? const <McpManagedServer>[];
  final running = servers.where((s) => s.name == connector.serverName).firstOrNull;
  if (running != null && running.status.state == 'connected') {
    return RemoteConnectorState.connected;
  }
  final accounts = ref.watch(connectorAccountsProvider).value ?? const <ConnectorAccount>[];
  final account = accounts.where((a) => a.key == connector.accountKey).firstOrNull;
  if (account?.phase == 'connected' && running != null) {
    return RemoteConnectorState.connected;
  }
  return RemoteConnectorState.notConnected;
});

sealed class ConnectResult {
  const ConnectResult();
}

/// Authorized and proven by a real MCP test call.
final class ConnectSucceeded extends ConnectResult {
  const ConnectSucceeded(this.toolCount);
  final int toolCount;
}

/// The user cancelled/declined on the authorize page (or closed it).
final class ConnectCancelled extends ConnectResult {
  const ConnectCancelled();
}

/// It did not connect; [message] says why, in plain words.
final class ConnectFailed extends ConnectResult {
  const ConnectFailed(this.message);
  final String message;
}

/// Runs the full connect flow for [connector]. The authorize page opens in
/// the browser through the existing account-operations machinery, whichever
/// surface (chat card, Connectors page) started it.
Future<ConnectResult> connectRemoteConnector(WidgetRef ref, RemoteConnector connector) async {
  final client = ref.read(activeConnectionProvider).value?.client;
  if (client == null) {
    return const ConnectFailed('The local engine is still starting. Try again in a moment.');
  }
  final actions = ref.read(customMcpActionsProvider);
  try {
    final list = await actions.ensure();
    final row = list.servers.where((s) => s.name == connector.serverName).firstOrNull;
    final raw = row?.raw;
    final currentUrl = raw?['url'];
    final currentClientId = (raw?['oauth'] as Map?)?['clientId'];
    if (row == null || currentUrl != connector.mcpUrl || (currentClientId ?? '') != connector.clientId) {
      await actions.save(
        McpServerDraft(
          name: connector.serverName,
          transport: McpTransport.streamableHttp,
          url: connector.mcpUrl,
          auth: McpAuthentication.oauth,
          clientId: connector.clientId,
          scope: connector.scope,
        ),
        base: row,
      );
    } else if (row.state == 'off' || row.state == 'disabled') {
      await actions.setEnabled(row.id, true);
    }
  } on CustomMcpUnavailableException catch (error) {
    return ConnectFailed(switch (error.reason) {
      CustomMcpUnavailable.disconnected => 'The local engine is still starting. Try again in a moment.',
      CustomMcpUnavailable.unsupported => 'This engine version cannot add connectors yet. Update KODA and try again.',
      CustomMcpUnavailable.refused => error.message ?? 'The engine refused to add ${connector.title}.',
    });
  } catch (error) {
    return ConnectFailed('Could not add ${connector.title}: $error');
  }

  // The account appears once the row exists; its connect operation is the
  // one its own display advertises.
  final account = await _waitForAccount(ref, connector);
  if (account == null) {
    return ConnectFailed(
      '${connector.title} was added but its sign-in did not start. Open Plugins → Connectors and tap Connect there.',
    );
  }
  if (account.phase == 'connected') return _prove(ref, connector);

  final advertised = account.display['connect'];
  final operation = advertised is Map && advertised['operation'] is String
      ? advertised['operation'] as String
      : 'connect';
  // Keep the ops watcher alive so the authorize page opens even if the
  // card that started this leaves the screen.
  final ops = ref.read(connectorAccountOpsProvider.notifier);
  final started = await ops.start(account, operation);
  if (!started) {
    return ConnectFailed('Could not start ${connector.title} sign-in. Try again.');
  }
  return _waitForGrant(ref, connector);
}

Future<ConnectorAccount?> _waitForAccount(WidgetRef ref, RemoteConnector connector) async {
  final done = Completer<ConnectorAccount?>();
  final sub = ref.listenManual(connectorAccountsProvider, (_, next) {
    final account = next.value?.where((a) => a.key == connector.accountKey).firstOrNull;
    if (account != null && account.phase != 'checking' && !done.isCompleted) {
      done.complete(account);
    }
  }, fireImmediately: true);
  try {
    return await done.future.timeout(const Duration(seconds: 30), onTimeout: () => null);
  } finally {
    sub.close();
  }
}

/// Waits for the authorize round-trip: connected, failed, or the user
/// backing out (operation ends, still disconnected). Five minutes is the
/// browser sign-in budget; after that it is reported honestly, not spun on.
Future<ConnectResult> _waitForGrant(WidgetRef ref, RemoteConnector connector) async {
  final done = Completer<ConnectResult>();
  var sawOperation = false;
  final sub = ref.listenManual(connectorAccountsProvider, (_, next) {
    if (done.isCompleted) return;
    final account = next.value?.where((a) => a.key == connector.accountKey).firstOrNull;
    if (account == null) return;
    if (account.operationId != null) sawOperation = true;
    switch (account.phase) {
      case 'connected':
        done.complete(_prove(ref, connector));
      case 'failed' || 'unavailable':
        final failure = account.display['failure'];
        final text = failure is Map ? '${failure['text'] ?? ''}' : '';
        done.complete(
          ConnectFailed(
            text.isNotEmpty && !text.contains('{')
                ? text
                : '${connector.title} sign-in failed. '
                      '${connector == RemoteConnector.vercel && kodaCimdIsPlaceholder ? 'Vercel may have rejected ' : ''}'
                      '${connector == RemoteConnector.vercel && kodaCimdIsPlaceholder ? "KODA's client identity, which is not published yet." : 'Try again.'}',
          ),
        );
      case 'disconnected':
        // The operation ran and ended without a grant: cancelled/declined.
        if (sawOperation && account.operationId == null) {
          done.complete(const ConnectCancelled());
        }
    }
  }, fireImmediately: true);
  try {
    return await done.future.timeout(
      const Duration(minutes: 5),
      onTimeout: () => ConnectFailed(
        '${connector.title} sign-in did not finish in 5 minutes. '
        'If you completed it in the browser, check Plugins → Connectors.',
      ),
    );
  } finally {
    sub.close();
  }
}

/// The real test call: an MCP probe against the connected server. Only a
/// probe that answers earns the word Connected.
Future<ConnectResult> _prove(WidgetRef ref, RemoteConnector connector) async {
  final client = ref.read(activeConnectionProvider).value?.client;
  if (client == null) return const ConnectFailed('The local engine went offline during sign-in.');
  try {
    final probe = await client.probeMcpServer(connector.serverName);
    if (probe.ok) return ConnectSucceeded(probe.toolNames.length);
    return ConnectFailed(
      '${connector.title} authorized, but the test call did not answer'
      '${probe.message == null || probe.message!.isEmpty ? '' : ': ${probe.message}'}',
    );
  } catch (error) {
    return ConnectFailed('${connector.title} authorized, but the test call failed: $error');
  }
}
