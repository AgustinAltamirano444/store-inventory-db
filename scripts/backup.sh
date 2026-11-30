#!/bin/bash
# =====================================================================
# backup.sh — Backup lógico con pg_dump (corre DENTRO del contenedor).
#
#   docker compose exec db bash /kiosco/scripts/backup.sh [base] [retencion]
#
# Genera en /backups (= carpeta backups/ del proyecto):
#   <base>_AAAAMMDD_HHMMSS.dump   pg_dump formato CUSTOM: comprimido, permite
#                                restaurar en paralelo (-j) y restaurar solo
#                                algunas tablas (-t / -L).
#   globals_AAAAMMDD_HHMMSS.sql  pg_dumpall --globals-only: ROLES y sus
#                                membresías. pg_dump NO los incluye (son del
#                                clúster, no de la base) y sin ellos los GRANT
#                                y las políticas de RLS no tienen a quién
#                                apuntar al restaurar en un servidor nuevo.
# Conserva los últimos <retencion> backups (por defecto 7) y borra los más viejos.
# =====================================================================
set -euo pipefail
BASE=${1:-kiosco}
RETENCION=${2:-7}
DESTINO=/backups
TS=$(date +%Y%m%d_%H%M%S)
DUMP="$DESTINO/${BASE}_${TS}.dump"
GLOBALS="$DESTINO/globals_${TS}.sql"

inicio=$(date +%s%3N)
# --compress=zstd: más rápido y compacto que el gzip por defecto (PG 16+).
pg_dump -U "$POSTGRES_USER" -d "$BASE" --format=custom --compress=zstd --file="$DUMP"
pg_dumpall -U "$POSTGRES_USER" --globals-only --file="$GLOBALS"
fin=$(date +%s%3N)

# Un backup que no se puede leer no sirve: se verifica que el archivo
# tenga un índice (TOC) válido. La verificación COMPLETA (restaurar y
# comparar) está en verificar_backup.sh.
entradas=$(pg_restore --list "$DUMP" | grep -vc '^;')

echo "Backup de '$BASE' en $(( fin - inicio )) ms"
echo "  $(basename "$DUMP")     $(du -h "$DUMP" | cut -f1)   ($entradas objetos)"
echo "  $(basename "$GLOBALS")  $(du -h "$GLOBALS" | cut -f1)"

# Retención: conservar los últimos N de esta base (y sus globals).
ls -1t "$DESTINO/${BASE}_"*.dump 2>/dev/null | tail -n +$((RETENCION + 1)) | while read -r viejo; do
    ts_viejo=$(basename "$viejo" .dump | sed "s/^${BASE}_//")
    rm -f "$viejo" "$DESTINO/globals_${ts_viejo}.sql"
    echo "  retención: borrado $(basename "$viejo")"
done
