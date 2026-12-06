import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/utils/constants.dart';

void main() {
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
}
