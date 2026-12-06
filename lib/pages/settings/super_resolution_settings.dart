import 'dart:io';

import 'package:flutter/material.dart';
import 'package:kazumi/bean/settings/settings_detail_scaffold.dart';
import 'package:kazumi/pages/player/controller/player_super_resolution.dart';
import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/bean/settings/settings_list.dart';

class SuperResolutionSettings extends StatefulWidget {
  const SuperResolutionSettings({super.key});

  @override
  State<SuperResolutionSettings> createState() =>
      _SuperResolutionSettingsState();
}

class _SuperResolutionSettingsState extends State<SuperResolutionSettings> {
  late bool disableWarning;
  late bool prerender;
  late int prerenderDepth;
  late bool prerenderAuto;
  late int prerenderBudget;
  late int prerenderWindow;
  late SuperResolutionMode superResolutionMode;
  late SuperResolutionShader superResolutionShader;

  @override
  void initState() {
    super.initState();
    disableWarning = GStorage.getSetting<bool>(
      SettingsKeys.disableSuperResolutionWarning,
    );
    prerender = GStorage.getSetting(SettingsKeys.superResolutionPrerender);
    prerenderAuto = GStorage.getSetting(
      SettingsKeys.superResolutionPrerenderAuto,
    );
    prerenderBudget = GStorage.getSetting(
      SettingsKeys.superResolutionPrerenderBudgetMiB,
    );
    prerenderWindow = GStorage.getSetting(
      SettingsKeys.superResolutionPrerenderWindowMs,
    );
    prerenderDepth = clampPrerenderFrames(
      GStorage.getSetting(SettingsKeys.superResolutionPrerenderDepth),
    );
    superResolutionMode = SuperResolutionMode.fromStorageValue(
      GStorage.getSetting<int>(SettingsKeys.defaultSuperResolutionMode),
    );
    superResolutionShader = SuperResolutionShader.fromStorageValue(
      GStorage.getSetting<int>(SettingsKeys.superResolutionShader),
    );
  }

  Future<void> _choosePrerenderDepth() async {
    int? selected = prerenderDepth;
    int? budget = prerenderBudget;
    int? window = prerenderWindow;
    var automatic = prerenderAuto;
    final result =
        await showDialog<({int depth, bool automatic, int budget, int window})>(
          context: context,
          builder: (context) => StatefulBuilder(
            builder: (context, refresh) => AlertDialog(
              title: const Text('预渲染队列'),
              content: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('自动调整深度'),
                      value: automatic,
                      onChanged: (value) => refresh(() => automatic = value),
                    ),
                    if (automatic) ...[
                      const Text('根据片源帧率、GPU 耗时和系统可用内存调节。下面两项可留空。'),
                      TextFormField(
                        key: const ValueKey('budget'),
                        initialValue: prerenderBudget == 0
                            ? ''
                            : prerenderBudget.toString(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: '纹理预算（MiB）',
                          hintText: '留空时不额外限制',
                          errorText: budget == null ? '请输入有效的非负整数' : null,
                        ),
                        onChanged: (text) =>
                            refresh(() => budget = _optionalLimit(text)),
                      ),
                      TextFormField(
                        key: const ValueKey('window'),
                        initialValue: prerenderWindow == 0
                            ? ''
                            : prerenderWindow.toString(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: '前视窗口（毫秒）',
                          hintText: '留空时不额外限制',
                          errorText: window == null ? '请输入有效的非负整数' : null,
                        ),
                        onChanged: (text) =>
                            refresh(() => window = _optionalLimit(text)),
                      ),
                    ] else
                      TextFormField(
                        key: const ValueKey('frames'),
                        initialValue: (selected ?? prerenderDepth).toString(),
                        keyboardType: TextInputType.number,
                        decoration: InputDecoration(
                          labelText: '未来帧数',
                          errorText: selected == null ? '请输入有效的正整数' : null,
                        ),
                        onChanged: (text) => refresh(() {
                          final value = _optionalLimit(text);
                          selected =
                              value != null &&
                                  value > 0 &&
                                  value <= maxPrerenderFrames
                              ? value
                              : null;
                        }),
                      ),
                    if (!automatic) const Text('队列填满的估算 · 解码帧 / GPU 纹理（MiB）'),
                    if (!automatic && selected != null)
                      for (final (label, width, height) in const [
                        ('480p', 854, 480),
                        ('720p', 1280, 720),
                        ('1080p', 1920, 1080),
                        ('1440p', 2560, 1440),
                        ('2160p', 3840, 2160),
                      ])
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            '$label　'
                            '${_mib(width * height * selected! * 1.5)} / '
                            '${_mib(width * height * (selected! * 8 + 4))}',
                          ),
                        ),
                    const SizedBox(height: 12),
                    const Text(
                      '解码按 8 位 YUV 4:2:0 估算，GPU 按同尺寸 RGBA16F 缓存 '
                      '和一张 RGBA8 工作纹理估算。GPU 占用随实际输出尺寸变化，'
                      '这里未计入解码器额外缓冲、其他着色器纹理和驱动开销。'
                      '重新打开视频后生效。',
                    ),
                  ],
                ),
              ),
              actions: [
                TextButton(
                  onPressed: () => Navigator.pop(context),
                  child: const Text('取消'),
                ),
                TextButton(
                  onPressed:
                      (automatic
                          ? budget != null && window != null
                          : selected != null)
                      ? () => Navigator.pop(context, (
                          depth: selected ?? prerenderDepth,
                          automatic: automatic,
                          budget: budget ?? prerenderBudget,
                          window: window ?? prerenderWindow,
                        ))
                      : null,
                  child: const Text('确定'),
                ),
              ],
            ),
          ),
        );
    if (result == null || !mounted) return;
    await GStorage.putSetting(
      SettingsKeys.superResolutionPrerenderDepth,
      result.depth,
    );
    await GStorage.putSetting(
      SettingsKeys.superResolutionPrerenderAuto,
      result.automatic,
    );
    await GStorage.putSetting(
      SettingsKeys.superResolutionPrerenderBudgetMiB,
      result.budget,
    );
    await GStorage.putSetting(
      SettingsKeys.superResolutionPrerenderWindowMs,
      result.window,
    );
    if (mounted) {
      setState(() {
        prerenderBudget = result.budget;
        prerenderWindow = result.window;
        prerenderDepth = result.depth;
        prerenderAuto = result.automatic;
      });
    }
  }

  int? _optionalLimit(String text) {
    if (text.trim().isEmpty) return 0;
    final value = int.tryParse(text.trim());
    return value != null && value >= 0 && value <= 0x7fffffff ? value : null;
  }

  String _mib(num bytes) => (bytes / (1024 * 1024)).toStringAsFixed(1);

  @override
  Widget build(BuildContext context) {
    final hint = Text(
      Platform.isAndroid ? '需要开启硬件解码，仍不生效时将视频渲染器切换为 gpu' : '需要开启硬件解码',
    );
    return SettingsDetailScaffold(
      title: const Text('超分辨率'),
      body: SettingsList(
        sections: [
          SettingsRadioSection<SuperResolutionMode>(
            title: Text('档位'),
            bottomInfo: SuperResolutionShader.selectable ? null : hint,
            groupValue: superResolutionMode,
            onChanged: (SuperResolutionMode? value) {
              if (value == null) return;
              GStorage.putSetting<int>(
                SettingsKeys.defaultSuperResolutionMode,
                value.storageValue,
              );
              setState(() {
                superResolutionMode = value;
              });
            },
            tiles: [
              for (final mode in SuperResolutionMode.values)
                SettingsTile<SuperResolutionMode>.radioTile(
                  title: Text(mode.label),
                  description: mode.description == null
                      ? null
                      : Text(mode.description!),
                  radioValue: mode,
                ),
            ],
          ),
          if (SuperResolutionShader.selectable)
            SettingsRadioSection<SuperResolutionShader>(
              title: Text('着色器'),
              bottomInfo: hint,
              groupValue: superResolutionShader,
              onChanged: (SuperResolutionShader? value) {
                if (value == null) return;
                GStorage.putSetting<int>(
                  SettingsKeys.superResolutionShader,
                  value.storageValue,
                );
                setState(() {
                  superResolutionShader = value;
                });
              },
              tiles: [
                for (final shader in SuperResolutionShader.values)
                  SettingsTile<SuperResolutionShader>.radioTile(
                    title: Text(shader.label),
                    description: Text(shader.description),
                    radioValue: shader,
                  ),
              ],
            ),
          SettingsSection(
            title: Text('默认行为'),
            tiles: [
              SettingsTile.switchTile(
                leading: Icons.bolt_rounded,
                title: const Text('提前渲染（实验）'),
                description: const Text('需要支持预渲染的 gpu-next 版本，重新打开视频后生效'),
                initialValue: prerender,
                onToggle: (value) async {
                  prerender = value ?? !prerender;
                  await GStorage.putSetting(
                    SettingsKeys.superResolutionPrerender,
                    prerender,
                  );
                  if (mounted) setState(() {});
                },
              ),
              SettingsTile(
                leading: Icons.layers_outlined,
                title: const Text('预渲染队列深度'),
                description: Text(
                  prerenderAuto
                      ? '自动 · 根据帧率、GPU 耗时与纹理占用调整'
                      : '$prerenderDepth 帧 · 查看内存和 GPU 纹理估算',
                ),
                onPressed: (_) => _choosePrerenderDepth(),
              ),
              SettingsTile.switchTile(
                leading: Icons.notifications_off_rounded,
                title: Text('关闭提示'),
                description: Text('关闭每次启用超分辨率时的提示'),
                initialValue: disableWarning,
                onToggle: (value) async {
                  disableWarning = value ?? !disableWarning;
                  await GStorage.putSetting<bool>(
                    SettingsKeys.disableSuperResolutionWarning,
                    disableWarning,
                  );
                  if (mounted) setState(() {});
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}
