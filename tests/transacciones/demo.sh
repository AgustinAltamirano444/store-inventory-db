#!/bin/bash
# =====================================================================
# demo.sh — Transacciones y concurrencia, reproducibles con un comando:
#
#   docker compose exec db bash /kiosco/tests/transacciones/demo.sh
#
# Crea la base descartable kiosco_demo, corre la venta completa
# (COMMIT/ROLLBACK) y 4 escenarios donde DOS sesiones reales intentan
# vender a la vez la ÚLTIMA unidad de un producto. Al final borra kiosco_demo.
# =====================================================================
set -u
DIR=/kiosco/tests/transacciones
DB=kiosco_demo
PSQL="psql -X -q -t -A -U $POSTGRES_USER"

PGOPTIONS='-c client_min_messages=warning' $PSQL -d postgres \
    -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB" >/dev/null
$PSQL -v ON_ERROR_STOP=1 -d $DB -f $DIR/00_setup.sql || exit 1

echo "############ Parte 1: una venta = una transacción ############"
psql -X -q -U "$POSTGRES_USER" -d $DB -f $DIR/01_venta_completa.sql 2>&1 \
    | sed -e 's/^psql:[^E]*ERROR:/   ERROR:/' -e 's/^DETAIL:/   DETAIL:/'

estado() {   # $1 = código de producto
    $PSQL -d $DB -F ' | ' -c "
        SELECT 'stock_actual = ' || p.stock_actual::int,
               'unidades vendidas = ' || (SELECT count(*) FROM detalle_ventas d WHERE d.id_producto = p.id_producto),
               'stock según movimientos = ' || (SELECT sum(cantidad)::int FROM movimientos_stock m WHERE m.id_producto = p.id_producto),
               CASE WHEN p.stock_actual = (SELECT sum(cantidad) FROM movimientos_stock m WHERE m.id_producto = p.id_producto)
                    THEN 'CONSISTENTE' ELSE '*** INCONSISTENTE ***' END
        FROM productos p WHERE codigo = '$1'"
}

escenario() {   # $1 = archivo, $2 = código, $3 = título
    echo
    echo "=== $3 ==="
    echo "    stock inicial = 1. A arranca; B arranca 0,5 s después."
    $PSQL -d $DB -v sesion=A -f $DIR/$1 >/tmp/a.log 2>&1 &
    sleep 0.5
    $PSQL -d $DB -v sesion=B -f $DIR/$1 >/tmp/b.log 2>&1
    rc_b=$?
    wait
    if [ $rc_b -ne 0 ] && grep -q "could not serialize" /tmp/b.log; then
        echo "$(date +%M:%S.%3N) [B] ERROR 40001: $(grep -m1 -o 'could not serialize.*' /tmp/b.log) -> la aplicación reintenta" >> /tmp/b.log
        sleep 0.1
        $PSQL -d $DB -v sesion=B-reintento -f $DIR/$1 >>/tmp/b.log 2>&1
    fi
    # Líneas de ambas sesiones en orden cronológico (empiezan con MM:SS.mmm).
    grep -h '^[0-9][0-9]:[0-9]' /tmp/a.log /tmp/b.log | sort | sed 's/^/    /'
    grep -h 'ERROR' /tmp/a.log /tmp/b.log | grep -v -e '^[0-9]' -e 'could not serialize' | sed 's/^psql:[^E]*/    /'
    echo "    Resultado: $(estado $2)"
}

echo
echo "############ Parte 2: dos ventas compiten por la última unidad ############"
escenario c1_ingenuo.sql         DEMO-C1 "1. Ingenuo: leer y escribir un valor absoluto (READ COMMITTED)"
escenario c2_for_update.sql      DEMO-C2 "2. SELECT ... FOR UPDATE (bloqueo pesimista)"
escenario c3_update_atomico.sql  DEMO-C3 "3. UPDATE condicional atómico"
escenario c4_repeatable_read.sql DEMO-C4 "4. Código ingenuo en REPEATABLE READ + reintento"

$PSQL -d postgres -c "DROP DATABASE $DB" >/dev/null
echo
echo "kiosco_demo eliminada. La base 'kiosco' no se modificó."
