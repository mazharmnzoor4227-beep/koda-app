import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../diagnostics/app_error_log.dart';
import '../../diagnostics/diagnostics_channel.dart';
import '../../state/app_info.dart';
import '../common/brief_notice.dart';
import '../shell/page_frame.dart';
import '../theme/app_icons.dart';
import 'settings_widgets.dart';

/// Persistent crash & fatal-error viewer stored on disk (`koda_crash.log`),
/// combined with recent in-memory Flutter errors for diagnosing crashes on device.
class CrashLogPage extends ConsumerStatefulWidget {
  const CrashLogPage({super.key});

  @override
  ConsumerState<CrashLogPage> createState() => _CrashLogPageState();
}

class _CrashLogPageState extends ConsumerState<CrashLogPage> {
  String _nativeLog = '';
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  Future<void> _reload() async {
    setState(() => _loading = true);
    final raw = await ref.read(diagnosticsChannelProvider).crashLog();
    if (!mounted) return;
    setState(() {
      _nativeLog = raw;
      _loading = false;
    });
  }

  String _combinedText() {
    final mem = appErrorLog.snapshot();
    final b = StringBuffer();
    b.writeln('KODA ${AppInfo.version} Crash Log');
    if (_nativeLog.trim().isNotEmpty) {
      b.writeln('\n--- Persistent Native & Dart Crash Log ---');
      b.writeln(_nativeLog.trimRight());
    }
    if (mem.isNotEmpty) {
      b.writeln('\n--- In-Memory Session Errors (${mem.length}) ---');
      for (final r in mem.reversed) {
        b.writeln('[${r.at.toIso8601String()}] (${r.source.name}) ${r.message}');
        if (r.stack.isNotEmpty) b.writeln(r.stack);
        b.writeln();
      }
    }
    return b.toString().trim();
  }

  Future<void> _copy() async {
    final text = _combinedText();
    if (text.isEmpty) {
      showBriefNotice(context, 'No crash records to copy.');
      return;
    }
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) showBriefNotice(context, 'Crash log copied.');
  }

  Future<void> _share() async {
    final text = _combinedText();
    if (text.isEmpty) {
      showBriefNotice(context, 'No crash records to share.');
      return;
    }
    final ok = await ref.read(diagnosticsChannelProvider).shareCrashLog(
      title: 'KODA ${AppInfo.version} Crash Log',
      text: text,
    );
    if (!ok && mounted) {
      await Clipboard.setData(ClipboardData(text: text));
      if (mounted) showBriefNotice(context, 'Crash log copied.');
    }
  }

  Future<void> _clear() async {
    await ref.read(diagnosticsChannelProvider).clearCrashLog();
    if (!mounted) return;
    setState(() => _nativeLog = '');
    showBriefNotice(context, 'Crash log cleared.');
  }

  @override
  Widget build(BuildContext context) {
    final mem = appErrorLog.snapshot();
    final hasAny = _nativeLog.trim().isNotEmpty || mem.isNotEmpty;
    final body = hasAny ? _combinedText() : '';

    return AppPage.list(
      title: 'Crash Log',
      subtitle: const Text('Saved on device across restarts for diagnosing native & wake-word crashes'),
      actions: [
        IconButton(
          tooltip: 'Refresh',
          icon: Icon(AppIcons.restart, size: 20),
          onPressed: _reload,
        ),
        IconButton(
          tooltip: 'Copy',
          icon: Icon(AppIcons.copy, size: 20),
          onPressed: hasAny ? _copy : null,
        ),
        IconButton(
          tooltip: 'Share',
          icon: Icon(AppIcons.share, size: 20),
          onPressed: hasAny ? _share : null,
        ),
      ],
      children: [
        SettingsSection(
          title: 'Actions',
          children: [
            SettingsTile(
              icon: AppIcons.copy,
              title: 'Copy crash log',
              subtitle: hasAny ? 'Copy full redacted crash report to clipboard' : 'No crashes recorded yet',
              onTap: hasAny ? _copy : null,
            ),
            SettingsTile(
              icon: AppIcons.share,
              title: 'Share crash log',
              subtitle: 'Send crash report via Android share sheet',
              onTap: hasAny ? _share : null,
            ),
            SettingsTile(
              icon: AppIcons.delete,
              title: 'Clear crash log',
              subtitle: 'Remove saved crash history from this device',
              onTap: _nativeLog.trim().isNotEmpty ? _clear : null,
            ),
          ],
        ),
        SettingsSection(
          title: 'Log Output',
          children: [
            Padding(
              padding: const EdgeInsets.all(14),
              child: _loading
                  ? const Center(
                      child: Padding(
                        padding: EdgeInsets.symmetric(vertical: 20),
                        child: CircularProgressIndicator(strokeWidth: 2, strokeCap: StrokeCap.round),
                      ),
                    )
                  : hasAny
                  ? SelectableText(
                      body,
                      style: TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 11.5,
                        height: 1.4,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    )
                  : Padding(
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      child: Text(
                        'No native or wake-word crashes recorded on this device.',
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ],
    );
  }
}
