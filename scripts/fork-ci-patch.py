#!/usr/bin/env python3
"""把 fork 自有的流水线定制重新打到上游的 ios.yml 上（幂等，可重复执行）。

上游每次改 .github/workflows/ios.yml，都可能把这些定制冲掉，
所以 sync-fork 在每次合并上游之后都会跑一遍本脚本。

定制的五件事：
  1. 版本号生成：push 和 workflow_dispatch 到 main 都要出包。
  2. Publish release：允许 workflow_dispatch 到 main 时发布。
  3. Prune old releases：**禁用**，保留全部历史 Release 便于回滚。
  4. Refresh AltStore source：同样允许 workflow_dispatch 到 main。
  5. 版本号按历史最大 tag 递增：GITHUB_RUN_NUMBER 在 workflow 文件被重建后
     会从 0 重新计数，直接用它会把包打成比历史更小的版本号并覆盖旧 Release
     （曾出现 2.9.0.118 覆盖 2.9.0.141 的情况）。

只做文本替换，不解析 YAML，避免改动上游其它内容；每处都先判断是否已打过。
"""
import os
import sys

PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                    ".github/workflows/ios.yml")

PUBLISH_COND = ("if: github.ref == 'refs/heads/main' && "
                "(github.event_name == 'push' || github.event_name == 'workflow_dispatch')")

RESOLVE_STEP = r'''      - name: Resolve version (fork / monotonic across workflow rebuilds)
        if: github.ref == 'refs/heads/main'
        env:
          GH_TOKEN: ${{ secrets.GITHUB_TOKEN }}
        run: |
          set -euo pipefail
          # GITHUB_RUN_NUMBER 在 workflow 文件重建后从 0 重计，会打出比历史更小的
          # 版本号并覆盖已有 Release，所以按历史最大 v2.9.0.N tag 递增。
          MAX=$(gh release list --repo "$GITHUB_REPOSITORY" --limit 500 --json tagName \
                 --jq '[.[].tagName | capture("^v2\\.9\\.0\\.(?<n>[0-9]+)$")
                       | .n | tonumber] | max // 0' | tr -d '[:space:]')
          # FLOOR: 2026-12 清掉历史 2.9.0 系列 Release 后，现存 tag 最大只有 2.8.x，
          # 只靠上面的 MAX 会让版本号退回 2.9.0.1。把已发过的最低水位写死兜底。
          FLOOR=142
          if [ "$MAX" -lt "$FLOOR" ]; then
            echo "现存最大 tag 版 ${MAX} 低于水位 ${FLOOR}，按水位递增"
            MAX=$FLOOR
          fi
          N=$((MAX + 1))
          echo "MARKETING_VERSION=2.9.0.$N" >> "$GITHUB_ENV"
          echo "BUILD_NUMBER=$N" >> "$GITHUB_ENV"
          echo "版本号 2.9.0.${N} (仓库历史最大 ${MAX})"

'''

BUILD_OLD_EXPORT = (
    '          if [ "$GITHUB_REF" = "refs/heads/main" ]; then\n'
    '            export MARKETING_VERSION="2.9.0.${GITHUB_RUN_NUMBER}"\n'
    '          fi\n'
)
BUILD_NEW_EXPORT = (
    '          # fork: MARKETING_VERSION 已由 Resolve version 按历史最大 tag 递增生成\n'
)

RULES = [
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
    (
        "插入 Resolve version 步骤（按历史最大 tag 递增版本号）",
        "      - name: Build (no code signing)\n",
        RESOLVE_STEP + "      - name: Build (no code signing)\n",
    ),
    (
        "Build 不再用 GITHUB_RUN_NUMBER 拼版本号",
        BUILD_OLD_EXPORT,
        BUILD_NEW_EXPORT,
    ),
    (
        "build 号优先用已解析的序号",
        'CURRENT_PROJECT_VERSION="${GITHUB_RUN_NUMBER}"',
        'CURRENT_PROJECT_VERSION="${BUILD_NUMBER:-$GITHUB_RUN_NUMBER}"',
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
            if "Resolve version (fork" in src and new.startswith(RESOLVE_STEP):
                continue  # 步骤已插入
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
