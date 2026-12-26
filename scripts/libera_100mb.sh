#!/bin/sh
# Apaga 1 arquivo de preenchimento (libera ate ~100MB).
DIR=/mnt/us/fill_disk
LOG=/mnt/us/filler_log.txt
exec >"$LOG" 2>&1
echo "=== libera_100mb $(date) ==="
f=$(ls "$DIR"/kfill_*.bin 2>/dev/null | tail -n 1)
if [ -n "$f" ]; then
  rm -f "$f" && echo "apagado: $f"
else
  echo "nenhum arquivo para apagar"
fi
sync
echo "livre=$(df -k /mnt/us | awk 'END{print int($(NF-2)/1024)}')MB"
