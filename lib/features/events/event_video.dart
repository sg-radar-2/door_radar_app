import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:gal/gal.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:video_player/video_player.dart';

import '../../app/theme.dart';
import '../../data/api/pi_api.dart';
import '../../state/connection.dart';

/// 이상 상황 전후 영상 (SPEC 6장). 클라우드가 보관하고, 폰은 볼 때 스트리밍하고 저장을 누를 때만 받는다.
abstract final class EventVideoKeys {
  static const play = Key('video.play');
  static const close = Key('video.close');
  static const save = Key('video.save');
}

/// 영상 길이 배지: "영상 12초", 길이를 모르면 "영상"
String videoLengthLabel(double? seconds) => seconds == null ? '영상' : '영상 ${seconds.round()}초';

/// 0:07 형식
String clipTime(Duration d) => '${d.inMinutes}:${(d.inSeconds % 60).toString().padLeft(2, '0')}';

/// 영상 오류 문구. 404 `no_video` 는 보관 기간이 지나 지운 것.
String videoErrorText(Object e) {
  if (e is PiApiException && e.statusCode == 404) return '영상이 없어요. 클라우드 보관 기간(30일)이 지나 지워졌을 수 있어요';
  if (e is PiApiException && e.isNetwork) return '연결할 수 없어 영상을 불러오지 못했어요';
  return '영상을 불러오지 못했어요';
}

/// 영상을 받아 갤러리에 저장한다. 결과는 스낵바로 알린다.
Future<void> saveEventVideo(BuildContext context, WidgetRef ref, int eventId) async {
  final messenger = ScaffoldMessenger.of(context);
  final api = ref.read(piApiProvider);
  if (api == null) {
    messenger.showSnackBar(const SnackBar(content: Text('기기에 연결되어 있지 않아요')));
    return;
  }
  File? tmp;
  try {
    if (!await Gal.hasPermission()) {
      if (!await Gal.requestPermission()) {
        messenger.showSnackBar(const SnackBar(content: Text('갤러리 접근을 허용해야 저장할 수 있어요')));
        return;
      }
    }
    messenger.showSnackBar(const SnackBar(content: Text('영상을 받는 중이에요…'), duration: Duration(seconds: 2)));
    final link = await api.video(eventId);
    tmp = File('${(await getTemporaryDirectory()).path}/doorradar_$eventId.mp4');
    await api.downloadVideo(link.url, tmp.path);
    await Gal.putVideo(tmp.path);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(const SnackBar(content: Text('영상을 갤러리에 저장했어요')));
  } catch (e) {
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(
          content: Text(e is PiApiException && e.statusCode == 404 ? videoErrorText(e) : '영상을 저장하지 못했어요')));
  } finally {
    try {
      if (tmp != null && tmp.existsSync()) await tmp.delete();
    } catch (_) {}
  }
}

/// 영상 보기: 검은 전체 화면. 화면을 누르면 재생/멈춤, 아래 막대로 이동. 닫기(왼쪽 위), 저장(오른쪽 위).
class EventVideoViewer extends ConsumerStatefulWidget {
  const EventVideoViewer({super.key, required this.eventId});

  final int eventId;

  static Future<void> show(BuildContext context, int eventId) => showDialog<void>(
        context: context,
        useSafeArea: false,
        barrierColor: AppColors.ink,
        builder: (_) => EventVideoViewer(eventId: eventId),
      );

  @override
  ConsumerState<EventVideoViewer> createState() => _EventVideoViewerState();
}

class _EventVideoViewerState extends ConsumerState<EventVideoViewer> {
  VideoPlayerController? _video;
  Object? _error;
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final api = ref.read(piApiProvider);
    try {
      if (api == null) throw const PiApiException(code: 'network', message: '페어링 안 됨');
      final link = await api.video(widget.eventId);
      final c = VideoPlayerController.networkUrl(Uri.parse(link.url));
      await c.initialize();
      if (!mounted) {
        await c.dispose();
        return;
      }
      c.addListener(_tick);
      setState(() => _video = c);
      await c.play();
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  void _tick() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _video?.removeListener(_tick);
    _video?.dispose();
    super.dispose();
  }

  void _toggle() {
    final c = _video;
    if (c == null) return;
    final v = c.value;
    if (v.isPlaying) {
      c.pause();
    } else {
      if (v.position >= v.duration) c.seekTo(Duration.zero); // 끝까지 봤으면 처음부터
      c.play();
    }
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    await saveEventVideo(context, ref, widget.eventId);
    if (mounted) setState(() => _saving = false);
  }

  @override
  Widget build(BuildContext context) {
    final c = _video;
    final Widget body;
    if (_error != null) {
      body = Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Text(videoErrorText(_error!),
              textAlign: TextAlign.center, style: const TextStyle(fontSize: 14, color: AppColors.onDarkMuted)),
        ),
      );
    } else if (c == null) {
      body = const Center(
        child: SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.subtle)),
      );
    } else {
      body = GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: _toggle,
        child: Center(
          child: AspectRatio(aspectRatio: c.value.aspectRatio, child: VideoPlayer(c)),
        ),
      );
    }

    return Dialog.fullscreen(
      backgroundColor: AppColors.ink,
      // 저장 결과 스낵바가 이 화면 위에 보이게
      child: Scaffold(
        backgroundColor: AppColors.ink,
        body: Stack(
          fit: StackFit.expand,
          children: [
            body,
            SafeArea(
              child: Padding(
                padding: const EdgeInsets.all(AppSpace.screenH),
                child: Column(
                  children: [
                    Row(
                      children: [
                        _DarkButton(
                          key: EventVideoKeys.close,
                          icon: Icons.close,
                          label: '닫기',
                          onTap: () => Navigator.of(context).pop(),
                        ),
                        const Spacer(),
                        _DarkButton(
                          key: EventVideoKeys.save,
                          icon: Icons.download,
                          label: '영상 저장',
                          busy: _saving,
                          onTap: _saving || _error != null ? null : _save,
                        ),
                      ],
                    ),
                    const Spacer(),
                    if (c != null) _Controls(video: c, onToggle: _toggle),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// 재생/멈춤 + 이동 막대 + "0:03 / 0:12"
class _Controls extends StatelessWidget {
  const _Controls({required this.video, required this.onToggle});

  final VideoPlayerController video;
  final VoidCallback onToggle;

  @override
  Widget build(BuildContext context) {
    final v = video.value;
    return Row(
      children: [
        IconButton(
          key: EventVideoKeys.play,
          onPressed: onToggle,
          tooltip: v.isPlaying ? '멈추기' : '재생',
          icon: Icon(v.isPlaying ? Icons.pause_rounded : Icons.play_arrow_rounded),
          color: AppColors.surface,
          iconSize: 28,
        ),
        const SizedBox(width: 4),
        Expanded(
          child: VideoProgressIndicator(
            video,
            allowScrubbing: true,
            padding: const EdgeInsets.symmetric(vertical: 14),
            colors: const VideoProgressColors(
              playedColor: AppColors.surface,
              bufferedColor: AppColors.subtle,
              backgroundColor: AppColors.mapLine,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Text(
          '${clipTime(v.position)} / ${clipTime(v.duration)}',
          style: const TextStyle(fontSize: 12, color: AppColors.onDarkMuted, fontFeatures: [FontFeature.tabularFigures()]),
        ),
      ],
    );
  }
}

class _DarkButton extends StatelessWidget {
  const _DarkButton({super.key, required this.icon, required this.label, required this.onTap, this.busy = false});

  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final bool busy;

  @override
  Widget build(BuildContext context) {
    return Semantics(
      button: true,
      label: label,
      enabled: onTap != null,
      child: Tooltip(
        message: label,
        child: Material(
          color: AppColors.surface,
          shape: const CircleBorder(),
          child: InkWell(
            customBorder: const CircleBorder(),
            onTap: onTap,
            child: SizedBox(
              width: 48,
              height: 48,
              child: busy
                  ? const Padding(
                      padding: EdgeInsets.all(14),
                      child: CircularProgressIndicator(strokeWidth: 2, color: AppColors.ink),
                    )
                  : Icon(icon, size: 22, color: onTap == null ? AppColors.subtle : AppColors.ink),
            ),
          ),
        ),
      ),
    );
  }
}
