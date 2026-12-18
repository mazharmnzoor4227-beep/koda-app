// Free no-login live website links via ship.page: POST the built site,
// get a live https://<slug>.ship.place/ URL back. No account, no API key,
// no connector — so a website KODA builds can always be opened live.
//
// Honest limits (verified 2026-12-18 with a real deploy): static sites
// only, the free link expires after about 7 days and carries a small
// badge, single HTML up to 10 MB, ZIP up to 25 MB / 100 files. The response
// carries a one-time claim_token + claim_url; anyone holding claim_url can
// claim the page, so both are stored only in secure on-device storage and
// claim_url is opened only for the user inside the app — never put in a
// share text.

import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import '../secrets/secure_storage.dart';

/// A published free link, as ship.page reported it.
class ShipPageLink {
  const ShipPageLink({
    required this.url,
    required this.slug,
    required this.expiresAt,
    required this.claimUrl,
    this.title,
  });

  final String url;
  final String slug;

  /// When the free link stops working (about 7 days after publishing).
  final DateTime expiresAt;

  /// One-time claim link: opens ship.page so the user can keep the page in
  /// a free account (30 days). Secret — never share this.
  final String claimUrl;

  /// The live page's <title>, read back during verification.
  final String? title;

  /// "25 Dec 2026" — the expiry in plain words for the link card.
  String get expiryWords {
    const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
    final local = expiresAt.toLocal();
    return '${local.day} ${months[local.month - 1]} ${local.year}';
  }
}

/// Why publishing did not produce a live link, in plain words.
class ShipPageException implements Exception {
  const ShipPageException(this.message, {this.tooBig = false});

  final String message;

  /// The site is over ship.page's size/file limits: offer a real connector
  /// (Cloudflare/Vercel connect card) instead of retrying here.
  final bool tooBig;

  @override
  String toString() => message;
}

class ShipPageService {
  ShipPageService({http.Client? client, AppSecureStorage? storage})
    : _client = client ?? http.Client(),
      _storage = storage ?? const AppSecureStorage();

  final http.Client _client;
  final AppSecureStorage _storage;

  static const int maxHtmlBytes = 10 * 1024 * 1024;
  static const int maxZipBytes = 25 * 1024 * 1024;
  static const int maxZipFiles = 100;

  /// AI agents must name themselves: the ?agent= parameter is required.
  static final Uri _deployUri = Uri.parse('https://ship.page/deploy?agent=koda');

  static String _claimKey(String slug) => 'ship_page_claim_$slug';

  /// Publishes one self-contained HTML file. Verifies the live link opens
  /// (HTTP 200) before returning it; a dead link is an error, not a card.
  Future<ShipPageLink> publishHtml(Uint8List html) async {
    if (html.length > maxHtmlBytes) {
      throw const ShipPageException(
        'This page is bigger than the free link limit (10 MB for one HTML file). '
        'Connect Cloudflare or Vercel to deploy it on your own account instead.',
        tooBig: true,
      );
    }
    return _publish(html, 'text/html');
  }

  /// Publishes a multi-file static site as a ZIP (index.html at its root).
  Future<ShipPageLink> publishZip(Uint8List zip, {required int fileCount}) async {
    if (zip.length > maxZipBytes || fileCount > maxZipFiles) {
      throw const ShipPageException(
        'This website is bigger than the free link limit (25 MB / 100 files). '
        'Connect Cloudflare or Vercel to deploy it on your own account instead.',
        tooBig: true,
      );
    }
    return _publish(zip, 'application/zip');
  }

  Future<ShipPageLink> _publish(Uint8List body, String contentType) async {
    final http.Response response;
    try {
      response = await _client
          .post(_deployUri, headers: {'Content-Type': contentType}, body: body)
          .timeout(const Duration(seconds: 60));
    } catch (error) {
      throw ShipPageException('Could not reach the free link service: $error');
    }
    if (response.statusCode != 200) {
      final detail = _errorDetail(response.body);
      throw ShipPageException(
        'The free link service refused this website (HTTP ${response.statusCode})'
        '${detail.isEmpty ? '' : ': $detail'}',
        tooBig: response.statusCode == 413,
      );
    }
    final Map<String, Object?> json;
    try {
      json = (jsonDecode(response.body) as Map).cast<String, Object?>();
    } catch (_) {
      throw const ShipPageException('The free link service sent an unreadable reply.');
    }
    final url = json['url'];
    final slug = json['slug'];
    final claimUrl = json['claim_url'];
    final expiresAt = DateTime.tryParse('${json['expires_at'] ?? ''}');
    if (url is! String || slug is! String || claimUrl is! String || expiresAt == null) {
      throw const ShipPageException('The free link service reply was missing the live link.');
    }
    // Keep the one-time claim secret on this device, next to its URL.
    await _storage.write(
      key: _claimKey(slug),
      value: jsonEncode({
        'url': url,
        'claim_url': claimUrl,
        'claim_token': json['claim_token'],
        'expires_at': expiresAt.toIso8601String(),
      }),
    );
    final title = await _verifyLive(url);
    return ShipPageLink(url: url, slug: slug, expiresAt: expiresAt, claimUrl: claimUrl, title: title);
  }

  /// Opens the live link and reads its title. Throws when it does not
  /// answer HTTP 200, so a dead link is never shown as live.
  Future<String?> _verifyLive(String url) async {
    // A just-published page can take a moment to answer; try a few times.
    Object? lastError;
    for (var attempt = 0; attempt < 4; attempt++) {
      if (attempt > 0) await Future<void>.delayed(Duration(seconds: attempt * 2));
      try {
        final response = await _client.get(Uri.parse(url)).timeout(const Duration(seconds: 20));
        if (response.statusCode == 200) {
          final match = RegExp(r'<title[^>]*>([^<]*)</title>', caseSensitive: false).firstMatch(response.body);
          final title = match?.group(1)?.trim();
          return (title == null || title.isEmpty) ? null : title;
        }
        lastError = 'HTTP ${response.statusCode}';
      } catch (error) {
        lastError = error;
      }
    }
    throw ShipPageException(
      'The page was published but the live link did not open ($lastError). '
      'It is saved on this device; try again in a minute.',
    );
  }

  String _errorDetail(String body) {
    try {
      final json = jsonDecode(body);
      if (json is Map) {
        final detail = json['error'] ?? json['message'];
        if (detail is String && detail.isNotEmpty) return detail;
      }
    } catch (_) {
      // Not JSON; the status code alone is the honest detail.
    }
    return '';
  }
}
