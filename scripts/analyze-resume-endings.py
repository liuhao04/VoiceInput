#!/usr/bin/env python3
"""分析日志：每次"点击面板进入编辑 → 点击继续识别"之后，
是否都是"回车键结束"。

用法:
    python3 scripts/analyze-resume-endings.py [日志路径...]
默认分析:
    ~/Library/Logs/VoiceInput.log
    ~/Library/Logs/VoiceInput Personal.log
"""
import re
import sys
from pathlib import Path

LINE_RE = re.compile(r"^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d+\+\d{4})\s+\[[^\]]+\]\s+(.*)$")

PANEL_EDIT  = "[Panel] 点击面板，停止录音进入编辑模式"
PANEL_RESUME = "[Panel] 点击继续识别按钮"
END_ENTER   = "[Hotkey] 检测到回车键，停止录音并插入文本"
END_ESC     = "[Hotkey] 检测到 ESC 键，取消录音"

# 任意可能"结束这段继续识别"的标记。回车 / ESC / 再次点面板 / 触发键再次按下 都算结束。
END_PATTERNS = [
    ("enter",        END_ENTER),
    ("esc",          END_ESC),
    ("panel-edit",   PANEL_EDIT),
    ("trigger-fn",   "[Hotkey] 触发键 Fn 确认触发"),
    ("trigger-ropt", "[Hotkey] 触发键 右Option 确认触发"),
]

def parse(path: Path):
    events = []
    with path.open("r", errors="replace") as f:
        for line in f:
            m = LINE_RE.match(line)
            if not m:
                continue
            ts, msg = m.group(1), m.group(2)
            for tag, needle in [("edit", PANEL_EDIT), ("resume", PANEL_RESUME)] + END_PATTERNS:
                if needle in msg:
                    events.append((ts, tag, msg))
                    break
    return events

def analyze(events):
    """对每个 resume 事件，向后找第一个结束事件。"""
    sessions = []
    for i, (ts, tag, _) in enumerate(events):
        if tag != "resume":
            continue
        end_tag, end_ts = None, None
        for j in range(i + 1, len(events)):
            ts2, tag2, _ = events[j]
            if tag2 in {t for t, _ in END_PATTERNS}:
                end_tag, end_ts = tag2, ts2
                break
            if tag2 == "resume":
                # 中间又一次 resume 没有 end，不应发生；记为 unknown
                end_tag, end_ts = "no-end-before-next-resume", ts2
                break
        if end_tag is None:
            end_tag = "no-end-eof"
        sessions.append((ts, end_tag, end_ts))
    return sessions

def main():
    paths = [Path(p) for p in sys.argv[1:]] or [
        Path.home() / "Library/Logs/VoiceInput.log",
        Path.home() / "Library/Logs/VoiceInput Personal.log",
    ]

    total = 0
    by_end = {}
    non_enter = []

    for path in paths:
        if not path.exists():
            print(f"⚠️  未找到 {path}")
            continue
        events = parse(path)
        sessions = analyze(events)
        print(f"\n=== {path.name}: {len(sessions)} 次 继续识别 会话 ===")
        for resume_ts, end_tag, end_ts in sessions:
            total += 1
            by_end[end_tag] = by_end.get(end_tag, 0) + 1
            if end_tag != "enter":
                non_enter.append((path.name, resume_ts, end_tag, end_ts))

    print(f"\n=== 汇总（共 {total} 次） ===")
    for tag, cnt in sorted(by_end.items(), key=lambda x: -x[1]):
        pct = (cnt / total * 100) if total else 0
        print(f"  {tag:30s} {cnt:4d}  ({pct:5.1f}%)")

    if non_enter:
        print(f"\n=== 非回车结尾的会话 ({len(non_enter)}) ===")
        for name, resume_ts, end_tag, end_ts in non_enter:
            print(f"  [{name}] resume={resume_ts}  end={end_tag}@{end_ts}")
    else:
        print("\n✅ 所有 继续识别 都以回车结尾。")

if __name__ == "__main__":
    main()
