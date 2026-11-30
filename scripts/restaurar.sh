#!/bin/bash
# =====================================================================
# restaurar.sh — Restaura un backup (corre DENTRO del contenedor).
#
#   docker compose exec db bash /kiosco/scripts/restaurar.sh <archivo.dump> [base_destino]
#
# Por defecto restaura en una base NUEVA (kiosco_restore): nunca pisa la
# base en uso sin pedirlo. Restaurar "al costado" es además la forma de
# recuperar datos puntuales (una tabla, un producto borrado) sin perder
# lo que se cargó después del backup.
#
# Para REEMPLAZAR la base original (desastre real):
#   docker compose exec -e CONFIRMAR=si db bash /kiosco/scripts/restaurar.sh <archivo> kiosco
# =====================================================================
set -euo pipefail
ARCHIVO=${1:?Uso: restaurar.sh <archivo.dump> [base_destino]}
DESTINO=${2:-kiosco_restore}
[[ "$ARCHIVO" = /* ]] || ARCHIVO="/backups/$ARCHIVO"
P="psql -X -q -v ON_ERROR_STOP=1 -U $POSTGRES_USER"
ORIGEN=$(pg_restore --list "$ARCHIVO" | sed -n 's/^;[[:space:]]*dbname: //p')

inicio=$(date +%s%3N)
if [ "$DESTINO" = "$ORIGEN" ]; then
    # --- Reemplazo de la base original -------------------------------
    if [ "${CONFIRMAR:-}" != "si" ]; then
        echo "Esto BORRA la base '$DESTINO' y la reemplaza por el backup."
        echo "Para confirmar: docker compose exec -e CONFIRMAR=si db bash /kiosco/scripts/restaurar.sh $ARCHIVO $DESTINO"
        exit 1
    fi
    # Cortar las sesiones abiertas: no se puede borrar una base en uso.
    $P -d postgres -c "SELECT pg_terminate_backend(pid) FROM pg_stat_activity
                       WHERE datname = '$DESTINO' AND pid <> pg_backend_pid()" >/dev/null
    # --create --clean: borra y recrea la base CON su configuración
    # (ALTER DATABASE ... SET) y sus permisos de CONNECT.
    pg_restore -U "$POSTGRES_USER" --create --clean --if-exists --exit-on-error -d postgres "$ARCHIVO"
else
    # --- Restauración "al costado", en otra base ---------------------
    PGOPTIONS='-c client_min_messages=warning' $P -d postgres \
        -c "DROP DATABASE IF EXISTS $DESTINO" -c "CREATE DATABASE $DESTINO"
    # -j 4: carga de datos y creación de índices en 4 procesos en paralelo
    # (solo con formato custom o directory).
    pg_restore -U "$POSTGRES_USER" --exit-on-error -j 4 -d "$DESTINO" "$ARCHIVO"

    # TRAMPA: sin --create, pg_restore NO aplica la configuración de la
    # base (ALTER DATABASE ... SET search_path, timezone, random_page_cost)
    # ni los GRANT ... ON DATABASE: van atados al nombre original. Sin el
    # search_path, cualquier consulta sin "kiosco." falla en la base nueva.
    # Se extraen del propio backup y se aplican con el nombre nuevo.
    pg_restore --create --file=- "$ARCHIVO" \
      | grep -E "^(ALTER DATABASE|GRANT .* ON DATABASE|REVOKE .* ON DATABASE) " \
      | grep -v " OWNER TO " \
      | sed -E "s/ DATABASE \"?${ORIGEN}\"? / DATABASE ${DESTINO} /" \
      | $P -d postgres
fi
fin=$(date +%s%3N)

echo "Restaurado '$(basename "$ARCHIVO")' en la base '$DESTINO' en $(( fin - inicio )) ms"
$P -d "$DESTINO" -t -A -c "
    SELECT '  ventas: ' || (SELECT count(*) FROM kiosco.ventas)
        || ' · líneas: ' || (SELECT count(*) FROM kiosco.detalle_ventas)
        || ' · movimientos: ' || (SELECT count(*) FROM kiosco.movimientos_stock)
        || ' · search_path: ' || current_setting('search_path')"
