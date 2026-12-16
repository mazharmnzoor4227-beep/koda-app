import 'dart:async';

import 'package:flutter/material.dart';

import '../../secrets/secure_storage.dart';
import '../../speech/call/gemini_live_call.dart';
import '../shell/koda_painter.dart';

const _kGeminiLiveKeyStorage = 'koda_gemini_live_api_key';
const _kGeminiLiveModelStorage = 'koda_gemini_live_model';

const _liveModels = <String>[
  'models/gemini-2.5-flash-native-audio-preview-09-2025',
  'models/gemini-2.0-flash-live-001',
];

class GeminiLiveCallPage extends StatefulWidget {
  const GeminiLiveCallPage({super.key, this.initialApiKey});

  final String? initialApiKey;

  @override
  State<GeminiLiveCallPage> createState() => _GeminiLiveCallPageState();
}

class _GeminiLiveCallPageState extends State<GeminiLiveCallPage> with SingleTickerProviderStateMixin {
  final _storage = const AppSecureStorage();
  final _keyController = TextEditingController();
  late final AnimationController _anim = AnimationController(
    vsync: this,
    duration: const Duration(seconds: 60),
  )..repeat();

  GeminiLiveCallController? _call;
  String _selectedModel = _liveModels.first;
  bool _loadingKey = true;
  bool _needsKey = false;

  @override
  void initState() {
    super.initState();
    unawaited(_init());
  }

  Future<void> _init() async {
    String? savedKey = widget.initialApiKey?.trim();
    if (savedKey == null || savedKey.isEmpty) {
      savedKey = (await _storage.read(key: _kGeminiLiveKeyStorage))?.trim();
    }
    final savedModel = (await _storage.read(key: _kGeminiLiveModelStorage))?.trim();
    if (savedModel != null && savedModel.isNotEmpty) {
      _selectedModel = savedModel;
    }
    if (!mounted) return;
    if (savedKey != null && savedKey.isNotEmpty) {
      _keyController.text = savedKey;
      _loadingKey = false;
      _needsKey = false;
      setState(() {});
      await _startCall(savedKey);
    } else {
      setState(() {
        _loadingKey = false;
        _needsKey = true;
      });
    }
  }

  Future<void> _startCall(String key) async {
    _call?.dispose();
    final controller = GeminiLiveCallController(apiKey: key, model: _selectedModel);
    controller.addListener(() {
      if (mounted) setState(() {});
    });
    setState(() {
      _call = controller;
      _needsKey = false;
    });
    await controller.start();
  }

  Future<void> _saveAndConnect() async {
    final key = _keyController.text.trim();
    if (key.isEmpty) return;
    await _storage.write(key: _kGeminiLiveKeyStorage, value: key);
    await _storage.write(key: _kGeminiLiveModelStorage, value: _selectedModel);
    await _startCall(key);
  }

  @override
  void dispose() {
    _call?.dispose();
    _anim.dispose();
    _keyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final call = _call;
    final phase = call?.phase ?? GeminiLivePhase.idle;
    final mood = switch (phase) {
      GeminiLivePhase.connecting => 'thinking',
      GeminiLivePhase.speaking => 'working',
      GeminiLivePhase.error => 'error',
      _ => 'idle',
    };

    return Scaffold(
      backgroundColor: const Color(0xFF090B10),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        title: const Text('Gemini Live Call', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        actions: [
          IconButton(
            tooltip: 'Gemini API Key',
            icon: const Icon(Icons.key_rounded),
            onPressed: () => setState(() => _needsKey = !_needsKey),
          ),
        ],
      ),
      body: SafeArea(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
          child: _loadingKey
              ? const Center(child: CircularProgressIndicator())
              : _needsKey
                  ? _buildKeySetup()
                  : _buildLiveCall(call, phase, mood),
        ),
      ),
    );
  }

  Widget _buildKeySetup() {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: Container(
          padding: const EdgeInsets.all(20),
          decoration: BoxDecoration(
            color: const Color(0xFF14171E),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white12),
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(
                'Direct Gemini Live Setup',
                style: TextStyle(color: Colors.white, fontSize: 18, fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 6),
              const Text(
                'Enter your free Google AI Studio Gemini API key to start a direct real-time audio call.',
                style: TextStyle(color: Colors.white70, fontSize: 13),
              ),
              const SizedBox(height: 14),
              TextField(
                controller: _keyController,
                obscureText: true,
                style: const TextStyle(color: Colors.white),
                decoration: InputDecoration(
                  hintText: 'AIza...',
                  hintStyle: const TextStyle(color: Colors.white38),
                  filled: true,
                  fillColor: const Color(0xFF090B10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
              ),
              const SizedBox(height: 12),
              DropdownButtonFormField<String>(
                value: _selectedModel,
                dropdownColor: const Color(0xFF14171E),
                style: const TextStyle(color: Colors.white, fontSize: 13),
                decoration: InputDecoration(
                  filled: true,
                  fillColor: const Color(0xFF090B10),
                  border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                ),
                items: [
                  for (final m in _liveModels)
                    DropdownMenuItem(value: m, child: Text(m.replaceFirst('models/', ''))),
                ],
                onChanged: (v) {
                  if (v != null) setState(() => _selectedModel = v);
                },
              ),
              const SizedBox(height: 16),
              FilledButton(
                onPressed: _saveAndConnect,
                style: FilledButton.styleFrom(
                  backgroundColor: KodaArt.kodaBlue,
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
                ),
                child: const Text('Start Direct Live Call'),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildLiveCall(GeminiLiveCallController? call, GeminiLivePhase phase, String mood) {
    return Column(
      children: [
        const Spacer(),
        AnimatedBuilder(
          animation: _anim,
          builder: (context, _) {
            final t = DateTime.now().millisecondsSinceEpoch % 600000 / 1000.0;
            final scale = 1.65 + (call?.level ?? 0) * 0.25;
            return CustomPaint(
              size: const Size(180, 180),
              painter: _KodaLiveOrbPainter(timeSec: t, mood: mood, scale: scale),
            );
          },
        ),
        const SizedBox(height: 20),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          decoration: BoxDecoration(
            color: const Color(0xFF14171E),
            borderRadius: BorderRadius.circular(999),
            border: Border.all(color: Colors.white12),
          ),
          child: Text(
            call?.statusText ?? 'Connecting…',
            style: const TextStyle(color: Colors.white, fontSize: 13, fontWeight: FontWeight.w500),
          ),
        ),
        if ((call?.liveTranscript ?? '').isNotEmpty) ...[
          const SizedBox(height: 16),
          Text(
            call!.liveTranscript,
            textAlign: TextAlign.center,
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 14),
          ),
        ],
        if (phase == GeminiLivePhase.error && call?.errorMessage != null) ...[
          const SizedBox(height: 14),
          TextButton(
            onPressed: () => setState(() => _needsKey = true),
            child: const Text('Check Gemini API Key', style: TextStyle(color: KodaArt.kodaCyan)),
          ),
        ],
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _CallActionBtn(
              icon: (call?.muted ?? false) ? Icons.mic_off_rounded : Icons.mic_rounded,
              label: (call?.muted ?? false) ? 'Unmute' : 'Mute',
              active: call?.muted ?? false,
              onTap: () => call?.toggleMute(),
            ),
            _CallActionBtn(
              icon: Icons.call_end_rounded,
              label: 'End',
              danger: true,
              onTap: () async {
                await call?.hangUp();
                if (mounted) Navigator.of(context).pop();
              },
            ),
            _CallActionBtn(
              icon: (call?.speaker ?? true) ? Icons.volume_up_rounded : Icons.hearing_rounded,
              label: (call?.speaker ?? true) ? 'Speaker' : 'Earpiece',
              active: call?.speaker ?? true,
              onTap: () => call?.toggleSpeaker(),
            ),
          ],
        ),
        const SizedBox(height: 16),
      ],
    );
  }
}

class _KodaLiveOrbPainter extends CustomPainter {
  const _KodaLiveOrbPainter({required this.timeSec, required this.mood, required this.scale});

  final double timeSec;
  final String mood;
  final double scale;

  @override
  void paint(Canvas canvas, Size size) {
    KodaArt.drawBot(
      canvas,
      Offset(size.width / 2, size.height / 2),
      scale,
      timeSec: timeSec,
      mood: mood,
      dark: true,
    );
  }

  @override
  bool shouldRepaint(_KodaLiveOrbPainter old) => true;
}

class _CallActionBtn extends StatelessWidget {
  const _CallActionBtn({
    required this.icon,
    required this.label,
    required this.onTap,
    this.active = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool active;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final bg = danger
        ? const Color(0xFFEF4444)
        : (active ? KodaArt.kodaBlue : const Color(0xFF1A1F2B));
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: onTap,
          borderRadius: BorderRadius.circular(32),
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(color: bg, shape: BoxShape.circle),
            child: Icon(icon, color: Colors.white, size: 26),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: const TextStyle(color: Colors.white70, fontSize: 12)),
      ],
    );
  }
}
