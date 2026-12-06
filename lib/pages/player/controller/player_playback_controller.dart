// ignore_for_file: library_private_types_in_public_api

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter_volume_controller/flutter_volume_controller.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/pages/player/controller/player_debug_controller.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/services/shaders/shader_asset_service.dart';
import 'package:kazumi/utils/constants.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:kazumi/services/network/proxy_utils.dart';
import 'package:kazumi/services/network/system_proxy_service.dart';
import 'package:kazumi/services/player/playback_cache_policy.dart';
import 'package:kazumi/services/player/player_error_mapper.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/services/video_source/video_source_format.dart';
import 'package:kazumi/utils/async_serial_queue.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:mobx/mobx.dart';
import 'package:kazumi/utils/device.dart';
import 'package:kazumi/utils/media.dart';
import 'package:kazumi/services/platform/platform_environment_service.dart';

part 'player_playback_controller.g.dart';

class PlayerPlaybackController = _PlayerPlaybackController
    with _$PlayerPlaybackController;

final class _OwnedPlayer {
  _OwnedPlayer(this.player);

  final Player player;
  (SuperResolutionMode, SuperResolutionShader)? appliedShaders;
  Future<void>? _disposeFuture;

  Future<void> dispose() {
    return _disposeFuture ??= _dispose();
  }

  Future<void> _dispose() async {
    try {
      await player.dispose();
    } catch (error, stackTrace) {
      KazumiLogger().e(
        'PlayerPlaybackController: failed to dispose media player',
        error: error,
        stackTrace: stackTrace,
      );
      try {
        await player.stop();
      } catch (_) {}
    }
  }
}

abstract class _PlayerPlaybackController with Store {
  _PlayerPlaybackController({
    required this.shaderAssetService,
    required this.debug,
    required this.videoUrl,
    required this.isLocalPlayback,
  });

  final ShaderAssetService shaderAssetService;
  final PlayerDebugController debug;
  final String Function() videoUrl;
  final bool Function() isLocalPlayback;
  late final PlaybackCachePolicy cachePolicy = PlaybackCachePolicy(
    isLocalPlayback: isLocalPlayback,
    currentPlayer: () => mediaPlayer,
  );

  _OwnedPlayer? _ownedPlayer;
  Player? get mediaPlayer => _ownedPlayer?.player;
  VideoController? videoController;

  final AsyncSerialQueue _shaderWrites = AsyncSerialQueue();
  Timer? _autoShaderTimer;

  final AsyncSerialQueue _prefetchWrites = AsyncSerialQueue();
  bool _prefetchSuspendWanted = false;

  bool hAenable = true;
  late String hardwareDecoder;
  bool androidEnableOpenSLES = true;
  bool autoPlay = true;
  bool playerDebugMode = false;
  int buttonSkipTime = 80;
  int arrowKeySkipTime = 10;

  /// 历史记录传入的 offset
  int startOffset = 0;

  /// 当前超分辨率模式
  @observable
  SuperResolutionMode superResolutionMode = SuperResolutionMode.off;

  @observable
  double volume = -1;

  /// 手势调节时的精确音量，避免 UI 节流导致累计误差
  double preciseVolume = -1;

  @observable
  bool loading = true;
  @observable
  bool playing = false;
  @observable
  bool isBuffering = true;
  @observable
  bool completed = false;
  @observable
  Duration currentPosition = Duration.zero;
  @observable
  Duration buffer = Duration.zero;
  @observable
  Duration duration = Duration.zero;
  @observable
  double playerSpeed = 1.0;

  bool isCurrentPlayer(Player player) {
    return identical(mediaPlayer, player);
  }

  Future<Player?> _discardIfNotCurrent(_OwnedPlayer candidate) async {
    if (identical(_ownedPlayer, candidate)) {
      return candidate.player;
    }
    await candidate.dispose();
    return null;
  }

  Future<void> _cancelDebugInfo() async {
    try {
      await debug.cancel();
    } catch (_) {}
  }

  @action
  void resetForInit() {
    playing = false;
    loading = true;
    isBuffering = true;
    currentPosition = Duration.zero;
    buffer = Duration.zero;
    duration = Duration.zero;
    completed = false;
    startOffset = 0;
  }

  /// 本次会话是否从距结尾 [nearEndWatchedThreshold] 以内的位置起播。
  /// 这样的"播放完成"并非真正看完，应从头重播而非切下一集
  bool get resumedNearEnd {
    if (startOffset <= 0 || duration <= Duration.zero) {
      return false;
    }
    return Duration(seconds: startOffset) >= duration - nearEndWatchedThreshold;
  }

  /// 从头重播当前视频。[startOffset] 在重播落地后才归零，
  /// 避免自动连播在此期间抢先触发
  Future<void> restartFromBeginning() async {
    final player = mediaPlayer;
    if (player == null) {
      return;
    }
    try {
      await player.seek(Duration.zero);
      if (!isCurrentPlayer(player)) {
        return;
      }
      await player.play();
      startOffset = 0;
    } catch (e) {
      KazumiLogger().w(
        'PlayerController: failed to restart from beginning',
        error: e,
      );
    }
  }

  bool get playerPlaying {
    try {
      return mediaPlayer?.state.playing ?? false;
    } catch (_) {
      return false;
    }
  }

  bool get playerBuffering {
    try {
      return mediaPlayer?.state.buffering ?? false;
    } catch (_) {
      return false;
    }
  }

  bool get playerCompleted {
    try {
      return mediaPlayer?.state.completed ?? false;
    } catch (_) {
      return false;
    }
  }

  double get playerVolume {
    try {
      return mediaPlayer?.state.volume ?? volume;
    } catch (_) {
      return volume;
    }
  }

  Duration get playerPosition {
    try {
      return mediaPlayer?.state.position ?? currentPosition;
    } catch (_) {
      return currentPosition;
    }
  }

  Duration get playerBuffer {
    try {
      return mediaPlayer?.state.buffer ?? buffer;
    } catch (_) {
      return buffer;
    }
  }

  Duration get playerDuration {
    try {
      return mediaPlayer?.state.duration ?? duration;
    } catch (_) {
      return duration;
    }
  }

  /// Android blocks network access for backgrounded apps; a prefetching
  /// demuxer then burns through ffmpeg's reconnect/segment retries and marks
  /// the stream EOF, leaving playback permanently stuck once foregrounded.
  /// Suspending zeroes the readahead window so no new requests are issued
  /// while buffered data stays available; restore values are mpv defaults,
  /// which media_kit leaves untouched. Writes are serialized and apply the
  /// latest requested state, so rapid lifecycle flips cannot reorder.
  Future<void> setPrefetchSuspended(bool suspended) async {
    if (!Platform.isAndroid) {
      return;
    }
    _prefetchSuspendWanted = suspended;
    await _prefetchWrites.run(() async {
      final wanted = _prefetchSuspendWanted;
      final player = mediaPlayer;
      if (player == null) {
        return;
      }
      try {
        final pp = player.platform as NativePlayer;
        await pp.setProperty('cache-secs', wanted ? '0' : '36000');
        if (!isCurrentPlayer(player)) {
          return;
        }
        await pp.setProperty('demuxer-readahead-secs', wanted ? '0' : '1');
      } catch (e) {
        KazumiLogger().w(
          'PlayerController: failed to ${wanted ? 'suspend' : 'resume'} demuxer prefetch',
          error: e,
        );
      }
    });
  }

  Future<Player?> createVideoController(
    Map<String, String> httpHeaders,
    bool adBlockerEnabled, {
    required bool Function() canInstall,
    int offset = 0,
    VideoSourceFormat videoSourceFormat = VideoSourceFormat.auto,
  }) async {
    startOffset = offset;
    superResolutionMode = SuperResolutionMode.fromStorageValue(
      GStorage.getSetting(SettingsKeys.defaultSuperResolutionMode),
    );
    hAenable = GStorage.getSetting(SettingsKeys.hAenable);
    androidEnableOpenSLES = GStorage.getSetting(
      SettingsKeys.androidEnableOpenSLES,
    );
    hardwareDecoder = GStorage.getSetting(SettingsKeys.hardwareDecoder);
    autoPlay = GStorage.getSetting(SettingsKeys.autoPlay);
    playerDebugMode = GStorage.getSetting(SettingsKeys.playerDebugMode);

    if (!canInstall()) {
      return null;
    }
    final candidate = _OwnedPlayer(
      Player(
        configuration: PlayerConfiguration(
          bufferSize: cachePolicy.bufferSize,
          osc: false,
          logLevel: MPVLogLevel.values[debug.playerLogLevel],
          adBlocker: adBlockerEnabled,
        ),
      ),
    );
    final player = candidate.player;
    if (!canInstall()) {
      await candidate.dispose();
      return null;
    }
    _stopAutomaticShaders();
    _ownedPlayer = candidate;
    cachePolicy.startWatching();

    try {
      debug.playerLog.clear();
      await debug.setup(
        player,
        isCurrentPlayer: isCurrentPlayer,
        playerDebugMode: playerDebugMode,
      );
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      var pp = player.platform as NativePlayer;
      // media-kit 默认启用硬盘作为双重缓存，这可以维持大缓存的前提下减轻内存压力
      // media-kit 内部硬盘缓存目录按照 Linux 配置，这导致该功能在其他平台上被损坏
      // 该设置可以在所有平台上正确启用双重缓存
      await pp.setProperty("demuxer-cache-dir", await getPlayerTempPath());
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      await cachePolicy.apply();
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      await pp.setProperty("af", "scaletempo2=max-speed=8");
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }
      if (Platform.isAndroid) {
        await pp.setProperty("volume-max", "100");
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        if (androidEnableOpenSLES) {
          await pp.setProperty("ao", "opensles");
        } else {
          await pp.setProperty("ao", "audiotrack");
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      final bool proxyEnable = GStorage.getSetting(SettingsKeys.proxyEnable);
      if (proxyEnable) {
        final String proxyUrl = GStorage.getSetting(SettingsKeys.proxyUrl);
        final formattedProxy = ProxyUtils.getFormattedProxyUrl(proxyUrl);
        if (formattedProxy != null) {
          await pp.setProperty("http-proxy", formattedProxy);
          if (!isCurrentPlayer(player)) {
            return await _discardIfNotCurrent(candidate);
          }
          KazumiLogger().i('Player: HTTP 代理设置成功 $formattedProxy');
        }
      } else if (SystemProxyService.isActive) {
        final proxy = SystemProxyService.proxyFor('https');
        if (proxy != null) {
          await pp.setProperty("http-proxy", 'http://${proxy.$1}:${proxy.$2}');
          if (!isCurrentPlayer(player)) {
            return await _discardIfNotCurrent(candidate);
          }
          KazumiLogger().i('Player: 跟随系统代理 http://${proxy.$1}:${proxy.$2}');
        }
      }

      await player.setAudioTrack(AudioTrack.auto());
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      String? videoRenderer;
      if (Platform.isAndroid) {
        final String androidVideoRenderer = GStorage.getSetting(
          SettingsKeys.androidVideoRenderer,
        );

        if (androidVideoRenderer == 'auto') {
          // Older Vulkan drivers may render gpu-next as a black screen.
          final int androidSdkVersion =
              await PlatformEnvironmentService.getAndroidSdkVersion();
          if (!isCurrentPlayer(player)) {
            return await _discardIfNotCurrent(candidate);
          }
          if (androidSdkVersion >= 34) {
            videoRenderer = 'gpu-next';
          } else {
            videoRenderer = 'gpu';
          }
        } else {
          videoRenderer = androidVideoRenderer;
        }
      }

      if (videoRenderer == 'mediacodec_embed') {
        hAenable = true;
        hardwareDecoder = 'mediacodec';
        superResolutionMode = SuperResolutionMode.off;
      }

      videoController ??= VideoController(
        player,
        configuration: VideoControllerConfiguration(
          vo: videoRenderer,
          enableHardwareAcceleration: hAenable,
          enableAndroidSurfaceProducer: false,
          hwdec: hAenable ? hardwareDecoder : 'no',
          androidAttachSurfaceAfterVideoParameters: false,
        ),
      );
      player.setPlaylistMode(PlaylistMode.none);
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      bool showPlayerError = GStorage.getSetting(SettingsKeys.showPlayerError);
      player.stream.error.listen((event) {
        if (isCurrentPlayer(player)) {
          final actionableMessage = PlayerErrorMapper.toActionableMessage(
            event,
            isBuffering: playerBuffering,
          );
          if (actionableMessage != null) {
            KazumiDialog.showToast(
              message: actionableMessage,
              showActionButton: true,
            );
          } else if (showPlayerError) {
            KazumiDialog.showToast(
              message: '播放器内部错误 ${event.toString()} ${videoUrl()}',
              duration: const Duration(seconds: 5),
              showActionButton: true,
            );
          }
        }
        KazumiLogger().e(
          'PlayerController: Player intent error ${videoUrl()}',
          error: event,
        );
      });

      if ((!Platform.isAndroid || videoRenderer == 'gpu-next') &&
          GStorage.getSetting(SettingsKeys.superResolutionPrerender) &&
          (await pp.getProperty('options/gpu-next-prerender')).isNotEmpty) {
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        final nativeMax = double.tryParse(
          await pp.getProperty('option-info/gpu-next-prerender/max'),
        );
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        final frames = clampPrerenderFrames(
          GStorage.getSetting(SettingsKeys.superResolutionPrerenderDepth),
          limit: nativeMax != null && nativeMax.isFinite
              ? nativeMax.toInt()
              : 3,
        );
        final automatic = GStorage.getSetting(
          SettingsKeys.superResolutionPrerenderAuto,
        );
        final canUseAuto =
            automatic &&
            (await pp.getProperty('options/gpu-next-prerender-auto'))
                .isNotEmpty;
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
        await pp.setProperty('gpu-next-prerender', frames.toString());
        if (canUseAuto && isCurrentPlayer(player)) {
          if ((await pp.getProperty('options/gpu-next-prerender-window-ms'))
                  .isNotEmpty &&
              isCurrentPlayer(player)) {
            await pp.setProperty(
              'gpu-next-prerender-budget-mib',
              GStorage.getSetting(
                SettingsKeys.superResolutionPrerenderBudgetMiB,
              ).toString(),
            );
            if (isCurrentPlayer(player)) {
              await pp.setProperty(
                'gpu-next-prerender-window-ms',
                GStorage.getSetting(
                  SettingsKeys.superResolutionPrerenderWindowMs,
                ).toString(),
              );
            }
          }
          if (isCurrentPlayer(player)) {
            await pp.setProperty('gpu-next-prerender-auto', 'yes');
          }
        }
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      if (GStorage.getSetting(SettingsKeys.motionInterpolation)) {
        if (videoRenderer == 'mediacodec_embed') {
          KazumiDialog.showToast(message: '当前视频渲染器不支持 GPU 插帧');
        } else {
          // media_kit may set video-sync while creating its render context.
          await pp.waitForVideoControllerInitializationIfAttached;
          if (!isCurrentPlayer(player)) {
            return await _discardIfNotCurrent(candidate);
          }
          final dispatcher = PlatformDispatcher.instance;
          final refreshRate =
              (dispatcher.implicitView ?? dispatcher.views.firstOrNull)
                  ?.display
                  .refreshRate;
          // The libmpv render API does not provide the window's refresh rate.
          if (videoRenderer == null &&
              refreshRate != null &&
              refreshRate.isFinite &&
              refreshRate > 0) {
            await pp.setProperty(
              'display-fps-override',
              refreshRate.toString(),
            );
          }
          await pp.setProperty('tscale', 'oversample');
          await pp.setProperty('video-sync', 'display-resample');
          await pp.setProperty('interpolation', 'yes');
          if (!isCurrentPlayer(player)) {
            return await _discardIfNotCurrent(candidate);
          }
        }
      }

      if (superResolutionMode != SuperResolutionMode.off) {
        await setShader(superResolutionMode, player: player);
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      if (videoSourceFormat == VideoSourceFormat.hls) {
        await pp.setProperty('demuxer-lavf-format', 'hls');
        if (!isCurrentPlayer(player)) {
          return await _discardIfNotCurrent(candidate);
        }
      }

      await player.open(
        Media(
          videoUrl(),
          start: Duration(seconds: offset),
          httpHeaders: httpHeaders,
        ),
        play: autoPlay,
      );
      if (!isCurrentPlayer(player)) {
        return await _discardIfNotCurrent(candidate);
      }

      if (cachePolicy.networkAutomatic) {
        KazumiDialog.showToast(message: '移动数据下已自动开启低内存模式，可在播放设置中改为始终关闭');
      }

      return player;
    } catch (error, stackTrace) {
      if (identical(_ownedPlayer, candidate)) {
        cachePolicy.stopWatching();
        _stopAutomaticShaders();
        _ownedPlayer = null;
        videoController = null;
      }
      await candidate.dispose();
      Error.throwWithStackTrace(error, stackTrace);
    }
  }

  Future<void> setShader(SuperResolutionMode mode, {Player? player}) async {
    final currentPlayer = player ?? mediaPlayer;
    if (currentPlayer == null) return;

    await _shaderWrites.run(() async {
      if (!isCurrentPlayer(currentPlayer)) return;
      try {
        final nativePlayer = currentPlayer.platform as NativePlayer;
        await nativePlayer.waitForPlayerInitialization;
        await nativePlayer.waitForVideoControllerInitializationIfAttached;
        if (!isCurrentPlayer(currentPlayer)) return;

        await _applyShaders(
          _ownedPlayer!,
          nativePlayer,
          mode == SuperResolutionMode.automatic
              ? SuperResolutionMode.quality
              : mode,
        );
        if (!isCurrentPlayer(currentPlayer)) return;

        _stopAutomaticShaders();
        superResolutionMode = mode;
        if (mode == SuperResolutionMode.automatic) {
          _startAutomaticShaders(currentPlayer, nativePlayer);
        }
      } catch (e) {
        KazumiLogger().w('PlayerController: failed to set shader', error: e);
      }
    });
  }

  Future<void> _applyShaders(
    _OwnedPlayer owner,
    NativePlayer player,
    SuperResolutionMode mode,
  ) async {
    // Manual quality and the initial automatic tier share the same pipeline.
    final shader = mode == SuperResolutionMode.off
        ? SuperResolutionShader.fragment
        : SuperResolutionShader.fromStorageValue(
            GStorage.getSetting(SettingsKeys.superResolutionShader),
          );
    final selection = (mode, shader);
    if (owner.appliedShaders == selection) return;
    final useCompute = shader == SuperResolutionShader.compute;
    final shaders = switch (mode) {
      SuperResolutionMode.off => null,
      SuperResolutionMode.lightweight =>
        useCompute
            ? mpvAnime4KShadersLightweightCompute
            : mpvAnime4KShadersLightweight,
      SuperResolutionMode.efficiency =>
        useCompute ? mpvAnime4KShadersLiteCompute : mpvAnime4KShadersLite,
      SuperResolutionMode.quality =>
        useCompute ? mpvAnime4KShadersCompute : mpvAnime4KShaders,
      SuperResolutionMode.ultimate =>
        useCompute
            ? mpvAnime4KShadersUltimateCompute
            : mpvAnime4KShadersUltimate,
      SuperResolutionMode.automatic => throw ArgumentError.value(mode),
    };
    await player.command([
      'change-list',
      'glsl-shaders',
      if (shaders == null) ...[
        'clr',
        '',
      ] else ...[
        'set',
        buildShadersAbsolutePath(
          shaderAssetService.shadersDirectory.path,
          shaders,
        ),
      ],
    ], waitForInitialization: false);
    owner.appliedShaders = selection;
  }

  void _stopAutomaticShaders() {
    _autoShaderTimer?.cancel();
    _autoShaderTimer = null;
  }

  void _startAutomaticShaders(Player player, NativePlayer nativePlayer) {
    final adaptation = SuperResolutionAdaptation();
    var sampleInProgress = false;

    _autoShaderTimer = Timer.periodic(const Duration(seconds: 2), (
      timer,
    ) async {
      if (sampleInProgress) return;
      sampleInProgress = true;

      bool isActive() =>
          identical(_autoShaderTimer, timer) && isCurrentPlayer(player);
      bool isPlaying() {
        final state = player.state;
        return state.playing && !state.buffering && !state.completed;
      }

      Future<bool> canSample() async =>
          isActive() &&
          isPlaying() &&
          await nativePlayer.getProperty(
                'seeking',
                waitForInitialization: false,
              ) !=
              'yes';

      try {
        if (!await canSample() || !isActive()) {
          adaptation.resetSamples();
          return;
        }

        final drops = int.tryParse(
          await nativePlayer.getProperty(
            'frame-drop-count',
            waitForInitialization: false,
          ),
        );
        final renderOverBudget = await _renderOverBudget(nativePlayer);
        if (!await canSample() || !isActive()) {
          adaptation.resetSamples();
          return;
        }

        final nextMode = adaptation.sample(
          droppedFrames: drops,
          renderOverBudget: renderOverBudget,
        );
        if (nextMode == null) return;

        // Serialize mutations without delaying manual selections behind a sample.
        await _shaderWrites.run(() async {
          if (!await canSample() || !isActive()) {
            adaptation.resetSamples();
            return;
          }
          await _applyShaders(_ownedPlayer!, nativePlayer, nextMode);
          if (!isActive()) return;

          KazumiLogger().i(
            'PlayerController: automatic super resolution ${adaptation.mode.name} -> ${nextMode.name}',
          );
          adaptation.didApply(nextMode);
          if (nextMode == SuperResolutionMode.off) _stopAutomaticShaders();
        });
      } catch (e) {
        adaptation.resetSamples();
        if (isActive()) {
          KazumiLogger().w(
            'PlayerController: automatic super resolution update failed',
            error: e,
          );
        }
      } finally {
        sampleInProgress = false;
      }
    });
  }

  Future<bool> _renderOverBudget(NativePlayer player) async {
    // Use fresh frames. Redrawing a frame may reuse the upscaled result.
    // Backends without pass timing can still use the VO dropped-frame counter.
    Future<String> read(String property) =>
        player.getProperty(property, waitForInitialization: false);
    final passes = int.tryParse(await read('vo-passes/fresh/count'));
    if (passes == null || passes <= 0) return false;

    final fps = double.tryParse(await read('estimated-vf-fps'));
    final speed = double.tryParse(await read('speed'));
    if (fps == null ||
        !fps.isFinite ||
        fps <= 0 ||
        speed == null ||
        !speed.isFinite ||
        speed <= 0) {
      return false;
    }

    var renderNanoseconds = 0;
    for (var pass = 0; pass < passes; pass++) {
      final average = int.tryParse(await read('vo-passes/fresh/$pass/avg'));
      if (average == null) return false;
      renderNanoseconds += average;
    }
    // Leave some of the frame budget for decoding and presentation.
    final frameBudgetNanoseconds = 1e9 / (fps * speed);
    return renderNanoseconds >= frameBudgetNanoseconds * 0.9;
  }

  Future<void> setPlaybackSpeed(double playerSpeed) async {
    this.playerSpeed = playerSpeed;
    try {
      mediaPlayer!.setRate(playerSpeed);
    } catch (e) {
      KazumiLogger().e(
        'PlayerController: failed to set playback speed',
        error: e,
      );
    }
  }

  Future<void> setVolume(double value) async {
    updateVolume(value);
    await syncVolumeToDevice(preciseVolume >= 0 ? preciseVolume : volume);
  }

  @action
  void updateVolume(double value) {
    value = value.clamp(0.0, 100.0);
    preciseVolume = value;
    if (volume.toInt() == value.toInt()) {
      return;
    }
    volume = value;
  }

  /// 外部来源（硬件键、系统面板等）变更音量时同步，并清除手势缓存
  @action
  void applyExternalVolume(double value) {
    value = value.clamp(0.0, 100.0);
    preciseVolume = -1;
    volume = value;
  }

  void invalidatePreciseVolume() {
    preciseVolume = -1;
  }

  Future<void> syncVolumeToDevice([double? value]) async {
    final vol = (value ?? volume).clamp(0.0, 100.0);
    try {
      if (isDesktop()) {
        await mediaPlayer!.setVolume(vol);
      } else {
        await FlutterVolumeController.setVolume(vol / 100);
      }
    } catch (_) {}
  }

  @action
  void syncPlaybackState() {
    final player = mediaPlayer;
    if (player == null) return;

    final PlayerState state;
    try {
      state = player.state;
    } catch (_) {
      return;
    }
    if (playing != state.playing) {
      playing = state.playing;
    }
    if (isBuffering != state.buffering) {
      isBuffering = state.buffering;
    }
    if (currentPosition != state.position) {
      currentPosition = state.position;
    }
    if (buffer != state.buffer) {
      buffer = state.buffer;
    }
    if (duration != state.duration) {
      duration = state.duration;
    }
    if (completed != state.completed) {
      completed = state.completed;
    }
  }

  Future<void> playOrPause({
    required Future<void> Function() pause,
    required Future<void> Function() play,
  }) async {
    if (playerPlaying) {
      await pause();
    } else {
      await play();
    }
  }

  Future<void> stop() async {
    _stopAutomaticShaders();
    cachePolicy.stopWatching();
    final ownedPlayer = _ownedPlayer;
    _ownedPlayer = null;
    videoController = null;
    playing = false;
    loading = true;
    // media_kit stops playback as part of disposal before releasing native
    // resources. Debug subscriptions can be cancelled concurrently.
    await Future.wait([
      ownedPlayer?.dispose() ?? Future<void>.value(),
      _cancelDebugInfo(),
    ]);
  }

  Future<Uint8List?> screenshotPng() async {
    final player = mediaPlayer;
    if (player == null) {
      return null;
    }
    // Encode the captured frame natively; PlayerState dimensions may be stale.
    return player.safeScreenshot(format: 'image/png');
  }
}
