-- =====================================================================
-- costo_escritura.sql — El precio de los índices.
--
-- Cada índice se actualiza en CADA INSERT de su tabla. Se mide insertar
-- 50.000 ventas y 50.000 movimientos SIN triggers (session_replication_role
-- = replica), para aislar el costo de mantener los índices. Todo termina
-- en ROLLBACK: no deja datos. benchmark.sh lo corre 3 veces y guarda el mejor.
-- =====================================================================
\set ON_ERROR_STOP on
BEGIN;
SET LOCAL session_replication_role = replica;
DO $$
DECLARE t0 TIMESTAMPTZ := clock_timestamp();
BEGIN
    INSERT INTO kiosco.ventas (fecha_hora, id_cliente, id_empleado)
    SELECT now() - make_interval(secs => g), CASE WHEN g % 3 = 0 THEN 1 + g % 50 END, 3 + g % 4
    FROM generate_series(1, 50000) AS g;

    INSERT INTO kiosco.movimientos_stock (id_producto, fecha_hora, tipo, cantidad, id_empleado, motivo)
    SELECT 1 + g % 200, now() - make_interval(secs => g), 'ajuste', 1, 2, 'benchmark'
    FROM generate_series(1, 50000) AS g;

    PERFORM set_config('bench.escritura_ms',
                       round(extract(EPOCH FROM clock_timestamp() - t0) * 1000, 2)::TEXT, TRUE);
END $$;
SELECT current_setting('bench.escritura_ms') AS escritura_ms \gset
ROLLBACK;

INSERT INTO bench.resultados (fase, orden, ms, buffers, plan)
VALUES (current_setting('bench.fase'), 99, :escritura_ms, NULL,
        (SELECT count(*) || ' índices en ventas + movimientos_stock'
         FROM pg_indexes WHERE schemaname = 'kiosco' AND tablename IN ('ventas', 'movimientos_stock')))
ON CONFLICT (fase, orden) DO UPDATE
    SET ms = LEAST(bench.resultados.ms, EXCLUDED.ms), plan = EXCLUDED.plan;
