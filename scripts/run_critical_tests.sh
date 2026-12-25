#!/bin/bash
# 0.2.6：关键路径自动化测试（新增显示优先级三路状态机 / 叠加条规格 / 说话人配色）。
# 在 macOS（含 GitHub Actions macOS runner）构建前由 project.yml 的 preBuildScript 调用：
# 用系统 swiftc 编译纯逻辑源码 + scripts/critical_path_tests/main.swift，直接运行；
# 任一项失败以非零退出码让构建失败，保证每次发版都跑通。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
OUT_DIR="${TMPDIR:-/tmp}/vice-critical-tests-$$"
mkdir -p "$OUT_DIR"
trap 'rm -rf "$OUT_DIR"' EXIT

xcrun --sdk macosx swiftc -O -o "$OUT_DIR/critical_tests" \
  "$ROOT/scripts/critical_path_tests/main.swift" \
  "$ROOT/ViceSubtitles/App/RecognitionEngineDefault.swift" \
  "$ROOT/ViceSubtitles/App/AppUpdateFeed.swift" \
  "$ROOT/ViceSubtitles/App/AppVersion.swift" \
  "$ROOT/ViceSubtitles/App/OverlayDefaults.swift" \
  "$ROOT/ViceSubtitles/App/MainMenuSpec.swift" \
  "$ROOT/ViceSubtitles/App/DisplayPriority.swift" \
  "$ROOT/ViceSubtitles/Resources/DownloadResumePolicy.swift" \
  "$ROOT/ViceSubtitles/Resources/PackDirectoryInstaller.swift" \
  "$ROOT/ViceSubtitles/Resources/PackManifestSecurity.swift"

# 传入仓库根目录：版本一致性测试读取 project.yml / README.md 对照 AppVersion。
"$OUT_DIR/critical_tests" "$ROOT"
