# Kynetix promo film

The Play Store promo (1440p, 60 fps, about 55 s) as an HTML timeline,
rendered frame by frame. No new tools: it uses the Playwright and installed
Google Chrome from `../store-screenshots`, plus ffmpeg.

- `index.html`: the film. `window.FILM.frame(t)` puts the page exactly at
  time `t` (every value is computed from `t`, nothing animates on its own),
  so each frame is deterministic. Cuts sit on the music's bar lines (84 BPM,
  a bar is 2.859 s, first downbeat 0.683 s).
- `render.mjs`: steps the frames, pipes JPEGs to ffmpeg, adds the music.

```
node render.mjs                                   # out/kynetix-promo.mp4
node render.mjs --from 12 --to 18 --fps 6 --out out/preview.mp4
node render.mjs --stills 7.5,15.5,43.8            # out/stills/*.png
```

## Footage

Phone clips live outside the repo, in
`Desktop/Kynetix-play-upload/video/clips/` (`typeit`, `dal`, `snap`, `body`,
`sets`, `done`, `medal`, `kyno`). They are recorded on a real phone with the QA build signed in
as the demo account (see `kynetix_ui/tool/store_demo/`):

1. Status bar demo mode on (clock 13:24, full battery, no notifications), and
   off again afterwards (`settings put global sysui_demo_allowed 0`).
2. `adb shell screenrecord --bit-rate 24000000 /sdcard/kx_<name>.mp4`, stop
   with `pkill -INT screenrecord`, then `adb pull`.
3. Convert to 60 fps all-intra so seeks are exact and fast:
   `ffmpeg -i raw.mp4 -vf fps=60,format=yuv420p -c:v libx264 -crf 14 -g 1 -an clip.mp4`.
4. Never keep footage of the system photo picker or the home screen: they
   show the phone owner's own photos and widgets. Cut them out (`-ss`) and
   delete the raw file.

If a clip or screenshot was captured with a different demo clock, repaint the
clock from one with the right time instead of re-recording:
`python clockfix.py video REF.png in.mp4 out.mp4` or
`python clockfix.py png REF.png shot.png` (dark screens; it redraws the digits
over each frame's own status-bar background).

Each scene in `SCENES` lists its clip segments as `[from, to, speed]`, and its
camera as `[scene seconds, scale, focus x, focus y]`: the focus is a point on
the phone (0 to 1) that glides to the middle of the right half. Move in on the
thing that changes; a phone at rest is unreadable on a phone.

Trim each clip to what the film uses. The page loads only the clips between
`--from` and `--to`, but a long all-intra clip still costs a lot of memory:
rendering two pieces side by side is safe on 16 GB, four is not. Join pieces
with ffmpeg's concat (`-c copy`), then add the music.

While recording, hide pop-up notifications
(`settings put global heads_up_notifications_enabled 0`) and put the old value
back afterwards.

## Music

`Desktop/Kynetix-play-upload/video/kynetix-music-original.wav` (original,
57.3 s). The film fades it out over its last 2.4 s.
