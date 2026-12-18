#!/usr/bin/env python3
"""把 fork 自有的流水线定制重新打到上游的 ios.yml 上（幂等，可重复执行）。

上游每次改 .github/workflows/ios.yml，都可能把这些定制冲掉，
所以 sync-fork 在每次合并上游之后都会跑一遍本脚本。

定制的四件事：
  1. 版本号生成：push 和 workflow_dispatch 到 main 都要生成 2.9.0.<run>，
     否则手动触发同步时 tag 会退化成 project.yml 里的固定版本，覆盖已有 Release。
  2. Publish release：允许 workflow_dispatch 到 main 时发布（同步后手动触发也要出包）。
  3. Prune old releases：**禁用**。fork 要求保留全部历史 Release 以便回滚。
  4. Refresh AltStore source：同样允许 workflow_dispatch 到 main。

只做文本替换，不解析 YAML，避免改动上游其它内容；每处都先判断是否已打过。
"""
import os
import sys

PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    ".github/workflows/ios.yml")

PUBLISH_COND = "if: github.ref == 'refs/heads/main' && (github.event_name == 'push' || github.event_name == 'workflow_dispatch')"

RULES = [
    # (说明, 原文本, 新文本)
    (
        "版本号生成放宽到 workflow_dispatch",
        'if [ "$GITHUB_EVENT_NAME" = "push" ] && [ "$GITHUB_REF" = "refs/heads/main" ]; then',
        'if [ "$GITHUB_REF" = "refs/heads/main" ]; then',
    ),
    (
        "Publish release 允许手动触发",
        "      - name: Publish release\n        if: github.event_name == 'push' && github.ref == 'refs/heads/main'\n",
        "      - name: Publish release\n        " + PUBLISH_COND + "\n",
    ),
    (
        "禁用自动剪枝，保留全部历史 Release",
        "      - name: Prune old releases (keep 5)\n        if: github.event_name == 'push' && github.ref == 'refs/heads/main'\n",
        "      - name: Prune old releases (keep 5)\n        if: false  # fork: 保留全部历史 Release 便于回滚，禁止自动剪枝\n",
    ),
    (
        "Refresh AltStore source 允许手动触发",
        "      - name: Refresh AltStore source\n        if: github.event_name == 'push' && github.ref == 'refs/heads/main'\n",
        "      - name: Refresh AltStore source\n        " + PUBLISH_COND + "\n",
    ),
]


def main():
    if not os.path.exists(PATH):
        print(f"找不到 {PATH}", file=sys.stderr)
        return 1
    src = open(PATH, encoding="utf-8").read()
    changed = []

    for desc, old, new in RULES:
        if old == new:
            continue
        if old in src:
            src = src.replace(old, new, 1)
            changed.append(desc)
        elif new in src:
            pass  # 已经打过
        else:
            print(f"  · 跳过（上游结构已变，需人工确认）：{desc}")

    if changed:
        open(PATH, "w", encoding="utf-8").write(src)
        print("已重新应用 fork 定制：")
        for c in changed:
            print(f"  ✓ {c}")
    else:
        print("fork 定制已是最新，无需改动")
    return 0


if __name__ == "__main__":
    sys.exit(main())
