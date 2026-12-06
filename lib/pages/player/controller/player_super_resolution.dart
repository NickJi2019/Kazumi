enum SuperResolutionMode {
  off(
    storageValue: 1,
    label: '关闭',
    description: '默认禁用超分辨率',
  ),
  efficiency(
    storageValue: 2,
    label: '效率档',
    description: '默认启用基于Anime4K的超分辨率 (效率优先)',
  ),
  quality(
    storageValue: 3,
    label: '质量档',
    description: '默认启用基于Anime4K的超分辨率 (质量优先)',
  ),
  ultimate(
    storageValue: 4,
    label: '极致档',
    description: 'Anime4K A+A HQ，适合 2 倍或以上放大，GPU 开销较高',
  ),
  automatic(
    storageValue: 5,
    label: '自动档',
    description: '从质量档开始，根据渲染耗时与掉帧自动降档',
  );

  const SuperResolutionMode({
    required this.storageValue,
    required this.label,
    required this.description,
  });

  final int storageValue;
  final String label;
  final String description;

  static SuperResolutionMode fromStorageValue(int value) {
    return SuperResolutionMode.values.firstWhere(
      (mode) => mode.storageValue == value,
      orElse: () => SuperResolutionMode.off,
    );
  }
}

/// Downgrade only after sustained overload, with a fresh baseline at each tier.
class SuperResolutionAdaptation {
  SuperResolutionMode mode = SuperResolutionMode.quality;
  bool _hasBaseline = false;
  int? _previousDrops;
  int _overloadedSamples = 0;

  SuperResolutionMode? sample({
    required int? droppedFrames,
    required bool renderOverBudget,
  }) {
    final previousDrops = _previousDrops;
    _previousDrops = droppedFrames;
    if (!_hasBaseline) {
      _hasBaseline = true;
      return null;
    }

    final consecutiveDrops = droppedFrames != null &&
        previousDrops != null &&
        droppedFrames - previousDrops >= 2;
    _overloadedSamples =
        renderOverBudget || consecutiveDrops ? _overloadedSamples + 1 : 0;
    if (_overloadedSamples < 2) return null;

    return switch (mode) {
      SuperResolutionMode.quality => SuperResolutionMode.efficiency,
      SuperResolutionMode.efficiency => SuperResolutionMode.off,
      _ => null,
    };
  }

  void didApply(SuperResolutionMode mode) {
    this.mode = mode;
    resetSamples();
  }

  void resetSamples() {
    _hasBaseline = false;
    _previousDrops = null;
    _overloadedSamples = 0;
  }
}


// mpv stores the requested image count as a signed int and includes
// the current frame in that count.
const maxPrerenderFrames = 0x7ffffffe;

int clampPrerenderFrames(int frames, {int limit = maxPrerenderFrames}) =>
    frames.clamp(1, limit.clamp(1, maxPrerenderFrames));
