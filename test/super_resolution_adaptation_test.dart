import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/utils/constants.dart';

void main() {
  test('preview queue depth respects application and native limits', () {
    expect(clampPrerenderFrames(0), 1);
    expect(clampPrerenderFrames(2), 2);
    expect(clampPrerenderFrames(99), 99);
    expect(clampPrerenderFrames(1 << 32), maxPrerenderFrames);
    expect(clampPrerenderFrames(8, limit: 3), 3);
  });

  test('stored mode IDs round-trip and preserve the old selections', () {
    expect(SuperResolutionMode.fromStorageValue(1), SuperResolutionMode.off);
    expect(
      SuperResolutionMode.fromStorageValue(2),
      SuperResolutionMode.efficiency,
    );
    expect(
      SuperResolutionMode.fromStorageValue(3),
      SuperResolutionMode.quality,
    );
    expect(SuperResolutionMode.fromStorageValue(999), SuperResolutionMode.off);
    for (final mode in SuperResolutionMode.values) {
      expect(SuperResolutionMode.fromStorageValue(mode.storageValue), mode);
    }
  });

  test('lightweight uses only clamp and M restoration', () {
    expect(mpvAnime4KShadersLightweight, [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M.glsl',
    ]);
    expect(mpvAnime4KShadersLightweightCompute, [
      'Anime4K_Clamp_Highlights.glsl',
      'Anime4K_Restore_CNN_M_Compute.glsl',
    ]);
  });

  test('A+A HQ restores again after the first upscale', () {
    expect(mpvAnime4KShadersUltimate, [
      ...mpvAnime4KShaders.take(3),
      'Anime4K_Restore_CNN_M.glsl',
      ...mpvAnime4KShaders.skip(3),
    ]);
    expect(mpvAnime4KShadersUltimateCompute, [
      ...mpvAnime4KShadersCompute.take(3),
      'Anime4K_Restore_CNN_M_Compute.glsl',
      ...mpvAnime4KShadersCompute.skip(3),
    ]);
  });

  test(
    'isolated dropped frames and stale counts do not trigger a downgrade',
    () {
      final adaptation = SuperResolutionAdaptation();
      SuperResolutionMode? sample(int drops) =>
          adaptation.sample(droppedFrames: drops, renderOverBudget: false);

      expect(sample(100), isNull);
      expect(sample(103), isNull);
      expect(sample(103), isNull);
      expect(sample(105), isNull);
      adaptation.resetSamples();
      expect(sample(120), isNull);
      expect(sample(122), isNull);
      expect(sample(124), SuperResolutionMode.efficiency);
      adaptation.didApply(SuperResolutionMode.efficiency);
      expect(sample(140), isNull);
      expect(sample(142), isNull);
      expect(sample(144), SuperResolutionMode.lightweight);
      adaptation.didApply(SuperResolutionMode.lightweight);
      expect(sample(150), isNull);
      expect(sample(152), isNull);
      expect(sample(154), SuperResolutionMode.off);
    },
  );

  test('render timings alone can trigger a downgrade', () {
    final adaptation = SuperResolutionAdaptation();
    SuperResolutionMode? sample(bool overBudget) =>
        adaptation.sample(droppedFrames: null, renderOverBudget: overBudget);

    expect(sample(true), isNull);
    expect(sample(true), isNull);
    expect(sample(false), isNull);
    expect(sample(true), isNull);
    expect(sample(true), SuperResolutionMode.efficiency);
  });
}
