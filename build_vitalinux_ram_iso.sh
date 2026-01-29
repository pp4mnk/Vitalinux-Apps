#!/usr/bin/env bash
set -euo pipefail

# === CONFIG ===
# Mirror listado públicamente; si cambia, reemplaza URL por la actual.
# Consulta "Descargas de Imágenes ISO" oficial si dudas.
# (Ejemplo del índice del mirror: /isos/ ) 
ISO_URL_DEFAULT="https://mirror.vitalinux.educa.aragon.es/isos/vitalinux-3.4-2025.11.29-desktop-amd64.iso"

OUT_ISO="Vitalinux-3.4-RAM.iso"
WORKDIR="./_vx_ram_build"
ISO_IN="${1:-vitalinux.iso}"
ISO_URL="${2:-$ISO_URL_DEFAULT}"

need() { command -v "$1" >/dev/null 2>&1 || { echo "Falta comando: $1"; exit 1; }; }
need xorriso; need rsync; need sed; need grep; need wget

echo "==> Preparando carpeta de trabajo..."
rm -rf "$WORKDIR"
mkdir -p "$WORKDIR"/{mnt,iso,edit}

if [[ ! -f "$ISO_IN" ]]; then
  echo "==> No existe $ISO_IN, descargando ISO oficial..."
  echo "    URL: $ISO_URL"
  wget -O "$ISO_IN" "$ISO_URL"
fi

echo "==> Extrayendo ISO (esto tarda)..."
# Extrae contenido ISO a WORKDIR/iso
xorriso -osirrox on -indev "$ISO_IN" -extract / "$WORKDIR/iso" >/dev/null

echo "==> Ajustando permisos (algunas ISOs vienen con permisos restrictivos)..."
chmod -R u+rwX "$WORKDIR/iso" || true

echo "==> Buscando y parcheando parámetros de arranque (toram + nopersistence)..."

# Función: añade "toram nopersistence" en líneas que contengan boot=casper o casper
patch_file() {
  local f="$1"
  [[ -f "$f" ]] || return 0
  # Evita duplicados
  if grep -qE '\btoram\b' "$f"; then
    echo "    - Ya contiene toram: $f"
  else
    # Inserta tras "boot=casper" si existe; si no, al final de la línea linux
    sed -i -E 's/(boot=casper)([^"\n]*)/\1\2 toram nopersistence/g' "$f" || true
    sed -i -E 's/^( *linux[^"\n]*)(quiet|splash|--)/\1 toram nopersistence \2/g' "$f" || true
    sed -i -E 's/^( *linux[^"\n]*)(\s*)$/\1 toram nopersistence\2/g' "$f" || true
    echo "    - Parchado: $f"
  fi
  # Asegura que nopersistence esté si toram está
  if grep -qE '\btoram\b' "$f" && ! grep -qE '\bnopersistence\b' "$f"; then
    sed -i -E 's/\btoram\b/toram nopersistence/g' "$f"
  fi
}

# Parcha configs típicas (GRUB + ISOLINUX/SYSLINUX)
# GRUB (UEFI/Legacy)
for cfg in \
  "$WORKDIR/iso/boot/grub/grub.cfg" \
  "$WORKDIR/iso/boot/grub/loopback.cfg" \
  "$WORKDIR/iso/EFI/BOOT/grub.cfg" \
  "$WORKDIR/iso/boot/grub/x86_64-efi/grub.cfg"
do
  patch_file "$cfg"
done

# ISOLINUX/SYSLINUX (Legacy)
for cfg in \
  "$WORKDIR/iso/isolinux/txt.cfg" \
  "$WORKDIR/iso/isolinux/isolinux.cfg" \
  "$WORKDIR/iso/syslinux/txt.cfg" \
  "$WORKDIR/iso/syslinux/syslinux.cfg"
do
  patch_file "$cfg"
done

# Parcha cualquier otro archivo que mencione boot=casper (por si la ISO cambia estructura)
echo "==> Parchando ocurrencias adicionales de boot=casper..."
while IFS= read -r -d '' f; do
  patch_file "$f"
done < <(grep -RIlZ "boot=casper" "$WORKDIR/iso" || true)

echo "==> Reconstruyendo ISO híbrida (UEFI + BIOS)..."
# Intenta reconstruir manteniendo arranque híbrido (El Torito + EFI)
# Detecta imagenes típicas de arranque en ISO
BIOS_IMG=""
EFI_IMG=""

# BIOS El Torito (isolinux)
if [[ -f "$WORKDIR/iso/isolinux/isolinux.bin" ]]; then
  BIOS_IMG="isolinux/isolinux.bin"
fi
if [[ -f "$WORKDIR/iso/isolinux/boot.cat" ]]; then
  : # se creará de nuevo
fi

# EFI image (muchas ISOs usan EFI/BOOT/BOOTx64.EFI + imagen efiboot.img o similar)
# Buscamos una imagen efiboot:
if [[ -f "$WORKDIR/iso/boot/grub/efi.img" ]]; then
  EFI_IMG="boot/grub/efi.img"
elif [[ -f "$WORKDIR/iso/efi.img" ]]; then
  EFI_IMG="efi.img"
elif [[ -f "$WORKDIR/iso/boot/efi.img" ]]; then
  EFI_IMG="boot/efi.img"
fi

# Construcción con xorriso:
# Si hay isolinux.bin, usamos -b ...; si no, creamos ISO sin ese arranque (raro en Vitalinux, pero por si acaso)
if [[ -n "$BIOS_IMG" ]]; then
  if [[ -n "$EFI_IMG" ]]; then
    xorriso -as mkisofs \
      -r -V "VITALINUX_RAM" \
      -o "$OUT_ISO" \
      -b "$BIOS_IMG" \
      -c isolinux/boot.cat \
      -no-emul-boot -boot-load-size 4 -boot-info-table \
      -eltorito-alt-boot \
      -e "$EFI_IMG" -no-emul-boot \
      -isohybrid-gpt-basdat \
      "$WORKDIR/iso" >/dev/null
  else
    xorriso -as mkisofs \
      -r -V "VITALINUX_RAM" \
      -o "$OUT_ISO" \
      -b "$BIOS_IMG" \
      -c isolinux/boot.cat \
      -no-emul-boot -boot-load-size 4 -boot-info-table \
      "$WORKDIR/iso" >/dev/null
  fi
else
  # fallback
  xorriso -as mkisofs -r -V "VITALINUX_RAM" -o "$OUT_ISO" "$WORKDIR/iso" >/dev/null
fi

echo
echo "✅ LISTO: $OUT_ISO"
echo
echo "Sugerencia: pruébala en USB con Ventoy o con Etcher."
echo "En el arranque debería cargar en RAM por defecto (toram + nopersistence)."
