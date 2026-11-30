#!/bin/bash
# =====================================================================
# verificar_backup.sh — "Un backup que nunca se restauró no es un backup."
#
#   docker compose exec db bash /kiosco/scripts/verificar_backup.sh
#
#   1. Hace un backup de "kiosco".
#   2. Lo restaura en una base nueva (kiosco_verif).
#   3. Compara ORIGINAL vs RESTAURADA: contenido de cada tabla (cantidad
#      de filas + md5 de todas las filas), vistas materializadas,
#      secuencias, objetos (funciones, triggers, políticas RLS, índices),
#      permisos y configuración de la base.
#   4. Corre los tests de triggers y de seguridad SOBRE LA RESTAURADA:
#      no alcanza con que estén los datos, tiene que FUNCIONAR.
#   5. Borra kiosco_verif. Sale con código != 0 si algo difiere.
# =====================================================================
set -uo pipefail
ORIGEN=kiosco
VERIF=kiosco_verif
P="psql -X -q -t -A -U $POSTGRES_USER"
fallos=0

echo "== 1. Backup =="
bash /kiosco/scripts/backup.sh "$ORIGEN" || exit 1
DUMP=$(ls -1t /backups/${ORIGEN}_*.dump | head -1)

echo
echo "== 2. Restauración en '$VERIF' =="
bash /kiosco/scripts/restaurar.sh "$DUMP" "$VERIF" || exit 1

# Cada "huella" es una consulta que se corre en las dos bases; las salidas
# tienen que ser IDÉNTICAS.
huella_tablas() {   # una consulta por tabla, generada con \gexec
    $P -d "$1" <<'SQL'
SELECT format('SELECT %L, count(*), md5(COALESCE(string_agg(t::TEXT, ''|'' ORDER BY t::TEXT), '''')) FROM kiosco.%I t',
              tablename, tablename)
FROM pg_tables WHERE schemaname = 'kiosco' ORDER BY tablename
\gexec
SELECT format('SELECT %L, count(*), md5(COALESCE(string_agg(t::TEXT, ''|'' ORDER BY t::TEXT), '''')) FROM kiosco.%I t',
              matviewname, matviewname)
FROM pg_matviews WHERE schemaname = 'kiosco' ORDER BY matviewname
\gexec
SQL
}
huella_secuencias() {
    $P -d "$1" -c "SELECT sequencename, last_value FROM pg_sequences WHERE schemaname = 'kiosco' ORDER BY 1"
}
huella_objetos() {
    $P -d "$1" -c "
    SELECT 'funciones/procedures', count(*) FROM pg_proc p JOIN pg_namespace n ON n.oid = p.pronamespace WHERE n.nspname = 'kiosco'
    UNION ALL SELECT 'triggers', count(*) FROM pg_trigger t JOIN pg_class c ON c.oid = t.tgrelid
              JOIN pg_namespace n ON n.oid = c.relnamespace WHERE n.nspname = 'kiosco' AND NOT t.tgisinternal
    UNION ALL SELECT 'políticas RLS', count(*) FROM pg_policies WHERE schemaname = 'kiosco'
    UNION ALL SELECT 'tablas con RLS', count(*) FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = 'kiosco' AND c.relrowsecurity
    UNION ALL SELECT 'índices', count(*) FROM pg_indexes WHERE schemaname = 'kiosco'
    UNION ALL SELECT 'vistas', count(*) FROM pg_views WHERE schemaname = 'kiosco'
    UNION ALL SELECT 'restricciones', count(*) FROM pg_constraint c JOIN pg_namespace n ON n.oid = c.connamespace
              WHERE n.nspname = 'kiosco'"
}
huella_permisos() {
    $P -d "$1" -c "
    SELECT table_name, grantee, privilege_type FROM information_schema.role_table_grants
    WHERE table_schema = 'kiosco' AND grantee LIKE 'kiosco\_%' ORDER BY 1, 2, 3"
    $P -d "$1" -c "
    SELECT table_name, column_name, grantee, privilege_type FROM information_schema.column_privileges
    WHERE table_schema = 'kiosco' AND grantee LIKE 'kiosco\_%' ORDER BY 1, 2, 3, 4"
    $P -d "$1" -c "
    SELECT routine_name, grantee FROM information_schema.role_routine_grants
    WHERE routine_schema = 'kiosco' AND grantee LIKE 'kiosco\_%' ORDER BY 1, 2"
}
huella_config() {
    $P -d "$1" -c "
    SELECT unnest(setconfig) FROM pg_db_role_setting
    WHERE setdatabase = (SELECT oid FROM pg_database WHERE datname = current_database()) AND setrole = 0
    ORDER BY 1"
    $P -d "$1" -c "SELECT datacl FROM pg_database WHERE datname = current_database()"
}

echo
echo "== 3. Comparación original vs restaurada =="
for h in tablas secuencias objetos permisos config; do
    huella_$h "$ORIGEN" > /tmp/h_orig.txt 2>&1
    huella_$h "$VERIF"  > /tmp/h_verif.txt 2>&1
    lineas=$(wc -l < /tmp/h_orig.txt)
    if diff -q /tmp/h_orig.txt /tmp/h_verif.txt >/dev/null; then
        printf "  [IDÉNTICO]  %-11s (%s líneas comparadas)\n" "$h" "$lineas"
    else
        printf "  [DIFIERE]   %s\n" "$h"; diff /tmp/h_orig.txt /tmp/h_verif.txt | head -10
        fallos=$((fallos + 1))
    fi
done
echo "  Detalle de tablas (filas):"
huella_tablas "$VERIF" | awk -F'|' '{ printf "    %-22s %8s\n", $1, $2 }'

echo
echo "== 4. ¿Funciona la base restaurada? =="
for t in test_triggers test_seguridad; do
    if $P -d "$VERIF" -v ON_ERROR_STOP=1 -f /kiosco/tests/$t.sql >/tmp/$t.log 2>&1; then
        echo "  [OK]  $t sobre $VERIF: $(grep -c 'NOTICE:  OK' /tmp/$t.log) casos"
    else
        echo "  [FALLA] $t"; grep -E 'ERROR|FALLÓ' /tmp/$t.log | head -3
        fallos=$((fallos + 1))
    fi
done

$P -d postgres -c "DROP DATABASE $VERIF"
echo
if [ $fallos -eq 0 ]; then
    echo "BACKUP VERIFICADO: $(basename "$DUMP") restaura una base idéntica y funcional."
else
    echo "BACKUP CON $fallos DIFERENCIAS"
fi
exit $fallos
