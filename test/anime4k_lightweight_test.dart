import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/utils/constants.dart';

void main() {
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
}
