# SAGI Lumen V0.2

Built from the validated SAGI Lumen V0.1 physical-camera baseline.

## New football modes

### MATCH VIDEO
- Uses physical 1× wide camera.
- Prefers 4K 50 fps when available.
- Applies 180° shutter (1/100 s at 50 fps) with metered ISO estimate.
- Keeps manual ISO / SPEED / focus / WB controls.

### SPORTS PHOTO
- Three football presets:
  - 射门: 1/1600 s
  - 对抗: 1/1000 s
  - 特写: 1/640 s
- Each preset meters from the current live exposure and calculates an ISO value before locking the action shutter.
- 1× / 2× / 5× football focal-length shortcuts.
- One shutter press captures a 3-frame speed-priority burst.
- Uses the Apple processed-photo path at a fast <=13 MP output for lower capture latency.

## Safety
- Original PHOTO / VIDEO / PRO / PRO VIDEO / PORTRAIT / ASTRO remain available.
- V0.1 branch remains untouched and is the rollback baseline.


## V0.2.1 outdoor exposure fix
- Wait ~0.8 s for continuous AE to stabilize before locking football exposure.
- Sports Photo: if preferred shutter would require ISO below hardware minimum, automatically shorten shutter to protect highlights.
- Match Video: prefer 180° shutter; in strong sun, shorten shutter to prevent clipping and show an ND reminder if the user wants to keep 180°.
