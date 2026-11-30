-- =====================================================================
-- 99_fin_carga.sql — Reactiva triggers, actualiza estadísticas y VERIFICA.
-- Si algo no cierra, la excepción aborta la transacción de run_all.sql
-- y no queda nada cargado.
-- =====================================================================

DO $$
DECLARE t RECORD;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'kiosco' LOOP
        EXECUTE format('ALTER TABLE kiosco.%I ENABLE TRIGGER USER', t.tablename);
    END LOOP;
END $$;

-- Después de una carga masiva las estadísticas del planificador están vacías:
-- sin ANALYZE, EXPLAIN (etapa 9) estimaría filas con valores por defecto.
ANALYZE kiosco.productos, kiosco.clientes, kiosco.ventas, kiosco.detalle_ventas,
        kiosco.pagos, kiosco.compras, kiosco.detalle_compras, kiosco.movimientos_stock;

-- Las vistas materializadas se crearon vacías (antes de los datos).
-- Sin CONCURRENTLY: estamos dentro de la transacción de run_all y nadie
-- las está leyendo. El orden importa: la mensual sale de la diaria.
REFRESH MATERIALIZED VIEW kiosco.mv_ventas_diarias;
REFRESH MATERIALIZED VIEW kiosco.mv_ventas_mensuales;
REFRESH MATERIALIZED VIEW kiosco.mv_ranking_productos;
INSERT INTO kiosco.refrescos_reportes (vista, refrescada_en, duracion_ms)
SELECT unnest(ARRAY['mv_ventas_diarias', 'mv_ventas_mensuales', 'mv_ranking_productos']), now(), 0;
ANALYZE kiosco.mv_ventas_diarias, kiosco.mv_ventas_mensuales, kiosco.mv_ranking_productos;

DO $$
DECLARE n BIGINT;
BEGIN
    -- 1. stock_actual = suma de movimientos (la conciliación de docs/01 §2.2).
    SELECT count(*) INTO n
    FROM kiosco.productos p
    LEFT JOIN (SELECT id_producto, sum(cantidad) AS s FROM kiosco.movimientos_stock GROUP BY 1) m
           USING (id_producto)
    WHERE p.stock_actual <> COALESCE(m.s, 0);
    IF n > 0 THEN RAISE EXCEPTION 'Verificación: % productos con stock distinto a sus movimientos', n; END IF;

    -- 2. El stock nunca fue negativo en NINGÚN momento del historial (kardex).
    SELECT count(*) INTO n
    FROM (SELECT sum(cantidad) OVER (PARTITION BY id_producto
                                     ORDER BY fecha_hora, id_movimiento) AS saldo
          FROM kiosco.movimientos_stock) k
    WHERE saldo < 0;
    IF n > 0 THEN RAISE EXCEPTION 'Verificación: % movimientos dejan stock negativo', n; END IF;

    -- 3. Cada venta tiene al menos una línea y sus pagos suman exactamente el total.
    SELECT count(*) INTO n
    FROM kiosco.ventas v
    LEFT JOIN (SELECT id_venta, sum(round(cantidad * precio_unitario, 2) - descuento) AS total
               FROM kiosco.detalle_ventas GROUP BY 1) d USING (id_venta)
    LEFT JOIN (SELECT id_venta, sum(monto) AS pagado FROM kiosco.pagos GROUP BY 1) p USING (id_venta)
    WHERE d.total IS NULL OR p.pagado IS DISTINCT FROM d.total;
    IF n > 0 THEN RAISE EXCEPTION 'Verificación: % ventas sin detalle o con pagos que no cierran', n; END IF;

END $$;
\echo '>> Verificaciones OK: stock conciliado, kardex sin negativos, pagos = totales.'

\echo '>> Resumen de la carga'
SELECT 'productos' AS tabla, count(*) AS filas FROM kiosco.productos
UNION ALL SELECT 'clientes',          count(*) FROM kiosco.clientes
UNION ALL SELECT 'ventas',            count(*) FROM kiosco.ventas
UNION ALL SELECT 'detalle_ventas',    count(*) FROM kiosco.detalle_ventas
UNION ALL SELECT 'pagos',             count(*) FROM kiosco.pagos
UNION ALL SELECT 'compras',           count(*) FROM kiosco.compras
UNION ALL SELECT 'detalle_compras',   count(*) FROM kiosco.detalle_compras
UNION ALL SELECT 'movimientos_stock', count(*) FROM kiosco.movimientos_stock;
