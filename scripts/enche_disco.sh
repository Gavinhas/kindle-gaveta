#!/bin/sh
# Enche o disco com arquivos de 100MB, deixando RESERVA_MB livres.
DIR=/mnt/us/fill_disk
LOG=/mnt/us/filler_log.txt
RESERVA_MB=100
CHUNK_MB=100

mkdir -p "$DIR"
exec >"$LOG" 2>&1
echo "=== enche_disco $(date) ==="

livre_mb() {
  # coluna "Available" = terceira de tras pra frente (evita problema de quebra de linha do df)
  df -k /mnt/us | awk 'END{print int($(NF-2)/1024)}'
}

n=0
while :; do
  livre=$(livre_mb)
  falta=$((livre - RESERVA_MB))
  echo "livre=${livre}MB falta_encher=${falta}MB"
  [ "$falta" -le 0 ] && break
  [ "$falta" -gt "$CHUNK_MB" ] && tam=$CHUNK_MB || tam=$falta
  n=$((n + 1))
  f="$DIR/kfill_$(printf '%04d' $n).bin"
  while [ -e "$f" ]; do n=$((n + 1)); f="$DIR/kfill_$(printf '%04d' $n).bin"; done
  dd if=/dev/zero of="$f" bs=1048576 count="$tam" 2>&1 || { rm -f "$f"; break; }
  sync
done
echo "pronto. livre=$(livre_mb)MB"
