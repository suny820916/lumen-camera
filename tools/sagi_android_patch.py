#!/usr/bin/env python3
from pathlib import Path

def replace(path, old, new):
    p = Path(path)
    s = p.read_text(encoding="utf-8")
    if old not in s:
        raise SystemExit(f"PATTERN NOT FOUND in {path}: {old[:120]!r}")
    p.write_text(s.replace(old, new, 1), encoding="utf-8")
    print("patched", path)

# 1) Brand + four SAGI shooting modes.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraViewModel.kt",
    'enum class Mode(val label: String) {\n    ASTRO("ASTRO"), PORTRAIT("PORTRAIT"), PHOTO("PHOTO"), VIDEO("VIDEO"), PRO("PRO"), PRO_VIDEO("PRO VIDEO");\n\n    val isVideo get() = this == VIDEO || this == PRO_VIDEO\n    val isPro get() = this == PRO || this == PRO_VIDEO\n}',
    'enum class Mode(val label: String) {\n    ASTRO("ASTRO"), PORTRAIT("肖像"), PHOTO("抓拍"), VIDEO("视频"), PRO("首发合影"), PRO_VIDEO("PRO VIDEO");\n\n    val isVideo get() = this == VIDEO || this == PRO_VIDEO\n    // SAGI: PRO is repurposed as an automatic pre-match/starting-XI photo mode.\n    val isPro get() = this == PRO_VIDEO\n}'
)

# 2) Starting-XI mode: max-resolution ISP still, without forcing RAW/manual streams.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraViewModel.kt",
    'val maxRes = st.maxResolution && c.ultraHighRes\n                            val wantRaw = c.supportsRaw && (st.photoEngine == PhotoEngine.LUMEN || st.saveRaw || s.mode == Mode.PRO)',
    'val maxRes = c.ultraHighRes && (st.maxResolution || s.mode == Mode.PRO)\n                            val wantRaw = c.supportsRaw && (st.photoEngine == PhotoEngine.LUMEN || st.saveRaw) && s.mode != Mode.PRO'
)
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraViewModel.kt",
    'val rawBurst = st.photoEngine == PhotoEngine.LUMEN && engine.rawReader != null &&\n                !(s.mode == Mode.PRO && st.saveRaw) && s.mode != Mode.PORTRAIT && s.mode != Mode.ASTRO',
    'val rawBurst = st.photoEngine == PhotoEngine.LUMEN && engine.rawReader != null &&\n                s.mode != Mode.PRO && s.mode != Mode.PORTRAIT && s.mode != Mode.ASTRO'
)

# 3) Camera UI: only the four practical football modes, in the desired order.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraScreen.kt",
    'private val MODES = listOf(Mode.ASTRO, Mode.PORTRAIT, Mode.PHOTO, Mode.VIDEO, Mode.PRO, Mode.PRO_VIDEO)',
    'private val MODES = listOf(Mode.PHOTO, Mode.PRO, Mode.PORTRAIT, Mode.VIDEO)'
)

# Hide pro-only technical controls in the repurposed Starting-XI mode.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraScreen.kt",
    'if (ui.mode.isPro || ui.mode == Mode.ASTRO) {',
    'if (ui.mode == Mode.PRO_VIDEO || ui.mode == Mode.ASTRO) {'
)
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraScreen.kt",
    'if (ui.mode.isPro && caps != null && !ui.controlsOpen) ProPanel(vm, ui.controls, caps, ui.proParam,',
    'if (ui.mode == Mode.PRO_VIDEO && caps != null && !ui.controlsOpen) ProPanel(vm, ui.controls, caps, ui.proParam,'
)

# Replace RAW status with a SAGI pre-match status pill.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/CameraScreen.kt",
    'mode == Mode.PRO && ui.current?.supportsRaw == true -> StatusPill("RAW", e.st.saveRaw, "RAW") {\n                vm.updateSettings { it.copy(saveRaw = !it.saveRaw) }\n            }',
    'mode == Mode.PRO -> StatusPill("SAGI · 首发合影", false, "Starting XI")'
)

# 4) SAGI green accent.
replace(
    "android/app/src/main/java/app/lumen/camera/ui/theme/Theme.kt",
    'val Accent = Color(0xFFFFC83D)',
    'val Accent = Color(0xFF30D158)'
)

# 5) App label.
replace(
    "android/app/src/main/res/values/strings.xml",
    '<string name="app_name">Lumen Camera</string>',
    '<string name="app_name">SAGI Lumen</string>'
)

# 6) Stable recognizable Android version. Keep official applicationId so SAGI HOME opens it directly.
replace(
    "android/app/build.gradle.kts",
    'versionCode = buildNumber\n        versionName = "1.0.$buildNumber"',
    'versionCode = 70101\n        versionName = "0.7.1-sagi-android"'
)

print("SAGI Android V0.7.1 patch complete")
