import 'dart:async';

import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_hdr/media_kit_hdr.dart';
import 'package:media_kit_video/media_kit_video.dart';

/// Opens a file or URL given as the first argument or typed into the field,
/// through [HdrVideo] when this machine can host it and through media_kit's
/// [Video] otherwise.
void main(List<String> args) {
  WidgetsFlutterBinding.ensureInitialized();
  MediaKit.ensureInitialized();
  runApp(ExampleApp(initialSource: args.isEmpty ? null : args.first));
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key, this.initialSource});

  final String? initialSource;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'media_kit_hdr example',
        theme: ThemeData.dark(),
        home: PlayerPage(initialSource: initialSource),
      );
}

/// Which widget draws the video.
enum Output { none, hdr, texture }

class PlayerPage extends StatefulWidget {
  const PlayerPage({super.key, this.initialSource});

  final String? initialSource;

  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage> {
  late final _field = TextEditingController(text: widget.initialSource);

  Player? _player;
  HdrVideoController? _hdr;
  VideoController? _texture;
  Output _output = Output.none;
  String _status = 'Pick a file or URL.';
  String? _appliedTarget;

  // Bumped by every open and by dispose, so a slow attach or output check
  // from a superseded playback is ignored instead of touching its successor.
  int _session = 0;

  // Set synchronously by the first fallback of a session: the surface loss
  // and the output check can both ask for one.
  bool _fellBack = false;

  @override
  void initState() {
    super.initState();
    final source = widget.initialSource;
    if (source != null) unawaited(_open(source));
  }

  @override
  void dispose() {
    _session++;
    unawaited(_close());
    _field.dispose();
    super.dispose();
  }

  /// Detaches the surface first, and only then disposes the player: freeing
  /// the mpv handle under a live surface is a crash.
  Future<void> _close() async {
    final hdr = _hdr;
    final player = _player;
    _hdr = null;
    _texture = null;
    _player = null;
    await hdr?.detach();
    await player?.dispose();
  }

  Future<void> _open(String source) async {
    final session = ++_session;
    _fellBack = false;
    setState(() {
      _output = Output.none;
      _appliedTarget = null;
      _status = 'Checking this machine...';
    });
    await _close();
    if (session != _session) return;

    final player = Player();
    _player = player;
    final eligibility = await hdrSurfaceEligibility();
    if (session != _session) return;
    if (!eligibility.eligible) {
      _fallBack(session, source, 'not eligible: ${eligibility.reason?.name}');
      return;
    }

    // The widget must be on screen before attach() can finish: the platform
    // view (macOS, iOS) or the box's first rect (Linux) comes from it.
    final controller = HdrVideoController(player);
    _hdr = controller;
    setState(() {
      _output = Output.hdr;
      _status = 'Attaching...';
    });
    final attach = await controller.attach();
    if (session != _session) return;
    if (attach != HdrAttachResult.attached) {
      _fallBack(session, source, 'attach: ${attach.name}');
      return;
    }
    // A surface lost mid-playback (Linux) is not a refusal: switch this
    // playback to the texture and keep going.
    unawaited(
      controller.lost.then((_) {
        if (session == _session) _fallBack(session, source, 'surface lost');
      }),
    );

    await player.open(Media(source));
    // The output check needs the source's tracks.
    bool hasVideo(Tracks t) =>
        t.video.any((v) => v.id != 'auto' && v.id != 'no');
    if (!hasVideo(player.state.tracks)) {
      try {
        await player.stream.tracks
            .firstWhere(hasVideo)
            .timeout(const Duration(seconds: 10));
      } on TimeoutException {
        // Audio only, or a slow source: awaitVideoOutput decides.
      }
    }
    if (session != _session) return;
    final start = await controller.awaitVideoOutput();
    if (session != _session) return;
    if (start != HdrOutputStart.started) {
      _fallBack(session, source, 'output: ${start.name}');
      return;
    }
    final target = await controller.appliedTarget(); // Linux only
    if (session != _session) return;
    setState(() {
      _status = 'HDR surface';
      _appliedTarget = target == null
          ? null
          : '${target.primaries} / ${target.transfer}'
              '${target.tagged ? ', tagged' : ''}';
    });
  }

  /// Swaps the HDR surface for media_kit's texture, resuming where the
  /// surface left off.
  Future<void> _fallBack(int session, String source, String why) async {
    final player = _player;
    if (player == null || _fellBack) return;
    _fellBack = true;
    final position = player.state.position;
    final hdr = _hdr;
    _hdr = null;
    await hdr?.detach();
    if (session != _session) return;
    setState(() {
      _texture = VideoController(player);
      _output = Output.texture;
      _appliedTarget = null;
      _status = 'Texture fallback ($why)';
    });
    await player.open(Media(source, start: position));
  }

  @override
  Widget build(BuildContext context) {
    final hdr = _hdr;
    final texture = _texture;
    // On Windows and Linux the video shows through transparent pixels, so
    // nothing opaque may sit above the surface: not the route, not the
    // scaffold.
    final seeThrough = _output == Output.hdr &&
        (defaultTargetPlatform == TargetPlatform.windows ||
            defaultTargetPlatform == TargetPlatform.linux);
    return Scaffold(
      backgroundColor: seeThrough ? Colors.transparent : null,
      body: Column(
        children: [
          Material(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _field,
                      decoration: const InputDecoration(
                        hintText: 'Path or URL',
                      ),
                      onSubmitted: (v) => unawaited(_open(v)),
                    ),
                  ),
                  const SizedBox(width: 8),
                  FilledButton(
                    onPressed: () => unawaited(_open(_field.text)),
                    child: const Text('Open'),
                  ),
                ],
              ),
            ),
          ),
          Expanded(
            child: switch (_output) {
              Output.hdr when hdr != null => HdrVideo(controller: hdr),
              Output.texture when texture != null => Video(controller: texture),
              _ => const SizedBox.expand(),
            },
          ),
          Material(
            child: Padding(
              padding: const EdgeInsets.all(8),
              child: Row(
                children: [
                  Text(_status),
                  if (_appliedTarget != null) Text('  |  $_appliedTarget'),
                  const Spacer(),
                  if (hdr != null)
                    StreamBuilder<HdrDisplayInfo>(
                      stream: hdr.display,
                      builder: (context, snapshot) {
                        final d = snapshot.data;
                        return Text(
                          d == null
                              ? ''
                              : '${d.screenName}: headroom '
                                  '${d.edrHeadroom.toStringAsFixed(1)}x'
                                  ' of ${d.potentialHeadroom.toStringAsFixed(1)}x'
                                  '${d.hdr ? ', HDR output' : ''}',
                        );
                      },
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
