#!/bin/bash
# 0.2.4：关键路径自动化测试。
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
  "$ROOT/ViceSubtitles/Resources/DownloadResumePolicy.swift" \
  "$ROOT/ViceSubtitles/Resources/PackDirectoryInstaller.swift" \
  "$ROOT/ViceSubtitles/Resources/PackManifestSecurity.swift"

"$OUT_DIR/critical_tests"
