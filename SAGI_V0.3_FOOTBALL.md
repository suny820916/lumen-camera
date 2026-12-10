# SAGI Lumen V0.3 Football

V0.3 is a football-focused validation branch based on the verified V0.2 physical-wide-camera baseline.

## MATCH VIDEO
- Physical 1× wide camera.
- Prefer 4K / 50 fps.
- Stable metering before exposure lock; shutter is disabled while metering.
- Auto Protect: prefers 180° (1/100 at 50 fps), protects highlights in strong sun with predictable faster shutter steps.
- ND 180°: keeps the cinematic 180° shutter and warns when the ND is too weak or too strong.
- Optional WB lock after metering to prevent colour-temperature pumping.
- One-tap re-meter button.
- Continuous AF remains enabled.

## SPORTS PHOTO
- Football presets: Shot 1/1600, Duel 1/1000, Close-up 1/640.
- Soft ISO quality target around ISO 3200; in low light the app can relax shutter to 1/800, 1/640 or 1/320 respectively before using still higher ISO.
- Strong-light highlight protection can shorten shutter beyond the preset.
- 1× / 2× / 5× football zoom stops; physical-lens changes trigger a new meter cycle.
- Shot and Duel use 5-frame rapid burst; Close-up uses 3.
- Apple responsive capture, zero-shutter-lag (when supported), fast capture prioritization, and speed-priority processed photos are enabled for Sports Photo.

## Safety
- Existing V0.1/V0.2 branches are untouched.
- Bundle ID remains com.sagisports.lumen so the test build updates the same SAGI Lumen app.
