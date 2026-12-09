# SAGI Lumen V0.1 — iPhone 16 Pro validation build

Based on upstream **jeshiomurmu/lumen-camera** (Apache-2.0).

## Purpose
Validate one change only before broader SAGI customization:

- Normal **VIDEO** keeps upstream virtual multi-camera behavior.
- **PRO VIDEO** uses the physical **1× wide camera**.
- On iPhone 16 Pro, verify whether this exposes AVFoundation custom exposure so **ISO** and **SPEED** become manually adjustable.
- Target football test: **4K 50 fps + 180° shutter (~1/100 s)**.

## Acceptance test
1. Install the unsigned IPA alongside original Lumen.
2. Open **SAGI Lumen** → **PRO VIDEO**.
3. Select **4K / 50 fps**.
4. Tap **ISO**: it must show an adjustable dial, not “—”.
5. Tap **SPEED**: it must show shutter-angle choices.
6. Select **180°**; live status should be approximately **1/100 s** at 50 fps.
7. Record a short clip and verify save, audio, focus, and stability.

If ISO/SPEED remain unavailable, stop. Do not expand V0.1 with localization or presets until the camera-control path is proven.


Build trigger: Actions enabled for fork; validation build requested.

Validation build trigger after workflow activation.
