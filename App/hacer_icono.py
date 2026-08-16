#!/usr/bin/env python3
"""Genera el icono de la app: un disco con el reflejo ámbar."""
import os
import subprocess

from PIL import Image, ImageDraw, ImageFilter

OUT = "build/icono.iconset"
os.makedirs(OUT, exist_ok=True)
S = 1024
G = 4          # supermuestreo: dibujamos a 4x y reducimos, así los bordes salen suaves


def redondeado(lado, radio, color):
    img = Image.new("RGBA", (lado, lado), (0, 0, 0, 0))
    ImageDraw.Draw(img).rounded_rectangle([0, 0, lado - 1, lado - 1], radius=radio, fill=color)
    return img


lienzo = Image.new("RGBA", (S * G, S * G), (0, 0, 0, 0))

# fondo: degradado oscuro cálido, con las esquinas redondeadas de macOS
fondo = Image.new("RGBA", (S * G, S * G))
d = ImageDraw.Draw(fondo)
for y in range(S * G):
    t = y / (S * G)
    d.line([(0, y), (S * G, y)],
           fill=(int(30 + 26 * t), int(23 + 18 * t), int(16 + 12 * t), 255))
lienzo.paste(fondo, (0, 0), redondeado(S * G, 225 * G, (255, 255, 255, 255)))

c = S * G // 2
dib = ImageDraw.Draw(lienzo)

# el disco: anillos concéntricos del ámbar al dorado, como el reflejo de un CD
externo = int(S * G * 0.36)
interno = int(S * G * 0.085)
pasos = 190
for i in range(pasos):
    t = i / pasos
    r = externo - (externo - interno) * t
    # dos vueltas de tono para que parezca un reflejo iridiscente
    onda = abs(((t * 1.8) % 1.0) - 0.5) * 2
    col = (int(150 + 105 * onda), int(88 + 90 * onda), int(28 + 52 * onda), 255)
    dib.ellipse([c - r, c - r, c + r, c + r], fill=col)

# brillo diagonal, muy difuminado para que no se vean las aristas del polígono
brillo = Image.new("RGBA", (S * G, S * G), (0, 0, 0, 0))
ImageDraw.Draw(brillo).polygon(
    [(c - externo, c - externo // 3), (c + externo // 3, c - externo),
     (c + externo, c + externo // 3), (c - externo // 3, c + externo)],
    fill=(255, 255, 255, 34))
brillo = brillo.filter(ImageFilter.GaussianBlur(radius=38 * G // 4))
mascara_disco = Image.new("L", (S * G, S * G), 0)
ImageDraw.Draw(mascara_disco).ellipse(
    [c - externo, c - externo, c + externo, c + externo], fill=255)
lienzo.paste(Image.alpha_composite(lienzo.crop((0, 0, S * G, S * G)), brillo),
             (0, 0), mascara_disco)

# agujero central
dib.ellipse([c - interno, c - interno, c + interno, c + interno], fill=(24, 19, 14, 255))
dib.ellipse([c - interno, c - interno, c + interno, c + interno],
            outline=(255, 255, 255, 40), width=3 * G)

lienzo = lienzo.filter(ImageFilter.SMOOTH)
lienzo = lienzo.resize((S, S), Image.LANCZOS)

for lado in (16, 32, 64, 128, 256, 512, 1024):
    lienzo.resize((lado, lado), Image.LANCZOS).save(f"{OUT}/icon_{lado}x{lado}.png")
    if lado <= 512:
        lienzo.resize((lado * 2, lado * 2), Image.LANCZOS).save(f"{OUT}/icon_{lado}x{lado}@2x.png")

subprocess.run(["iconutil", "-c", "icns", OUT, "-o", "build/Copiador.icns"], check=True)
print("icono creado en build/Copiador.icns")
