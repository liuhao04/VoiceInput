# ax-probe

一次性诊断工具：看某个应用的焦点元素到底认不认 AX 文本写入。

排查"插入相关"的问题时，不要靠读代码猜某个应用支不支持 `kAXSelectedText` / `kAXValue`
写入——各家实现差得很远，而且**返回 `.success` 不代表真写进去了**。直接拿这个探针打一次。

```bash
swiftc -O axprobe.swift -o axprobe

./axprobe <bundleId 或 pid>                 # 只读：角色、全部属性、AXValue、选区
./axprobe <bundleId 或 pid> "要插入的文字"      # 再做一次 AXSelectedText 写入并复查
./axprobe <bundleId 或 pid> "要插入的文字" value # 改成 AXValue 写入（当前值 + 文字）
```

写入后会在 0ms / 50ms / 300ms / 1.3s 四个时间点各回读一次，专门用来看**回读延迟**。

## 2026-09-15 实测结论（Chromium 137，Chrome for Testing）

排查"识别文字插入两次"时打出来的，结论直接决定了 `PasteboardPaste` 的写法：

| 目标 | `AXSelectedText` 写入 | `AXValue` 写入 |
|---|---|---|
| Chromium `<textarea>` | 返回成功，**什么都没做**（等 1.3s 仍无变化） | 生效 |
| Chromium contenteditable | 返回成功，**什么都没做** | 生效 |
| AppKit 原生文本控件（TextEdit） | 生效，~50ms 后可验证 | — |

- **回读有刷新延迟**：`AXValue` 写入后 **0ms 回读到的还是旧值，50ms 才刷新**。
  写完立刻回读必然误判成"没插进去"。
- Chromium 默认懒加载无障碍树，`AXFocusedUIElement` 会返回 `-25212`。
  探针会先写 `AXEnhancedUserInterface`（Chrome 认）和 `AXManualAccessibility`（Electron 认）
  再轮询等树建起来。
