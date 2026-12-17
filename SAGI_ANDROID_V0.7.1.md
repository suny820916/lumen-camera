# SAGI Lumen Android V0.7.1

Android port for OPPO Find X6, based on current Lumen Camera Android code.

## SAGI four-mode layout
- 抓拍 — PHOTO
- 首发合影 — automatic high-resolution still mode
- 肖像 — on-device portrait segmentation
- 视频 — VIDEO

## Brand/behavior
- App label: SAGI Lumen
- SAGI green accent
- No generative redraw of match photos
- Keeps the original Camera2 / MediaCodec / Lumen processing stack
- Package stays `app.lumen.camera` so SAGI HOME V2.2 can launch it directly
- Version: `0.7.1-sagi-android`

This is the first Android port of the iOS SAGI V0.7.1 direction. The iOS-only Sports BEST/PICK ranking and transparent PNG pre-match cutout remain separate follow-up items.
