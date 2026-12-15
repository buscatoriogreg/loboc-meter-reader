"""Build the app's logo assets from the municipal seal.

Usage (from meter_reader_app/):
    python3 branding/make_icons.py ../react-frontend/public/loboc-seal.png

Writes the Android launcher icons (legacy + adaptive), the pre-Android-12
splash image, and assets/loboc-seal.png used inside the app. The source seal is
only ~127 px, so the larger launcher sizes are upscaled and slightly soft;
re-run with a bigger seal if one turns up.
"""
import os
import shutil
import sys

from PIL import Image

src = sys.argv[1]
res = 'android/app/src/main/res'
seal = Image.open(src).convert('RGBA')
seal = seal.crop(seal.getbbox())  # trim the transparent margin
side = max(seal.size)  # pad to a square so resizing never stretches it
sq = Image.new('RGBA', (side, side), (0, 0, 0, 0))
sq.alpha_composite(seal, ((side - seal.width) // 2, (side - seal.height) // 2))
seal = sq

# density -> (legacy icon px, adaptive layer px); 48 dp and 108 dp
densities = {'mdpi': (48, 108), 'hdpi': (72, 162), 'xhdpi': (96, 216),
             'xxhdpi': (144, 324), 'xxxhdpi': (192, 432)}


def centred(size, frac, bg=(0, 0, 0, 0)):
    canvas = Image.new('RGBA', (size, size), bg)
    inner = round(size * frac)
    s = seal.resize((inner, inner), Image.LANCZOS)
    canvas.alpha_composite(s, ((size - inner) // 2, (size - inner) // 2))
    return canvas


for d, (legacy, layer) in densities.items():
    folder = f'{res}/mipmap-{d}'
    # Pre-Android-8 icon: the round seal itself, small margin.
    centred(legacy, 0.92).save(f'{folder}/ic_launcher.png', optimize=True)
    # Adaptive icon: launchers mask to as little as the 66 dp safe zone of the
    # 108 dp canvas; the seal is round, so 66/108 keeps its rim visible.
    centred(layer, 0.62).save(f'{folder}/ic_launcher_foreground.png', optimize=True)
    Image.new('RGBA', (layer, layer), (255, 255, 255, 255)).save(
        f'{folder}/ic_launcher_background.png', optimize=True)
    # Splash on Android 11 and older (launch_background.xml): 96 dp seal.
    centred(legacy * 2, 1.0).save(f'{folder}/launch_image.png', optimize=True)

os.makedirs('assets', exist_ok=True)
shutil.copyfile(src, 'assets/loboc-seal.png')
print('ok', seal.size)
