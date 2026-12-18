import 'dart:async';

import 'package:dsh_client/dsh_client.dart' hide OfficialConnector;
import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../connectors/remote_connectors.dart';
import '../ui/plugins/official_connectors.dart';
import 'connection_state.dart';
import 'custom_mcp_state.dart';
import 'mcp_host_servers_state.dart';
import 'plugins_state.dart';

@immutable
class ConnectorCheckSnapshot {
  const ConnectorCheckSnapshot({
    required this.checkedAt,
    required this.engineConnected,
    required this.installedBundles,
    required this.accounts,
    required this.mcpServers,
    required this.customMcp,
    required this.hostMcp,
    required this.elapsedMs,
  });

  final DateTime checkedAt;
  final bool engineConnected;
  final List<PluginBundle> installedBundles;
  final List<ConnectorAccount> accounts;
  final List<McpManagedServer> mcpServers;
  final List<CustomMcpServer> customMcp;
  final List<McpHostServer> hostMcp;
  final int elapsedMs;

  bool get isFresh => DateTime.now().difference(checkedAt) < const Duration(seconds: 15);
}

@immutable
class ConnectorTargetStatus {
  const ConnectorTargetStatus({
    required this.id,
    required this.title,
    required this.installed,
    required this.enabled,
    required this.signedIn,
    required this.summary,
    this.needsEngine = false,
  });

  final String id;
  final String title;
  final bool installed;
  final bool enabled;
  final bool signedIn;
  final String summary;
  final bool needsEngine;
}

/// Parallel + short-TTL cached connector & MCP inspector.
/// Checks installed bundles, connector accounts, and MCP server health in parallel
/// (2s timeout each) instead of stalling main chat on sequential PRoot probes.
class ConnectorStatusCache {
  static ConnectorCheckSnapshot? _cached;
  static Future<ConnectorCheckSnapshot>? _inFlight;

  static void invalidate() {
    _cached = null;
  }

  static Future<ConnectorCheckSnapshot> check(Ref ref, {bool forceRefresh = false}) async {
    final existing = _cached;
    if (!forceRefresh && existing != null && existing.isFresh) {
      return existing;
    }
    final activeFlight = _inFlight;
    if (activeFlight != null) return activeFlight;
    final future = _runCheck(ref);
    _inFlight = future;
    try {
      final result = await future;
      _cached = result;
      return result;
    } finally {
      if (identical(_inFlight, future)) _inFlight = null;
    }
  }

  static Future<ConnectorCheckSnapshot> _runCheck(Ref ref) async {
    final sw = Stopwatch()..start();
    final client = ref.read(activeConnectionProvider).value?.client;
    final installedLocal = ref.read(installedPluginsProvider).value ?? const <PluginBundle>[];
    final customLocal = ref.read(customMcpServersProvider).value?.servers ?? const <CustomMcpServer>[];
    final hostLocal = ref.read(mcpHostServersProvider) ?? const <McpHostServer>[];

    if (client == null) {
      sw.stop();
      return ConnectorCheckSnapshot(
        checkedAt: DateTime.now(),
        engineConnected: false,
        installedBundles: installedLocal,
        accounts: const [],
        mcpServers: const [],
        customMcp: customLocal,
        hostMcp: hostLocal,
        elapsedMs: sw.elapsedMilliseconds,
      );
    }

    Future<List<ConnectorAccount>> readAccounts() async {
      try {
        return await client.watchConnectorAccounts().first.timeout(const Duration(seconds: 2)) ?? const [];
      } catch (_) {
        return const [];
      }
    }

    Future<List<McpManagedServer>> readMcp() async {
      try {
        return await client.watchMcpServers().first.timeout(const Duration(seconds: 2)) ?? const [];
      } catch (_) {
        return const [];
      }
    }

    Future<List<PluginBundle>> readBundles() async {
      if (installedLocal.isNotEmpty) return installedLocal;
      try {
        return await ref.read(installedPluginsProvider.future).timeout(const Duration(seconds: 2)) ?? installedLocal;
      } catch (_) {
        return installedLocal;
      }
    }

    final results = await Future.wait<Object>([
      readBundles(),
      readAccounts(),
      readMcp(),
    ]);

    sw.stop();
    return ConnectorCheckSnapshot(
      checkedAt: DateTime.now(),
      engineConnected: true,
      installedBundles: results[0] as List<PluginBundle>,
      accounts: results[1] as List<ConnectorAccount>,
      mcpServers: results[2] as List<McpManagedServer>,
      customMcp: customLocal,
      hostMcp: hostLocal,
      elapsedMs: sw.elapsedMilliseconds,
    );
  }

  /// Extracts a connector ID if [text] is asking about a connector or MCP server.
  static String? matchConnectorQuery(String text) {
    final lower = text.trim().toLowerCase();
    if (lower.isEmpty) return null;
    if (RegExp(r'\bcloudflare\b').hasMatch(lower)) return 'cloudflare';
    if (RegExp(r'\bvercel\b').hasMatch(lower)) return 'vercel';
    if (RegExp(r'\bgithub\b').hasMatch(lower)) return 'github';
    if (RegExp(r'\bsupabase\b').hasMatch(lower)) return 'supabase';
    if (RegExp(r'\bnotion\b').hasMatch(lower)) return 'notion';
    if (RegExp(r'\bfeishu\b|\blark\b').hasMatch(lower)) return 'feishu';
    if (RegExp(r'\bwecom\b').hasMatch(lower)) return 'wecom';
    if (RegExp(r'\bdingtalk\b').hasMatch(lower)) return 'dingtalk';
    if (RegExp(r'\blinear\b').hasMatch(lower)) return 'linear';
    if (RegExp(r'\b(connectors?|mcp servers?)\b').hasMatch(lower) &&
        RegExp(
          r'\b(check|show|status|list|connected|ready|working|how|doing|are|connect|he|hai|deko|dekho|kya)\b',
        ).hasMatch(lower)) {
      return 'all';
    }
    return null;
  }

  /// True when [text] is asking whether a connector/MCP is connected/ready/working
  /// (status check only, zero tools or LLM tokens needed — e.g. "Notion connect he deko").
  /// False when it asks to inspect or mutate actual workspace content (search/create/edit/delete).
  static bool isStatusOnlyQuery(String text) {
    final target = matchConnectorQuery(text);
    if (target == null) return false;
    final lower = text.trim().toLowerCase();
    final contentAction = RegExp(
      r'\b(search|find|query|create|add|new page|new database|update|edit|delete|remove|summarize|write|fetch pages?|open page|read page|upload|post to)\b',
    ).hasMatch(lower);
    return !contentAction;
  }

  static ConnectorTargetStatus inspectTarget(ConnectorCheckSnapshot snap, String id) {
    if (id == 'all') {
      final enabledConnectors = snap.installedBundles.where((b) => isOfficialConnectorPackage(b.name) && b.enabled).length;
      final connectedAccounts = snap.accounts.where((a) => _accountSignedIn(a)).length;
      final liveMcp = snap.mcpServers
          .where((s) => s.status.state == 'running' || s.status.state == 'connected' || s.status.state == 'ready')
          .length;
      return ConnectorTargetStatus(
        id: 'all',
        title: 'Connectors & MCP',
        installed: enabledConnectors > 0 || snap.mcpServers.isNotEmpty || snap.customMcp.isNotEmpty,
        enabled: enabledConnectors > 0 || liveMcp > 0,
        signedIn: connectedAccounts > 0 || liveMcp > 0,
        needsEngine: !snap.engineConnected,
        summary: !snap.engineConnected
            ? 'Local engine is still offline (${snap.elapsedMs}ms check). Turn on or wait for the engine to inspect live connector accounts.'
            : '$enabledConnectors official connector(s) enabled · $connectedAccounts account(s) connected · $liveMcp MCP server(s) active (checked in parallel in ${snap.elapsedMs}ms).',
      );
    }

    final remote = RemoteConnector.byId(id);
    if (remote != null) return _inspectRemote(snap, remote);
    final official = OfficialConnector.values.where((c) => c.id == id).firstOrNull;
    final title = official != null ? (id == 'notion' ? 'Notion' : id[0].toUpperCase() + id.substring(1)) : id;
    final pkg = official?.packageName ?? '@deepseek-ai/dsh-$id';
    final bundle = snap.installedBundles.where((b) => b.name == pkg).firstOrNull;
    final account = snap.accounts.where((a) => a.packageName == pkg || a.key.toLowerCase().contains(id)).firstOrNull;
    final custom = snap.customMcp.where((m) => m.name.toLowerCase().contains(id)).firstOrNull;
    final hostMcp = snap.hostMcp.where((m) => m.name.toLowerCase().contains(id)).firstOrNull;
    final runningMcp = snap.mcpServers.where((m) => m.name.toLowerCase().contains(id)).firstOrNull;

    final installed = bundle?.installed == true || custom != null || hostMcp != null || runningMcp != null;
    final enabled = bundle?.enabled == true ||
        (custom != null && custom.state != 'disabled' && custom.state != 'off') ||
        runningMcp != null ||
        hostMcp != null;
    final signedIn = _accountSignedIn(account) ||
        runningMcp?.status.state == 'running' ||
        runningMcp?.status.state == 'connected' ||
        runningMcp?.status.state == 'ready';

    if (!snap.engineConnected && !installed) {
      return ConnectorTargetStatus(
        id: id,
        title: title,
        installed: false,
        enabled: false,
        signedIn: false,
        needsEngine: true,
        summary:
            '$title is not connected yet (checked in ${snap.elapsedMs}ms; local engine is offline). Once the engine connects, open Plugins → Connectors to install and sign in to $title.',
      );
    }
    if (!installed) {
      return ConnectorTargetStatus(
        id: id,
        title: title,
        installed: false,
        enabled: false,
        signedIn: false,
        summary:
            '$title connector is not installed (checked in ${snap.elapsedMs}ms). Go to Plugins → Connectors and tap Install next to $title.',
      );
    }
    if (!enabled) {
      return ConnectorTargetStatus(
        id: id,
        title: title,
        installed: true,
        enabled: false,
        signedIn: signedIn,
        summary:
            '$title is installed but turned OFF (checked in ${snap.elapsedMs}ms). Turn its switch ON in Plugins → Connectors.',
      );
    }
    if (!signedIn && bundle != null) {
      return ConnectorTargetStatus(
        id: id,
        title: title,
        installed: true,
        enabled: true,
        signedIn: false,
        summary:
            '$title connector is enabled, but your account is not signed in yet (checked in ${snap.elapsedMs}ms). Open Plugins → Connectors → $title to sign in.',
      );
    }
    return ConnectorTargetStatus(
      id: id,
      title: title,
      installed: true,
      enabled: true,
      signedIn: true,
      summary: '$title is connected and active (verified in parallel in ${snap.elapsedMs}ms).',
    );
  }


  /// A one-tap remote MCP connector (Cloudflare/Vercel/GitHub/Notion/
  /// Supabase): connected only when the Host reports its server connected
  /// or its account signed in with the server present — never guessed.
  static ConnectorTargetStatus _inspectRemote(ConnectorCheckSnapshot snap, RemoteConnector remote) {
    final row = snap.customMcp.where((m) => m.name == remote.serverName).firstOrNull;
    final running = snap.mcpServers.where((m) => m.name == remote.serverName).firstOrNull;
    final account = snap.accounts.where((a) => a.key == remote.accountKey).firstOrNull;
    final connected = running?.status.state == 'connected' ||
        (_accountSignedIn(account) && running != null);
    if (connected) {
      return ConnectorTargetStatus(
        id: remote.id,
        title: remote.title,
        installed: true,
        enabled: true,
        signedIn: true,
        summary: '${remote.title} is connected and active (checked in ${snap.elapsedMs}ms).',
      );
    }
    return ConnectorTargetStatus(
      id: remote.id,
      title: remote.title,
      installed: row != null,
      enabled: row != null && row.state != 'off',
      signedIn: false,
      needsEngine: !snap.engineConnected,
      summary: !snap.engineConnected
          ? '${remote.title} is not connected yet (checked in ${snap.elapsedMs}ms; local engine is offline).'
          : '${remote.title} is not connected yet (checked in ${snap.elapsedMs}ms). Tap Connect on the ${remote.title} card in chat or in Plugins → Connectors — it opens ${remote.title}\'s official sign-in page.',
    );
  }
  static bool _accountSignedIn(ConnectorAccount? account) {
    if (account == null) return false;
    final phase = '${account.display['phase'] ?? ''}'.toLowerCase();
    return phase == 'connected' || phase == 'signed_in' || phase == 'ready' || phase == 'ok';
  }
}

final connectorStatusCheckProvider = Provider<Future<ConnectorCheckSnapshot> Function({bool forceRefresh})>(
  (ref) => ({bool forceRefresh = false}) => ConnectorStatusCache.check(ref, forceRefresh: forceRefresh),
);
