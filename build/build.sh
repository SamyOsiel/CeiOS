#!/usr/bin/env bash
# CeiOS · build.sh — Compila la ISO de CeiOS con live-build.
# Uso:   sudo ./build/build.sh          (Debian 12 nativo)
#        docker run --rm -v "$PWD":/work ceios-builder
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
LB="$ROOT/build/lb-config"
INC="$LB/config/includes.chroot"

if [ "$(id -u)" -eq 0 ]; then SUDO=""; else SUDO="sudo"; fi

echo "==> [1/4] Sincronizando scripts, tema y assets en includes.chroot"
rm -rf "$INC"
mkdir -p "$INC/usr/local/bin/ceios" \
         "$INC/usr/share/ceios/assets" \
         "$INC/usr/share/applications"
cp -r "$ROOT/theme/includes.chroot/." "$INC/"
install -m 0755 "$ROOT/scripts/"*.sh "$INC/usr/local/bin/ceios/"
# Marca: emblema (rombo + estrella + ramas + bandera cubana), icono y logo
cp "$ROOT/assets/branding/ceios-logo.svg" "$INC/usr/share/ceios/assets/ceios-logo.svg"
cp "$ROOT/assets/branding/ceios-icon.svg" "$INC/usr/share/ceios/assets/ceios-icon.svg"
cp "$ROOT/assets/branding/ceios-emblema.svg" "$INC/usr/share/ceios/assets/ceios-emblema.svg"
if [ -d "$ROOT/assets/branding/png" ]; then
  mkdir -p "$INC/usr/share/ceios/assets/png"
  cp "$ROOT/assets/branding/png/"*.png "$INC/usr/share/ceios/assets/png/" 2>/dev/null || true
fi

# Fondo oficial (PNG ya compuesto 1920x1080, incluye la imagen del usuario)
cp "$ROOT/assets/wallpaper/ceios-wallpaper-1920.png" \
   "$INC/usr/share/wallpapers/ceios_tmp_wall.png" 2>/dev/null || true
mkdir -p "$INC/usr/share/wallpapers/ceios"
if [ -f "$INC/usr/share/wallpapers/ceios_tmp_wall.png" ]; then
  mv "$INC/usr/share/wallpapers/ceios_tmp_wall.png" \
     "$INC/usr/share/wallpapers/ceios/ceios-wallpaper-1920.png"
fi
cp "$ROOT/assets/wallpaper/ceios-wallpaper.svg" "$INC/usr/share/ceios/assets/ceios-wallpaper.svg"

# Fondo con la imagen del usuario: usa el PNG precompuesto si existe;
# solo lo regenera con ImageMagick si falta.
if [ -f "$ROOT/assets/wallpaper/wallpaper-usuario.jpg" ] \
   && [ ! -f "$ROOT/assets/wallpaper/ceios-wallpaper-usuario.png" ] \
   && command -v convert >/dev/null 2>&1; then
  echo "==> Fondo personalizado: componiendo wallpaper-usuario.jpg (centrado)"
  bash "$ROOT/scripts/make-wallpaper.sh" \
    "$ROOT/assets/wallpaper/wallpaper-usuario.jpg" \
    "$ROOT/assets/wallpaper/ceios-wallpaper-usuario.png" || true
fi
if [ -f "$ROOT/assets/wallpaper/ceios-wallpaper-usuario.png" ]; then
  cp "$ROOT/assets/wallpaper/ceios-wallpaper-usuario.png" \
     "$INC/usr/share/ceios/assets/ceios-wallpaper-usuario.png"
fi

echo "==> [2/4] Configurando live-build"
cd "$LB"
# La limpieza va ANTES de lb config: lb clean --all borra .build/* incluido
# el sello .build/config que exige lb build ("the following stage is
# required to be done first: config" si falta).
$SUDO lb clean --all >/dev/null 2>&1 || true
sh auto/config

echo "==> [2b] Repositorio apt mínimo dentro de la ISO (instala GRUB sin internet)"
# El instalador de Debian (bootloader-config) hace apt-get install grub-*
# en el SISTEMA DESTINO. Sin internet eso solo funciona si la ISO lleva un
# repositorio apt propio: sources-media ya monta la ISO en el destino como
# «deb [trusted=yes] file:/run/live/medium bookworm main», así que basta con
# publicar dists/bookworm + pool en la raíz del sistema de ficheros de la ISO
# (config/includes.binary se copia tal cual a la raíz por binary_includes).
$SUDO apt-get update -qq
REPO="$LB/config/includes.binary"
rm -rf "$REPO"
mkdir -p "$REPO/dists/bookworm/main/binary-amd64" "$REPO/pool/main"
# Cierre recursivo completo de dependencias (sin recomendados ni conflictos):
# así «apt-get -y install grub-pc|grub-efi-amd64» del instalador resuelve
# siempre, aunque el destino no tenga ni una sola de esas librerías.
( cd "$REPO/pool/main" && apt-get download $(
    apt-cache depends --recurse --no-recommends --no-suggests \
      --no-conflicts --no-breaks --no-replaces --no-enhances \
      grub-pc grub-efi-amd64 efibootmgr ucf \
      | grep '^\w' | sort -u ) )
( cd "$REPO" && dpkg-scanpackages --arch amd64 pool \
    > dists/bookworm/main/binary-amd64/Packages 2>/dev/null )
gzip -9 -k -f "$REPO/dists/bookworm/main/binary-amd64/Packages"
cat > "$REPO/dists/bookworm/Release" <<EOF
Origin: CeiOS
Label: CeiOS
Suite: bookworm
Codename: bookworm
Date: $(date -u -R)
Architectures: amd64
Components: main
Description: CeiOS - repositorio de instalacion (GRUB sin conexion)
EOF
( cd "$REPO" && apt-ftparchive release dists/bookworm \
    >> dists/bookworm/Release 2>/dev/null )
echo "    Paquetes del repo: $(ls "$REPO"/pool/main/*.deb 2>/dev/null | wc -l)"

echo "==> [3/4] Compilando (tarda 10-30 min según la red)"
rc=0
$SUDO lb build 2>&1 | tee lb-build.log || rc=$?
if [ "$rc" -ne 0 ]; then
  echo ""
  echo "==> lb build FALLÓ (código $rc) — ÚLTIMAS 60 LÍNEAS DEL LOG:"
  tail -n 60 lb-build.log || true
  echo ""
  echo "==> LÍNEAS DE ERROR RELEVANTES:"
  grep -nE "E: |ERROR|error:|failed|Failure|cannot|No such|not found|denied|Operation not permitted" \
    lb-build.log | tail -n 15 || true
  echo ""
  echo "==> Emitiendo el diagnóstico como anotaciones de error (máx. 10):"
  grep -E "E: |ERROR|error:|failed|Failure|cannot|No such|not found|denied|Operation not permitted" \
    lb-build.log | tail -n 6 | cut -c1-1800 | while IFS= read -r l; do
    printf '::error::%s\n' "$l"
  done || true
  tail -n 4 lb-build.log | cut -c1-1800 | while IFS= read -r l; do
    printf '::error::%s\n' "$l"
  done
  exit "$rc"
fi
tail -n 3 lb-build.log || true

echo "==> [4/4] Publicando la ISO"
mkdir -p "$ROOT/images"
ISO="$ROOT/images/ceios-0.1-tocororo-amd64.iso"
mv -f live-image-amd64.hybrid.iso "$ISO"
( cd "$ROOT/images" && sha256sum "$(basename "$ISO")" > SHA256SUMS )

echo "Listo:"
ls -lh "$ROOT/images"
