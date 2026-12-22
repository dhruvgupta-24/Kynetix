"""Replace the status-bar clock with the one from a reference screenshot.

The clock is redrawn over each frame's own background, so it works on any
dark screen. Usage:
  clockfix.py png REF.png TARGET.png [...]
  clockfix.py video REF.png IN.mp4 OUT.mp4
"""
import subprocess, sys
import numpy as np
from PIL import Image

BOX = (slice(30, 78), slice(40, 184))   # rows, cols that hold the clock
BGCOLS = slice(400, 600)                 # empty status bar used for the background

def mask_from(ref):
    a = np.asarray(ref.convert('RGB')).astype(np.float32)
    bg = np.median(a[BOX[0], BGCOLS].reshape(-1, 3), axis=0)
    reg = a[BOX].mean(axis=2)
    lb = bg.mean()
    return np.clip((reg - lb) / (255.0 - lb), 0.0, 1.0)[..., None]

def patch(frame, alpha):
    bg = np.median(frame[BOX[0], BGCOLS].reshape(-1, 3), axis=0).astype(np.float32)
    frame[BOX] = np.clip(bg + alpha * (255.0 - bg), 0, 255).round().astype(np.uint8)
    return frame

def main():
    mode, ref = sys.argv[1], Image.open(sys.argv[2])
    alpha = mask_from(ref)
    if mode == 'png':
        for p in sys.argv[3:]:
            a = np.array(Image.open(p).convert('RGB'))
            Image.fromarray(patch(a, alpha)).save(p)
            print('patched', p)
        return
    src, out = sys.argv[3], sys.argv[4]
    w, h = 1220, 120
    dec = subprocess.Popen(['ffmpeg', '-v', 'error', '-i', src, '-vf', f'crop={w}:{h}:0:0', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'], stdout=subprocess.PIPE)
    strip = out + '.strip.mkv'
    enc = subprocess.Popen(['ffmpeg', '-v', 'error', '-y', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-s', f'{w}x{h}', '-r', '60', '-i', '-', '-c:v', 'ffv1', strip], stdin=subprocess.PIPE)
    n = 0
    while True:
        buf = dec.stdout.read(w * h * 3)
        if len(buf) < w * h * 3:
            break
        f = np.frombuffer(buf, np.uint8).reshape(h, w, 3).copy()
        enc.stdin.write(patch(f, alpha).tobytes()); n += 1
    enc.stdin.close(); enc.wait(); dec.wait()
    subprocess.run(['ffmpeg', '-v', 'error', '-y', '-i', src, '-i', strip, '-filter_complex', '[0:v][1:v]overlay=0:0,format=yuv420p',
                    '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '14', '-g', '1', '-an', out], check=True)
    import os; os.remove(strip)
    print('patched', n, 'frames ->', out)

main()
