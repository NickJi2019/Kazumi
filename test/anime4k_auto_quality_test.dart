import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';

void main() {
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
      expect(sample(144), SuperResolutionMode.off);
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
