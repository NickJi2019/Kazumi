import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';

void main() {
  test('preview queue depth respects application and native limits', () {
    expect(clampPrerenderFrames(0), 1);
    expect(clampPrerenderFrames(2), 2);
    expect(clampPrerenderFrames(99), 99);
    expect(clampPrerenderFrames(1 << 32), maxPrerenderFrames);
    expect(clampPrerenderFrames(8, limit: 3), 3);
  });
}
