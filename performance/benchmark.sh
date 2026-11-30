#!/bin/bash
# =====================================================================
# benchmark.sh — EXPLAIN ANALYZE antes y después, reproducible:
#
#   docker compose exec db bash /kiosco/performance/benchmark.sh        (escala 5)
#   docker compose exec db bash /kiosco/performance/benchmark.sh 10     (escala 10)
#
# Construye kiosco_perf (base aparte: no toca "kiosco") y mide en 3 fases:
#   antes   : solo PK, UNIQUE e índices de FK · random_page_cost = 4 (default)
#   indices : + performance/indices.sql       · random_page_cost = 4
#   final   : + consultas reescritas          · random_page_cost = 1.1 (SSD)
# La base queda creada para explorar; se borra con DROP DATABASE kiosco_perf.
# =====================================================================
set -eu
ESCALA=${1:-5}
DB=kiosco_perf
DIR=/kiosco/performance
P="psql -X -q -v ON_ERROR_STOP=1 -U $POSTGRES_USER"

echo "== Construyendo $DB (escala $ESCALA) =="
PGOPTIONS='-c client_min_messages=warning' $P -d postgres \
    -c "DROP DATABASE IF EXISTS $DB" -c "CREATE DATABASE $DB" >/dev/null
$P -d $DB -v escala=$ESCALA -v fecha_fin=2026-11-29 -f /kiosco/run_all.sql >/dev/null
$P -d $DB -t -A -c "SELECT '   ' || (SELECT count(*) FROM kiosco.ventas) || ' ventas, '
                     || (SELECT count(*) FROM kiosco.detalle_ventas) || ' líneas, '
                     || (SELECT count(*) FROM kiosco.movimientos_stock) || ' movimientos'"

$P -d $DB -f $DIR/consultas.sql 2>/dev/null
$P -d $DB -c "TRUNCATE bench.resultados"

vacuum() { $P -d $DB -c "VACUUM ANALYZE kiosco.ventas" -c "VACUUM ANALYZE kiosco.detalle_ventas" \
                     -c "VACUUM ANALYZE kiosco.movimientos_stock"; }
fase() {   # $1 = nombre, $2 = random_page_cost
    echo "== Fase $1 (random_page_cost = $2) =="
    PGOPTIONS="-c bench.fase=$1 -c random_page_cost=$2" $P -d $DB -f $DIR/medir.sql
    # Cada prueba de escritura termina en ROLLBACK y deja 100.000 filas
    # MUERTAS en la tabla y en los índices. Sin VACUUM entre corridas, cada
    # una escribe sobre estructuras más hinchadas y sale más lenta.
    for i in 1 2 3; do
        $P -d $DB -c "VACUUM kiosco.ventas" -c "VACUUM kiosco.movimientos_stock"
        PGOPTIONS="-c bench.fase=$1" $P -d $DB -f $DIR/costo_escritura.sql
    done
}
tamanos() {
    $P -d $DB -P footer=off -c "
    SELECT indexrelname AS indice, relname AS tabla,
           pg_size_pretty(pg_relation_size(indexrelid)) AS tamano
    FROM pg_stat_user_indexes
    WHERE schemaname = 'kiosco' AND relname IN ('ventas', 'movimientos_stock')
    ORDER BY relname, pg_relation_size(indexrelid) DESC;"
}

$P -d $DB -f $DIR/quitar_indices.sql
vacuum
tamanos >/tmp/tamanos_antes.txt
fase antes 4

$P -d $DB -f $DIR/indices.sql
vacuum      # VACUUM actualiza el mapa de visibilidad: sin él no hay Index Only Scan
tamanos >/tmp/tamanos_despues.txt   # recién creados, antes de las pruebas de escritura
fase indices 4
fase final 1.1

echo
echo "== Resultados (ms: mejor de 7 ejecuciones; páginas de 8 kB) =="
$P -d $DB -P footer=off -c "
SELECT c.orden                                   AS \"#\",
       c.nombre                                  AS consulta,
       a.ms                                      AS antes_ms,
       i.ms                                      AS indices_ms,
       f.ms                                      AS final_ms,
       CASE WHEN c.orden = 99 THEN round(f.ms / a.ms, 2) || 'x más lento'
            ELSE round(a.ms / NULLIF(f.ms, 0), 1) || 'x' END AS mejora,
       a.buffers                                 AS paginas_antes,
       f.buffers                                 AS paginas_final
FROM bench.consultas c
JOIN bench.resultados a ON a.orden = c.orden AND a.fase = 'antes'
JOIN bench.resultados i ON i.orden = c.orden AND i.fase = 'indices'
JOIN bench.resultados f ON f.orden = c.orden AND f.fase = 'final'
ORDER BY c.orden;"

echo "== Planes: antes -> final =="
$P -d $DB -P footer=off -c "
SELECT c.orden AS \"#\", a.plan AS antes, f.plan AS final
FROM bench.consultas c
JOIN bench.resultados a ON a.orden = c.orden AND a.fase = 'antes'
JOIN bench.resultados f ON f.orden = c.orden AND f.fase = 'final'
WHERE c.orden < 99 ORDER BY c.orden;"

echo "== Índices de ventas y movimientos_stock: antes =="
cat /tmp/tamanos_antes.txt
echo "== Índices de ventas y movimientos_stock: después =="
cat /tmp/tamanos_despues.txt
