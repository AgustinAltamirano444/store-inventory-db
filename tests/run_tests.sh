#!/bin/bash
# =====================================================================
# run_tests.sh — Suite completa sobre una base DESCARTABLE, desde cero:
#
#   docker compose exec db bash /kiosco/tests/run_tests.sh
#
#   1. Crea kiosco_test y la construye con run_all.sql (escala chica).
#   2. Corre test_restricciones, test_triggers, test_funciones, test_vistas y test_seguridad.
#   3. Prueba registrar_venta() con DOS sesiones reales compitiendo por
#      la última unidad.
#   4. Borra kiosco_test. Sale con código != 0 si algo falló (apto CI).
# =====================================================================
set -u
DB=kiosco_test
T=/kiosco/tests
PSQL="psql -X -q -U $POSTGRES_USER"
fallos=0

ok()    { echo "  [OK]    $1"; }
falla() { echo "  [FALLA] $1"; fallos=$((fallos + 1)); }

echo "== Construyendo $DB =="
PGOPTIONS='-c client_min_messages=warning' $PSQL -d postgres \
    -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB" >/dev/null
if $PSQL -d $DB -v ON_ERROR_STOP=1 -v escala=0.05 -v fecha_fin=2026-11-29 -f /kiosco/run_all.sql >/tmp/build.log 2>&1; then
    ok "run_all.sql ($(grep -m1 ' ventas ' /tmp/build.log | tr -s ' ' | cut -d'|' -f2 | xargs) ventas de prueba)"
else
    falla "run_all.sql"; cat /tmp/build.log; exit 1
fi

for t in test_restricciones test_triggers test_funciones test_vistas test_seguridad; do
    echo
    echo "== $t =="
    if $PSQL -d $DB -v ON_ERROR_STOP=1 -f $T/$t.sql >/tmp/$t.log 2>&1; then
        n=$(grep -c 'NOTICE:  OK' /tmp/$t.log)
        ok "$t: $n casos"
    else
        falla "$t"
        grep -E 'NOTICE:  OK|ERROR|FALLÓ' /tmp/$t.log | sed 's/^psql:[^ ]* /    /' | tail -5
    fi
done

echo
echo "== Concurrencia: dos registrar_venta() por la última unidad =="
$PSQL -d $DB -v ON_ERROR_STOP=1 >/dev/null 2>&1 <<'SQL'
INSERT INTO productos (codigo, nombre, id_categoria, precio_costo, precio_venta)
SELECT 'CONC-1', 'Última unidad', id_categoria, 100, 200 FROM categorias LIMIT 1;
SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo = 'CONC-1'), 1,
                     'Stock para test de concurrencia', 'ajuste',
                     (SELECT id_empleado FROM empleados WHERE legajo = 'E002'));
SQL
VENTA="SELECT registrar_venta('[{\"codigo\":\"CONC-1\",\"cantidad\":1}]',
       p_id_empleado => (SELECT id_empleado FROM empleados WHERE legajo = 'E003'));"
# A: vende y retiene la transacción 2 s antes del COMMIT.
$PSQL -d $DB -c "BEGIN" -c "$VENTA" -c "SELECT pg_sleep(2)" -c "COMMIT" >/tmp/conc_a.log 2>&1 &
sleep 0.5
inicio=$(date +%s%3N)
$PSQL -d $DB -c "$VENTA" >/tmp/conc_b.log 2>&1
espera=$(( $(date +%s%3N) - inicio ))
wait
vendidas=$($PSQL -d $DB -t -A -c "SELECT count(*) FROM detalle_ventas d JOIN productos p USING (id_producto) JOIN ventas v USING (id_venta) WHERE p.codigo = 'CONC-1' AND v.estado = 'confirmada'")
stock=$($PSQL -d $DB -t -A -c "SELECT stock_actual::int FROM productos WHERE codigo = 'CONC-1'")
if grep -q 'Stock insuficiente' /tmp/conc_b.log && [ "$vendidas" = "1" ] && [ "$stock" = "0" ]; then
    ok "B esperó ${espera} ms al lock de A y luego recibió: $(grep -o 'Stock insuficiente.*' /tmp/conc_b.log)"
    ok "unidades vendidas = $vendidas, stock final = $stock"
else
    falla "concurrencia (vendidas=$vendidas, stock=$stock)"; cat /tmp/conc_a.log /tmp/conc_b.log
fi

$PSQL -d postgres -c "DROP DATABASE $DB" >/dev/null
echo
if [ $fallos -eq 0 ]; then echo "SUITE OK"; else echo "SUITE CON $fallos FALLAS"; fi
exit $fallos
