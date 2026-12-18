// Sections 7-8: free ship.page live links + in-chat connector connect card
// logic. The ship.page response shape below is the real one (verified with
// a live deploy 2026-12-18); the HTTP layer is faked, nothing is published.

import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'package:dsh_app/connectors/remote_connectors.dart';
import 'package:dsh_app/connectors/ship_page.dart';
import 'package:dsh_app/secrets/secure_storage.dart';
import 'package:dsh_app/ui/chat/widgets/deploy_cards.dart';

class _MemoryStorage extends AppSecureStorage {
  final values = <String, String>{};

  @override
  Future<String?> read({required String key}) async => values[key];

  @override
  Future<void> write({required String key, required String? value}) async {
    if (value == null) {
      values.remove(key);
    } else {
      values[key] = value;
    }
  }
}

void main() {
  group('ship.page publish', () {
    test('parses url/expiry/claim and verifies the live title', () async {
      Uri? deployUri;
      String? contentType;
      final client = MockClient((request) async {
        if (request.url.host == 'ship.page') {
          deployUri = request.url;
          contentType = request.headers['content-type'];
          return http.Response(
            jsonEncode({
              'slug': 'invited-fly-3xtdt',
              'url': 'https://invited-fly-3xtdt.ship.place/',
              'expires_at': '2026-12-25T11:17:49.926Z',
              'claim_token': 'spc_test',
              'claim_url': 'https://ship.page/claim?slug=invited-fly-3xtdt&token=spc_test&via=api',
            }),
            200,
          );
        }
        return http.Response('<html><head><title>My Site</title></head><body>hi</body></html>', 200);
      });
      final link = await ShipPageService(
        client: client,
        storage: _MemoryStorage(),
      ).publishHtml(Uint8List.fromList(utf8.encode('<html></html>')));
      expect(deployUri.toString(), 'https://ship.page/deploy?agent=koda');
      expect(contentType, contains('text/html'));
      expect(link.url, 'https://invited-fly-3xtdt.ship.place/');
      expect(link.title, 'My Site');
      expect(link.expiryWords, contains('Dec 2026'));
      expect(link.claimUrl, contains('claim'));
    });

    test('over-limit HTML is refused honestly before any request', () async {
      var called = false;
      final client = MockClient((request) async {
        called = true;
        return http.Response('{}', 200);
      });
      await expectLater(
        ShipPageService(
          client: client,
          storage: _MemoryStorage(),
        ).publishHtml(Uint8List(ShipPageService.maxHtmlBytes + 1)),
        throwsA(isA<ShipPageException>().having((e) => e.tooBig, 'tooBig', isTrue)),
      );
      expect(called, isFalse);
    });

    test('a dead live link is an error, never shown as live', () async {
      final client = MockClient((request) async {
        if (request.url.host == 'ship.page') {
          return http.Response(
            jsonEncode({
              'slug': 'x',
              'url': 'https://x.ship.place/',
              'expires_at': '2026-12-25T00:00:00Z',
              'claim_token': 'spc_test',
              'claim_url': 'https://ship.page/claim?slug=x&token=spc_test',
            }),
            200,
          );
        }
        return http.Response('gone', 404);
      });
      await expectLater(
        ShipPageService(
          client: client,
          storage: _MemoryStorage(),
        ).publishHtml(Uint8List.fromList(utf8.encode('<html></html>'))),
        throwsA(isA<ShipPageException>()),
      );
    }, timeout: const Timeout(Duration(seconds: 30)));
  });

  group('connector intent', () {
    test('permanent link asks for Cloudflare, named service wins', () {
      expect(deployConnectorWanted('permanent live link do'), RemoteConnector.cloudflare);
      expect(deployConnectorWanted('deploy on vercel'), RemoteConnector.vercel);
      expect(deployConnectorWanted('cloudflare par deploy karo'), RemoteConnector.cloudflare);
      expect(deployConnectorWanted('ek website banao'), isNull);
    });

    test('named connectors are wanted for tasks', () {
      expect(connectorWanted('github connect karo'), RemoteConnector.github);
      expect(connectorWanted('supabase use karo'), RemoteConnector.supabase);
      expect(connectorWanted('hello'), isNull);
    });

    test('every connector has an official https MCP endpoint and a mark', () {
      for (final connector in RemoteConnector.values) {
        expect(connector.mcpUrl, startsWith('https://'));
        expect(connector.mark, 'assets/connectors/${connector.id}.png');
        expect(connector.accountKey, 'mcp:${connector.id}');
      }
      expect(RemoteConnector.vercel.clientId, kodaCimdClientId);
    });
  });
}
