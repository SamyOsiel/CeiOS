#!/bin/bash
# CeiOS · ci-prepare.sh — Genera los binarios de marca a partir de las
# fuentes vectoriales antes de compilar la ISO.
#   1. Renderiza los PNG de branding (icono, emblema, logo) desde los SVG.
#   2. Decodifica la foto del usuario (base64) si está versionada.
#   3. Compone el fondo oficial 1920x1080 con compose-wallpaper.py.
#   4. Genera el splash CeiOS (640x480 y 800x600) del menú de arranque.
# Todo se ejecuta en el contenedor Debian 12 del builder (ver Dockerfile).
set -e

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
BR="$ROOT/assets/branding"
WALL="$ROOT/assets/wallpaper"

echo "==> [prep 1/4] Renderizando PNGs de marca desde los SVG"
if command -v rsvg-convert >/dev/null 2>&1; then
  mkdir -p "$BR/png"
  for s in 512 128 64 48 32; do
    rsvg-convert -w "$s" -h "$s" "$BR/ceios-icon.svg" \
      -o "$BR/png/ceios-icon-$s.png"
  done
  rsvg-convert -w 512 -h 512 "$BR/ceios-emblema.svg" \
    -o "$BR/png/ceios-emblema-512.png"
  rsvg-convert -w 1024 "$BR/ceios-logo.svg" -o "$BR/png/ceios-logo-1024.png"
else
  echo "    rsvg-convert no disponible: se mantienen los PNG existentes."
fi

echo "==> [prep 2/4] Recuperando la foto oficial del fondo"
if [ -f "$WALL/wallpaper-usuario.jpg.b64" ]; then
  base64 -d "$WALL/wallpaper-usuario.jpg.b64" > "$WALL/wallpaper-usuario.jpg"
fi

echo "==> [prep 3/4] Componiendo el fondo oficial"
if [ -f "$WALL/wallpaper-usuario.jpg" ] \
   && python3 -c 'import PIL' 2>/dev/null; then
  python3 "$ROOT/scripts/compose-wallpaper.py" \
    "$WALL/wallpaper-usuario.jpg" \
    "$WALL/ceios-wallpaper-1920.png" \
    "$BR/png/ceios-emblema-512.png"
else
  echo "    Sin foto/PIL disponible: la ISO usará el fondo vectorial SVG."
fi

echo "==> [prep 4/4] Splash CeiOS para el menú de arranque (isolinux/GRUB)"
ISODIR="$ROOT/build/lb-config/config/bootloaders/isolinux"
if [ -f "$BR/ceios-splash.svg" ] && [ -f "$BR/ceios-emblema.svg" ] \
   && command -v rsvg-convert >/dev/null 2>&1 && command -v python3 >/dev/null 2>&1; then
  mkdir -p "$ISODIR"
  # El emblema se incrusta como <svg> anidado (sin referencias externas:
  # así el splash renderiza igual en rsvg-convert, cairosvg o cualquier
  # visor). El viewBox 0 0 512 512 escala el emblema a 140x140.
  python3 - "$BR/ceios-splash.svg" "$BR/ceios-emblema.svg" "$ISODIR/splash-src.svg" <<'PYEOF'
import re, sys, pathlib
tpl = pathlib.Path(sys.argv[1]).read_text()
emb = pathlib.Path(sys.argv[2]).read_text()
dst = sys.argv[3]
m = re.search(r'viewBox="([^"]+)"', emb)
vb = m.group(1) if m else "0 0 512 512"
inner = re.sub(r"^\s*<\?xml[^>]*\?>", "", emb)
nested = ('<svg x="250" y="52" width="140" height="140" '
          f'viewBox="{vb}" preserveAspectRatio="xMidYMid meet">{inner}</svg>')
out = tpl.replace("<!--EMBLEMA-->", nested)
pathlib.Path(dst).write_text(out)
PYEOF
  # 640x480: fondo del menú isolinux (vesamenu). 800x600: lo reutiliza el
  # tema GRUB de UEFI (live-build apunta desktop-image a splash800x600.png).
  rsvg-convert -w 640 -h 480 "$ISODIR/splash-src.svg" -o "$ISODIR/splash.png"
  rsvg-convert -w 800 -h 600 "$ISODIR/splash-src.svg" -o "$ISODIR/splash800x600.png"
  rm -f "$ISODIR/splash-src.svg"
  echo "    splash.png $(du -h "$ISODIR/splash.png" | cut -f1) / splash800x600.png $(du -h "$ISODIR/splash800x600.png" | cut -f1)"
else
  echo "    AVISO: faltan ceios-splash.svg, ceios-emblema.svg, rsvg-convert o python3; el splash no se regenera."
fi

echo "Preparación de marca lista."
