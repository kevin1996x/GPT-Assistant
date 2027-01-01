# 私有资源输入格式

默认演示构建无需任何原画。完整构建可使用仓库 assets/assistant 目录中的四角色匹配图集；也可在遵循相应权利规定时自行提供其他匹配资源。原生桌宠在 pets 目录，相关素材仅限非商业用途，详见根目录 NOTICE.md。

```text
assets/assistant/
  remielle/
    mask.png
    atlas.webp
    timing.json
  a/
    mask.png
    atlas.webp
    wave.webp
    timing.json
  b2/
    (same files as a)
  seat/
    (same files as a)
```

- mask 是透明 RGBA 标准帧（开发样本为 192×208）；atlas 是 8×11 的透明 3072×4576 联动图集，单格 384×416。
- wave 为 3072×1248 的 24 格透明招手图集，3 行 8 列；只供三个小白布局。
- timing.json 的 states 使用 idle、running-right、running-left、waving、jumping、failed、waiting、working、review、look 顺序；delay 为正整数毫秒，前九组各 8 格，look 共 16 方向。wave 对应 waving.smooth 24 个正整数时长，需与 delay 的总时长相配。
- 原生 pet.json 与 spritesheet.webp 位于 pets 目录或对应 Release ZIP 中，按 Codex v2 资源方式另行安装。不能将同人资源据为己有、用于商业或未经授权长期公开分发。

如果你已持有合法本地旧版资源，构建参数可以指向旧版工作区 App 的 Contents/Resources，仅复制指定的五类文件到被忽略的本地 build 目录；其中旧图标不会被复制。此流程不代表取得公开分发许可。
