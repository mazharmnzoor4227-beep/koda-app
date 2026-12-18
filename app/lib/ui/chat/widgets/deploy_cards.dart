// In-chat deploy cards, under the agent's reply:
// - Live link card: a website the agent built, published free with no
//   login (ship.page) — Open / Copy / Share, the expiry in plain words,
//   and "Keep it longer" (opens the one-time claim link for the user only;
//   it is never in the share text).
// - Connector connect card: a task needs a connector that is not connected
//   yet — real logo, name, one line why, Connect. Connect runs the official
//   OAuth/MCP flow; only after a real test call succeeds does it say
//   Connected, and then the original task continues by itself. Declining
//   offers the free no-login link instead. Passwords/tokens are never
//   asked for in chat.

import 'dart:async';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:dsh_client/dsh_client.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:share_plus/share_plus.dart';
import 'package:url_launcher/url_launcher.dart';

import '../../../connectors/connector_connect.dart';
import '../../../connectors/remote_connectors.dart';
import '../../../connectors/ship_page.dart';
import '../../../feel/feel.dart';
import '../../../state/artifacts.dart';
import '../../../state/chat_state.dart';
import '../../../state/connection_state.dart' show activeConnectionProvider;
import '../../common/brief_notice.dart';
import '../../theme/app_icons.dart';
import '../../theme/theme.dart';

enum DeployCardKind { publishing, liveLink, connect, notice }

class DeployCard {
  const DeployCard({
    required this.id,
    required this.kind,
    this.link,
    this.connector,
    this.message = '',
    this.websitePath,
    this.continuePrompt,
    this.busy = false,
  });

  final String id;
  final DeployCardKind kind;
  final ShipPageLink? link;
  final RemoteConnector? connector;

  /// Plain-words status/error line on the card.
  final String message;

  /// The built website's entry file on the Host, when known (free-link
  /// fallback and re-publish use it).
  final String? websitePath;

  /// Sent to the agent by itself after a successful connect, so the
  /// original task finishes without the user asking again.
  final String? continuePrompt;

  final bool busy;

  DeployCard copyWith({DeployCardKind? kind, ShipPageLink? link, String? message, bool? busy}) => DeployCard(
    id: id,
    kind: kind ?? this.kind,
    link: link ?? this.link,
    connector: connector,
    message: message ?? this.message,
    websitePath: websitePath,
    continuePrompt: continuePrompt,
    busy: busy ?? this.busy,
  );
}

/// Cards for one conversation, newest last. Kept while the chat is open.
final deployCardsProvider = NotifierProvider.autoDispose.family<DeployCards, List<DeployCard>, String>(DeployCards.new);

class DeployCards extends Notifier<List<DeployCard>> {
  DeployCards(this.sessionId);

  final String sessionId;
  int _next = 0;

  @override
  List<DeployCard> build() => const [];

  String add(DeployCard card) {
    final id = card.id.isEmpty ? 'card-${_next++}' : card.id;
    state = [
      for (final c in state)
        if (c.id != id) c,
      DeployCard(
        id: id,
        kind: card.kind,
        link: card.link,
        connector: card.connector,
        message: card.message,
        websitePath: card.websitePath,
        continuePrompt: card.continuePrompt,
        busy: card.busy,
      ),
    ];
    return id;
  }

  void update(String id, DeployCard Function(DeployCard) change) {
    state = [for (final c in state) c.id == id ? change(c) : c];
  }

  void dismiss(String id) => state = [
    for (final c in state)
      if (c.id != id) c,
  ];

  bool hasConnectCard(RemoteConnector connector) =>
      state.any((c) => c.kind == DeployCardKind.connect && c.connector == connector);
}

/// Whether [text] asks for a permanent/own-account deploy, and with which
/// connector. Returns null when it is not such a request. A named service
/// wins; "permanent" alone offers Cloudflare first.
RemoteConnector? deployConnectorWanted(String text) {
  final lower = text.toLowerCase();
  final deployWords = RegExp(
    r'\b(deploy|publish|live link|permanent|host|hosting|online kar|live kar)\b',
  ).hasMatch(lower);
  if (!deployWords) return null;
  if (lower.contains('vercel')) return RemoteConnector.vercel;
  if (lower.contains('cloudflare')) return RemoteConnector.cloudflare;
  if (RegExp(r'\b(permanent|hamesha|forever|own account|apne account)\b').hasMatch(lower)) {
    return RemoteConnector.cloudflare;
  }
  return null;
}

/// Which connector a task text needs, for the connect-card pattern beyond
/// deploys (GitHub/Notion/Supabase named with a connect/use intent).
RemoteConnector? connectorWanted(String text) {
  final lower = text.toLowerCase();
  for (final connector in RemoteConnector.values) {
    if (lower.contains(connector.id) &&
        RegExp(r'\b(connect|use|deploy|publish|check|open|kar|karo|he|hai)\b').hasMatch(lower)) {
      return connector;
    }
  }
  return deployConnectorWanted(text);
}


/// Instruction prepended when a deploy task runs with an already-connected
/// connector: the grant lives in KODA (official OAuth/MCP), so the agent
/// must not hunt for CLI tokens (~/.vercel, env vars) or ask the user to
/// log in again. It deploys through the connected MCP tools (or ask_dsh,
/// which reaches the engine holding the grant) and verifies the live URL.
String connectedConnectorInstruction(RemoteConnector connector, String task) =>
    '[KODA: ${connector.title} is already connected and authorized in this app '
    'through its official OAuth/MCP sign-in. Do NOT ask me to log in again and '
    'do NOT look for CLI tokens or config folders (such as ~/.vercel or env '
    'variables) — the grant is held by KODA, not by your shell. Deploy using '
    'the connected ${connector.title} MCP tools; if those tools are not in '
    'your tool list, use the ask_dsh tool and ask the KODA engine (which holds '
    'the ${connector.title} grant) to perform the deploy. Then verify the live '
    'URL answers HTTP 200 and give me that exact link. If the deploy fails, '
    'report the real error from the tool, never a login request.]\n\n$task';

/// The cards strip shown at the foot of the chat, under the last reply.
/// Also watches finished turns: a turn that built a website (an .html
/// artifact) is published free right away and its live link card appears —
/// no account, no connector, no asking.
class ChatDeployCards extends ConsumerStatefulWidget {
  const ChatDeployCards({super.key, required this.sessionId, this.onContinue, this.externalArtifacts});

  final String sessionId;
  final Future<void> Function(String prompt)? onContinue;
  final List<TurnArtifacts>? externalArtifacts;

  @override
  ConsumerState<ChatDeployCards> createState() => _ChatDeployCardsState();
}

class _ChatDeployCardsState extends ConsumerState<ChatDeployCards> {
  /// Turns already seen when this chat opened: history is not re-published.
  Set<int>? _seenTurns;

  @override
  Widget build(BuildContext context) {
    final ext = widget.externalArtifacts;
    if (ext != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onArtifacts(ext);
      });
    } else {
      ref.listen(sessionArtifactsProvider(widget.sessionId), (_, next) => _onArtifacts(next));
    }
    final cards = ref.watch(deployCardsProvider(widget.sessionId));
    if (cards.isEmpty) return const SizedBox.shrink();
    return ConstrainedBox(
      constraints: const BoxConstraints(maxHeight: 320),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final card in cards)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: _DeployCardView(sessionId: widget.sessionId, card: card, onContinue: widget.onContinue),
              ),
          ],
        ),
      ),
    );
  }

  void _onArtifacts(List<TurnArtifacts> turns) {
    final seen = _seenTurns;
    if (seen == null) {
      _seenTurns = {for (final t in turns) t.endSeq};
      return;
    }
    for (final turn in turns) {
      if (!seen.add(turn.endSeq)) continue;
      final web = turn.files.where((f) => f.kind == ArtifactKind.web).firstOrNull;
      if (web != null) unawaited(publishWebsiteFree(ref, widget.sessionId, web.path));
    }
  }
}

/// Publishes the website at [entryPath] (Host path) as a free no-login
/// link and shows its card. Multi-file sites in the same folder go as one
/// ZIP; a single HTML file goes as itself. Over the free limits, the card
/// honestly says so and offers the Cloudflare/Vercel connect card instead.
Future<void> publishWebsiteFree(WidgetRef ref, String sessionId, String entryPath) async {
  final cards = ref.read(deployCardsProvider(sessionId).notifier);
  final id = cards.add(
    DeployCard(
      id: 'publish-$entryPath',
      kind: DeployCardKind.publishing,
      message: 'Publishing your free live link…',
      websitePath: entryPath,
      busy: true,
    ),
  );
  try {
    final client = ref.read(activeConnectionProvider).value?.client;
    if (client == null)
      throw const ShipPageException('The local engine is offline, so the website file cannot be read yet.');
    final service = ShipPageService();
    final dir = entryPath.contains('/') ? entryPath.substring(0, entryPath.lastIndexOf('/')) : '.';
    List<String> siblings = const [];
    try {
      final listing = await client.listWorkspace(sessionId, dir.isEmpty ? '.' : dir);
      siblings = [
        for (final e in listing.entries)
          if (e.isFile && !e.name.startsWith('.')) e.name,
      ];
    } catch (_) {
      siblings = const [];
    }
    final ShipPageLink link;
    if (siblings.length > 1 && siblings.any((n) => n.toLowerCase() == 'index.html')) {
      if (siblings.length > ShipPageService.maxZipFiles) {
        throw const ShipPageException(
          'This website has more than 100 files, over the free link limit. '
          'Connect Cloudflare or Vercel to deploy it on your own account instead.',
          tooBig: true,
        );
      }
      final archive = Archive();
      var total = 0;
      for (final name in siblings) {
        final bytes = await client.readFileBytes(sessionId, '$dir/$name', maxBytes: ShipPageService.maxZipBytes);
        total += bytes.length;
        if (total > ShipPageService.maxZipBytes) {
          throw const ShipPageException(
            'This website is bigger than the free link limit (25 MB). '
            'Connect Cloudflare or Vercel to deploy it on your own account instead.',
            tooBig: true,
          );
        }
        archive.add(ArchiveFile.bytes(name, bytes));
      }
      final zip = Uint8List.fromList(ZipEncoder().encode(archive));
      link = await service.publishZip(zip, fileCount: siblings.length);
    } else {
      final bytes = await client.readFileBytes(sessionId, entryPath, maxBytes: ShipPageService.maxHtmlBytes + 1);
      link = await service.publishHtml(bytes);
    }
    cards.update(id, (c) => c.copyWith(kind: DeployCardKind.liveLink, link: link, message: '', busy: false));
  } on ShipPageException catch (error) {
    cards.update(id, (c) => c.copyWith(kind: DeployCardKind.notice, message: error.message, busy: false));
    if (error.tooBig) {
      offerConnectCard(
        ref,
        sessionId,
        RemoteConnector.cloudflare,
        websitePath: entryPath,
        continuePrompt:
            'Cloudflare is now connected. Deploy the website you built ($entryPath) '
            'to my Cloudflare account and give me the live link.',
      );
    }
  } catch (error) {
    cards.update(
      id,
      (c) => c.copyWith(kind: DeployCardKind.notice, message: 'Could not publish the free link: $error', busy: false),
    );
  }
}

/// Shows the connect card for [connector] in this chat (once).
void offerConnectCard(
  WidgetRef ref,
  String sessionId,
  RemoteConnector connector, {
  String? websitePath,
  String? continuePrompt,
}) {
  final cards = ref.read(deployCardsProvider(sessionId).notifier);
  if (cards.hasConnectCard(connector)) return;
  cards.add(
    DeployCard(
      id: 'connect-${connector.id}',
      kind: DeployCardKind.connect,
      connector: connector,
      websitePath: websitePath,
      continuePrompt: continuePrompt,
    ),
  );
}

class _DeployCardView extends ConsumerWidget {
  const _DeployCardView({required this.sessionId, required this.card, this.onContinue});

  final String sessionId;
  final DeployCard card;
  final Future<void> Function(String prompt)? onContinue;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final cards = ref.read(deployCardsProvider(sessionId).notifier);
    return Material(
      color: theme.colorScheme.surfaceContainerHigh,
      shape: Squircle.border(16, side: BorderSide(color: theme.colorScheme.outlineVariant)),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 12, 8, 12),
        child: switch (card.kind) {
          DeployCardKind.publishing => _publishing(context),
          DeployCardKind.liveLink => _liveLink(context, ref),
          DeployCardKind.connect => _connect(context, ref),
          DeployCardKind.notice => _notice(context, dsh),
        },
      ),
    ).withDismiss(() => cards.dismiss(card.id));
  }

  Widget _publishing(BuildContext context) => Row(
    children: [
      const SizedBox.square(dimension: 18, child: CircularProgressIndicator(strokeWidth: 2)),
      const SizedBox(width: 12),
      Expanded(child: Text(card.message, style: Theme.of(context).textTheme.bodyMedium)),
    ],
  );

  Widget _notice(BuildContext context, DshColors dsh) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(AppIcons.error, size: 18, color: dsh.warning),
      const SizedBox(width: 10),
      Expanded(child: Text(card.message, style: Theme.of(context).textTheme.bodyMedium)),
    ],
  );

  Widget _liveLink(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final link = card.link!;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(AppIcons.openLink, size: 18, color: dsh.success),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                link.title ?? 'Your website is live',
                style: theme.textTheme.titleSmall,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        SelectableText(link.url, style: theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.primary)),
        const SizedBox(height: 4),
        Text(
          'This free link works until ${link.expiryWords}. It is a static site '
          'with a small badge — no account needed.',
          style: theme.textTheme.bodySmall?.copyWith(color: dsh.textTertiary),
        ),
        const SizedBox(height: 10),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          children: [
            FilledButton.tonal(
              onPressed: () => unawaited(launchUrl(Uri.parse(link.url), mode: LaunchMode.externalApplication)),
              child: const Text('Open'),
            ),
            OutlinedButton(
              onPressed: () async {
                await Clipboard.setData(ClipboardData(text: link.url));
                if (context.mounted) showBriefNotice(context, 'Link copied');
              },
              child: const Text('Copy'),
            ),
            OutlinedButton(
              onPressed: () => unawaited(
                // Only the live link is shared — never the claim link.
                SharePlus.instance.share(ShareParams(text: link.url, subject: link.title ?? 'Live website')),
              ),
              child: const Text('Share'),
            ),
            TextButton(
              onPressed: () => unawaited(launchUrl(Uri.parse(link.claimUrl), mode: LaunchMode.externalApplication)),
              child: const Text('Keep it longer'),
            ),
          ],
        ),
      ],
    );
  }

  Widget _connect(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    final dsh = DshColors.of(context);
    final connector = card.connector!;
    final state = ref.watch(remoteConnectorStateProvider(connector));
    final connected = state == RemoteConnectorState.connected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            DecoratedBox(
              decoration: ShapeDecoration(
                color: Colors.white,
                shape: Squircle.border(9, side: BorderSide(color: theme.colorScheme.outlineVariant)),
              ),
              child: Image.asset(connector.mark, width: 36, height: 36, filterQuality: FilterQuality.medium),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(connector.title, style: theme.textTheme.titleSmall),
                  Text(
                    connected ? 'Connected' : connector.reason,
                    style: theme.textTheme.bodySmall?.copyWith(color: connected ? dsh.success : dsh.textTertiary),
                  ),
                ],
              ),
            ),
          ],
        ),
        if (card.message.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(card.message, style: theme.textTheme.bodySmall?.copyWith(color: dsh.warning)),
        ],
        if (!connected) ...[
          const SizedBox(height: 10),
          Wrap(
            spacing: 8,
            runSpacing: 4,
            children: [
              FilledButton(
                onPressed: card.busy ? null : () => unawaited(_connectNow(context, ref)),
                child: Text(card.busy ? 'Connecting…' : 'Connect'),
              ),
              TextButton(onPressed: card.busy ? null : () => _decline(ref), child: const Text('Not now')),
            ],
          ),
        ],
      ],
    );
  }

  Future<void> _connectNow(BuildContext context, WidgetRef ref) async {
    final connector = card.connector!;
    final cards = ref.read(deployCardsProvider(sessionId).notifier);
    Feel.tick();
    cards.update(card.id, (c) => c.copyWith(busy: true, message: 'Opening ${connector.title} sign-in…'));
    final result = await connectRemoteConnector(ref, connector);
    switch (result) {
      case ConnectSucceeded():
        cards.update(card.id, (c) => c.copyWith(busy: false, message: ''));
        final prompt = card.continuePrompt;
        if (prompt != null && prompt.isNotEmpty) {
          // The original task continues by itself — no second ask.
          if (onContinue != null) {
            unawaited(onContinue!(prompt));
          } else {
            unawaited(ref.read(chatProvider(sessionId).notifier).send(prompt));
          }
        }
      case ConnectCancelled():
        cards.update(
          card.id,
          (c) => c.copyWith(busy: false, message: 'You cancelled ${connector.title} sign-in, so it is not connected.'),
        );
        _offerFreeLink(ref);
      case ConnectFailed(:final message):
        cards.update(card.id, (c) => c.copyWith(busy: false, message: message));
        _offerFreeLink(ref);
    }
  }

  void _decline(WidgetRef ref) {
    final cards = ref.read(deployCardsProvider(sessionId).notifier);
    cards.update(card.id, (c) => c.copyWith(message: 'No problem — ${card.connector!.title} is not connected.'));
    _offerFreeLink(ref);
  }

  /// After a decline/cancel/failure on a deploy task, the free no-login
  /// link is offered (and published right away when the site is known).
  void _offerFreeLink(WidgetRef ref) {
    final path = card.websitePath;
    if (path != null) {
      unawaited(publishWebsiteFree(ref, sessionId, path));
    }
  }
}

extension on Widget {
  /// A small dismiss cross at the card's top-right.
  Widget withDismiss(VoidCallback onDismiss) => Stack(
    children: [
      this,
      Positioned(
        top: 2,
        right: 2,
        child: IconButton(
          icon: const Icon(AppIcons.close, size: 16),
          visualDensity: VisualDensity.compact,
          onPressed: onDismiss,
        ),
      ),
    ],
  );
}
