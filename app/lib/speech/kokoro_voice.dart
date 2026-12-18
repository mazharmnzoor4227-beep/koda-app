// Kokoro-82M (int8, sherpa-onnx multi-lang v1.0): the on-device Hindi/Urdu
// read-aloud voice. It downloads itself the first time it is needed
// (~126 MB from the sherpa-onnx GitHub release, SHA-256 pinned), then speaks
// offline. There is no phone-TTS or Chinese default voice behind it: if the
// download fails, the caller shows the error and a retry, nothing else speaks.

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'package:sherpa_onnx/sherpa_onnx.dart' as sherpa;

import '../companion/companion_voice.dart';
import 'speech_out.dart';

const kokoroDownloadUrl =
    'https://github.com/k2-fsa/sherpa-onnx/releases/download/tts-models/kokoro-int8-multi-lang-v1_0.tar.bz2';
const kokoroDownloadBytes = 132353410;
const kokoroDownloadSha256 = '72c347230107ef8a31098ec4d468a605244beef5f1ed00db97efa13518800653';

/// Hindi female voice (hf_alpha) in the multi-lang v1.0 voices.bin.
const kokoroSpeakerId = 31;
const kokoroLang = 'hi';

enum KokoroStatus { absent, downloading, extracting, ready, failed }

class KokoroModelState {
  const KokoroModelState({this.status = KokoroStatus.absent, this.doneBytes = 0, this.error});

  final KokoroStatus status;
  final int doneBytes;
  final String? error;

  double get fraction => (doneBytes / kokoroDownloadBytes).clamp(0.0, 1.0);
  bool get ready => status == KokoroStatus.ready;
  bool get busy => status == KokoroStatus.downloading || status == KokoroStatus.extracting;
}

class KokoroUnavailable implements Exception {
  const KokoroUnavailable(this.message);
  final String message;
  @override
  String toString() => message;
}

Future<Directory> _kokoroDir() async =>
    Directory('${(await getApplicationSupportDirectory()).path}/kokoro-int8-multi-lang-v1_0');

/// The model files read-aloud needs, once extracted. Chinese lexicon/dict and
/// the British lexicon are left in the archive: Hindi/Urdu + English only.
bool _wantedEntry(String name) {
  const root = 'kokoro-int8-multi-lang-v1_0/';
  if (!name.startsWith(root)) return false;
  final rest = name.substring(root.length);
  return rest == 'model.int8.onnx' ||
      rest == 'voices.bin' ||
      rest == 'tokens.txt' ||
      rest == 'lexicon-us-en.txt' ||
      rest.startsWith('espeak-ng-data/');
}

class KokoroModelController extends Notifier<KokoroModelState> {
  Future<bool>? _ensuring;

  @override
  KokoroModelState build() {
    unawaited(_check());
    return const KokoroModelState();
  }

  Future<void> _check() async {
    try {
      final dir = await _kokoroDir();
      if (await File('${dir.path}/ready.json').exists() && await File('${dir.path}/model.int8.onnx').exists()) {
        if (ref.mounted && !state.busy) state = const KokoroModelState(status: KokoroStatus.ready, doneBytes: kokoroDownloadBytes);
      }
    } catch (_) {}
  }

  /// The model directory when ready; downloads (resumable) and extracts it
  /// first when it is not. Null when that failed: [state] says why.
  Future<Directory?> ensure() async {
    if (state.ready) return _kokoroDir();
    final running = _ensuring;
    if (running != null) return await running ? _kokoroDir() : null;
    final future = _ensuring = _download();
    try {
      return await future ? _kokoroDir() : null;
    } finally {
      if (identical(_ensuring, future)) _ensuring = null;
    }
  }

  Future<bool> _download() async {
    final dir = await _kokoroDir();
    await dir.create(recursive: true);
    final part = File('${dir.path}/model.tar.bz2.part');
    try {
      var done = await part.exists() ? await part.length() : 0;
      if (done > kokoroDownloadBytes) {
        await part.delete();
        done = 0;
      }
      if (done < kokoroDownloadBytes) {
        state = KokoroModelState(status: KokoroStatus.downloading, doneBytes: done);
        final request = http.Request('GET', Uri.parse(kokoroDownloadUrl));
        if (done > 0) request.headers['Range'] = 'bytes=$done-';
        final response = await http.Client().send(request);
        if (response.statusCode != 200 && response.statusCode != 206) {
          throw KokoroUnavailable('Kokoro voice download failed: HTTP ${response.statusCode}. Check internet and tap Retry.');
        }
        if (done > 0 && response.statusCode == 200) {
          // The server ignored the resume range: start over.
          done = 0;
          await part.delete();
        }
        final sink = part.openWrite(mode: done > 0 ? FileMode.append : FileMode.write);
        var lastReport = 0;
        try {
          await for (final chunk in response.stream) {
            sink.add(chunk);
            done += chunk.length;
            if (done - lastReport > 512 * 1024) {
              lastReport = done;
              if (ref.mounted) state = KokoroModelState(status: KokoroStatus.downloading, doneBytes: done);
            }
          }
        } finally {
          await sink.close();
        }
      }
      if (done != kokoroDownloadBytes) {
        throw const KokoroUnavailable('Kokoro voice download stopped early. Tap Retry to continue it.');
      }
      state = const KokoroModelState(status: KokoroStatus.extracting, doneBytes: kokoroDownloadBytes);
      final digest = await sha256.bind(part.openRead()).first;
      if (digest.toString() != kokoroDownloadSha256) {
        await part.delete();
        throw const KokoroUnavailable('Kokoro voice download was corrupted. Tap Retry to download it again.');
      }
      await Isolate.run(() => _extract(part.path, dir.path));
      await File('${dir.path}/ready.json').writeAsString(jsonEncode({'sha256': kokoroDownloadSha256, 'sid': kokoroSpeakerId}));
      await part.delete();
      if (ref.mounted) state = const KokoroModelState(status: KokoroStatus.ready, doneBytes: kokoroDownloadBytes);
      return true;
    } on KokoroUnavailable catch (error) {
      if (ref.mounted) state = KokoroModelState(status: KokoroStatus.failed, doneBytes: state.doneBytes, error: error.message);
      return false;
    } catch (error) {
      if (ref.mounted) {
        state = KokoroModelState(
          status: KokoroStatus.failed,
          doneBytes: state.doneBytes,
          error: 'Kokoro voice download failed ($error). Check internet and tap Retry.',
        );
      }
      return false;
    }
  }

  /// Removes the downloaded model (the next read-aloud downloads it again).
  Future<void> delete() async {
    if (state.busy) return;
    try {
      final dir = await _kokoroDir();
      if (await dir.exists()) await dir.delete(recursive: true);
    } catch (_) {}
    if (ref.mounted) state = const KokoroModelState();
  }
}

void _extract(String archivePath, String dirPath) {
  final tarPath = '$dirPath/model.tar';
  final input = InputFileStream(archivePath);
  try {
    final output = OutputFileStream(tarPath);
    try {
      if (!BZip2Decoder().decodeStream(input, output)) {
        throw const KokoroUnavailable('Kokoro voice archive could not be opened. Tap Retry.');
      }
    } finally {
      output.closeSync();
    }
  } finally {
    input.closeSync();
  }
  final tar = InputFileStream(tarPath);
  try {
    TarDecoder().decodeStream(
      tar,
      verify: true,
      keepEntries: false,
      callback: (entry) {
        if (!entry.isFile || !_wantedEntry(entry.name)) return;
        final rest = entry.name.substring('kokoro-int8-multi-lang-v1_0/'.length);
        if (rest.contains('..')) return;
        final file = File('$dirPath/$rest');
        file.parent.createSync(recursive: true);
        file.writeAsBytesSync(entry.content as List<int>);
      },
    );
  } finally {
    tar.closeSync();
    File(tarPath).deleteSync();
  }
  for (final name in ['model.int8.onnx', 'voices.bin', 'tokens.txt']) {
    if (!File('$dirPath/$name').existsSync()) {
      throw const KokoroUnavailable('Kokoro voice files are incomplete. Tap Retry.');
    }
  }
}

final kokoroModelProvider = NotifierProvider<KokoroModelController, KokoroModelState>(KokoroModelController.new);

// ── Synthesis worker: the model loads once, sentences queue through it ──────

class _KokoroWorker {
  _KokoroWorker(this._dir);

  final String _dir;
  Isolate? _isolate;
  SendPort? _port;
  var _next = 0;
  final _pending = <int, Completer<Uint8List?>>{};

  Future<void> _start() async {
    if (_port != null) return;
    final ready = Completer<SendPort>();
    final inbox = ReceivePort();
    inbox.listen((message) {
      if (message is SendPort) {
        ready.complete(message);
      } else if (message is (int, Uint8List?)) {
        _pending.remove(message.$1)?.complete(message.$2);
      }
    });
    _isolate = await Isolate.spawn(_kokoroWorkerMain, (inbox.sendPort, _dir));
    _port = await ready.future.timeout(const Duration(seconds: 60));
  }

  /// One sentence as WAV bytes; null when synthesis failed.
  Future<Uint8List?> synth(String text) async {
    await _start();
    final id = ++_next;
    final done = Completer<Uint8List?>();
    _pending[id] = done;
    _port!.send((id, text));
    return done.future.timeout(const Duration(minutes: 2), onTimeout: () => null);
  }

  void dispose() {
    _isolate?.kill(priority: Isolate.immediate);
    _isolate = null;
    _port = null;
    for (final pending in _pending.values) {
      if (!pending.isCompleted) pending.complete(null);
    }
    _pending.clear();
  }
}

void _kokoroWorkerMain((SendPort, String) args) {
  final (reply, dir) = args;
  sherpa.initBindings();
  final tts = sherpa.OfflineTts(
    sherpa.OfflineTtsConfig(
      model: sherpa.OfflineTtsModelConfig(
        kokoro: sherpa.OfflineTtsKokoroModelConfig(
          model: '$dir/model.int8.onnx',
          voices: '$dir/voices.bin',
          tokens: '$dir/tokens.txt',
          dataDir: '$dir/espeak-ng-data',
          lexicon: '$dir/lexicon-us-en.txt',
          lang: kokoroLang,
        ),
        numThreads: 2,
        provider: 'cpu',
      ),
    ),
  );
  final inbox = ReceivePort();
  reply.send(inbox.sendPort);
  inbox.listen((message) {
    if (message is (int, String)) {
      Uint8List? wav;
      try {
        final audio = tts.generate(text: message.$2, sid: kokoroSpeakerId, speed: 1.0);
        if (audio.samples.isNotEmpty) wav = _wav(audio.samples, audio.sampleRate);
      } catch (_) {
        wav = null;
      }
      reply.send((message.$1, wav));
    }
  });
}

Uint8List _wav(Float32List samples, int sampleRate) {
  final pcm = Uint8List(samples.length * 2);
  final view = ByteData.sublistView(pcm);
  for (var i = 0; i < samples.length; i++) {
    view.setInt16(i * 2, (samples[i].clamp(-1.0, 1.0) * 32767).round(), Endian.little);
  }
  final out = BytesBuilder()
    ..add('RIFF'.codeUnits)
    ..add(_le32(36 + pcm.length))
    ..add('WAVEfmt '.codeUnits)
    ..add(_le32(16))
    ..add(_le16(1))
    ..add(_le16(1))
    ..add(_le32(sampleRate))
    ..add(_le32(sampleRate * 2))
    ..add(_le16(2))
    ..add(_le16(16))
    ..add('data'.codeUnits)
    ..add(_le32(pcm.length))
    ..add(pcm);
  return out.toBytes();
}

Uint8List _le32(int value) => (ByteData(4)..setUint32(0, value, Endian.little)).buffer.asUint8List();
Uint8List _le16(int value) => (ByteData(2)..setUint16(0, value, Endian.little)).buffer.asUint8List();

// ── SpeechOut: sentence by sentence through the native file player ─────────

/// Kokoro speaking a reply. Synthesis runs one sentence ahead of playback;
/// a sentence that cannot be synthesized or played fails the whole read with
/// a visible error — no other voice quietly takes over.
class KokoroOut implements SpeechOut {
  KokoroOut(this._dir, this._voice, this._folder) {
    _sub = _voice.events.listen(_heard);
  }

  final String _dir;
  final CompanionVoice _voice;
  final Future<Directory> Function() _folder;
  late final _worker = _KokoroWorker(_dir);
  final _chunker = SpeechChunker(first: 8, target: 60, max: 200);
  final _events = StreamController<SpeechOutEvent>.broadcast();
  late final StreamSubscription<CompanionVoiceEvent> _sub;
  final _queue = <String>[];
  var _finished = false;
  var _ended = false;
  var _started = false;
  var _playing = false;
  var _line = 0;
  String? _currentId;
  final _said = <String>[];

  @override
  Stream<SpeechOutEvent> get events => _events.stream;

  @override
  bool get ended => _ended;

  @override
  String get heard => _said.join(' ');

  @override
  bool get canDuck => false;

  @override
  void duck(bool on) {}

  @override
  void add(String text) {
    if (_finished || _ended) return;
    _chunker.add(text);
    _queue.addAll(_chunker.take());
    unawaited(_pump());
  }

  @override
  void finish() {
    if (_finished || _ended) return;
    _finished = true;
    _queue.addAll(_chunker.take(final_: true));
    if (_queue.isEmpty && !_playing) {
      _close(_started ? const SpeechOutDone() : const SpeechOutFailed('Kokoro voice had nothing to read.'));
    } else {
      unawaited(_pump());
    }
  }

  Future<void> _pump() async {
    if (_playing || _ended) return;
    if (_queue.isEmpty) {
      if (_finished) _close(const SpeechOutDone());
      return;
    }
    _playing = true;
    final text = _queue.removeAt(0);
    final id = 'kokoro-${++_line}';
    _currentId = id;
    try {
      final wav = await _worker.synth(text);
      if (_ended) return;
      if (wav == null) {
        _close(const SpeechOutFailed('Kokoro voice could not speak this reply. Tap Retry.'));
        return;
      }
      final file = File('${(await _folder()).path}/$id.wav');
      await file.writeAsBytes(wav, flush: true);
      if (_ended) return;
      final accepted = await _voice.play(id, file.path);
      if (!accepted && !_ended) {
        _close(const SpeechOutFailed('Kokoro voice audio could not play. Tap Retry.'));
        return;
      }
      _said.add(text);
    } catch (error) {
      if (!_ended) _close(SpeechOutFailed('Kokoro voice failed ($error). Tap Retry.'));
    }
  }

  void _heard(CompanionVoiceEvent event) {
    if (event.id != _currentId || _ended) return;
    switch (event.type) {
      case CompanionVoiceEventType.start:
        if (!_started) {
          _started = true;
          if (!_events.isClosed) _events.add(const SpeechOutStarted());
        }
      case CompanionVoiceEventType.done:
        _playing = false;
        _currentId = null;
        unawaited(_pump());
      case CompanionVoiceEventType.stopped:
        _close(const SpeechOutDone());
      case CompanionVoiceEventType.error:
        _close(const SpeechOutFailed('Kokoro voice audio could not play. Tap Retry.'));
      case CompanionVoiceEventType.range || CompanionVoiceEventType.fallback:
        break;
    }
  }

  @override
  void stop() {
    if (_ended) return;
    unawaited(_voice.stop());
    _close(const SpeechOutDone());
  }

  void _close(SpeechOutEvent last) {
    if (_ended) return;
    _ended = true;
    _worker.dispose();
    if (!_events.isClosed) {
      _events.add(last);
      unawaited(_events.close());
    }
    unawaited(_sub.cancel());
  }
}
