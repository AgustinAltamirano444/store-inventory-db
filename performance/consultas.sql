-- =====================================================================
-- consultas.sql — Las consultas que se miden. Salen de los reportes y de
-- las pantallas que más se usan. Viven en el esquema "bench", separado
-- del modelo, junto con los resultados de cada medición.
-- =====================================================================
CREATE SCHEMA IF NOT EXISTS bench;
DROP TABLE IF EXISTS bench.consultas;
CREATE TABLE bench.consultas (
    orden      INT PRIMARY KEY,
    nombre     TEXT NOT NULL,
    contexto   TEXT NOT NULL,
    sql        TEXT NOT NULL,          -- versión original (fases "antes" e "indices")
    sql_final  TEXT                    -- versión reescrita (fase "final"); NULL = la misma
);

-- Copia de _resumen_diario ANTES de la etapa 9 (agregaba todo el detalle
-- en una subconsulta y después filtraba), para medir la reescritura.
CREATE OR REPLACE FUNCTION bench._resumen_diario_original(p_desde TIMESTAMPTZ, p_hasta TIMESTAMPTZ)
RETURNS TABLE (dia DATE, tickets BIGINT, facturacion NUMERIC)
LANGUAGE sql STABLE AS $$
    SELECT v.fecha_hora::DATE,
           count(*) FILTER (WHERE v.estado = 'confirmada'),
           COALESCE(sum(t.total) FILTER (WHERE v.estado = 'confirmada'), 0)
    FROM kiosco.ventas v
    JOIN (SELECT d.id_venta, sum(round(d.cantidad * d.precio_unitario, 2) - d.descuento) AS total
          FROM kiosco.detalle_ventas d
          GROUP BY d.id_venta) t USING (id_venta)
    WHERE v.fecha_hora >= p_desde AND v.fecha_hora < p_hasta
    GROUP BY v.fecha_hora::DATE
$$;
CREATE TABLE IF NOT EXISTS bench.resultados (
    fase      TEXT,
    orden     INT,
    ms        NUMERIC,      -- mejor de N ejecuciones (Execution Time de EXPLAIN ANALYZE)
    buffers   BIGINT,       -- páginas de 8 kB leídas (de caché o de disco)
    plan      TEXT,         -- resumen: cómo se accedió a cada tabla
    PRIMARY KEY (fase, orden)
);

INSERT INTO bench.consultas VALUES
(1, 'Tablero: ventas de los últimos 7 días',
    'Parte "en vivo" de v_ventas_diarias; se ejecuta en cada apertura del tablero',
 $q$SELECT * FROM bench._resumen_diario_original(current_date - 7, 'infinity')$q$,
 $q$SELECT dia, tickets, facturacion FROM kiosco._resumen_diario(current_date - 7, 'infinity')$q$),

(2, 'Top 10 productos de los últimos 30 días',
    'Ranking en vivo (reports/03)',
 $q$SELECT l.id_producto, sum(l.importe) AS facturacion
    FROM kiosco.v_lineas_venta l
    WHERE l.estado = 'confirmada' AND l.fecha_hora >= current_date - 30
    GROUP BY l.id_producto ORDER BY facturacion DESC LIMIT 10$q$, NULL),

(3, 'Ventas del mes de un vendedor',
    'El encargado revisa la caja de un vendedor',
 $q$SELECT count(DISTINCT l.id_venta) AS tickets, sum(l.importe) AS facturacion
    FROM kiosco.v_lineas_venta l
    WHERE l.id_empleado = (SELECT id_empleado FROM kiosco.empleados WHERE legajo = 'E003')
      AND l.estado = 'confirmada'
      AND l.fecha_hora >= date_trunc('month', current_date - 1)$q$, NULL),

(4, 'Últimas 20 compras de un cliente',
    'Pantalla de cliente en la caja',
 $q$SELECT id_venta, fecha_hora, estado
    FROM kiosco.ventas
    WHERE id_cliente = 7
    ORDER BY fecha_hora DESC LIMIT 20$q$, NULL),

(5, 'Kardex de un producto (últimos 50 movimientos con saldo)',
    'Auditar el stock de un producto',
 $q$SELECT * FROM (
        SELECT fecha_hora, tipo, cantidad,
               sum(cantidad) OVER (ORDER BY fecha_hora, id_movimiento) AS saldo
        FROM kiosco.movimientos_stock
        WHERE id_producto = (SELECT id_producto FROM kiosco.productos WHERE nombre = 'Gaseosa naranja 2,25 L')
    ) k
    ORDER BY fecha_hora DESC LIMIT 50$q$, NULL),

(6, 'Ventas anuladas del mes',
    'Control de anulaciones (0,4 % de las ventas)',
 $q$SELECT id_venta, fecha_hora, anulada_por, motivo_anulacion
    FROM kiosco.ventas
    WHERE estado = 'anulada' AND fecha_hora >= date_trunc('month', current_date - 1)
    ORDER BY fecha_hora$q$, NULL),

(7, 'Productos sin rotación en 90 días',
    'Anti-join del reporte 05',
 $q$SELECT p.id_producto, p.nombre
    FROM kiosco.productos p
    WHERE NOT EXISTS (
        SELECT 1 FROM kiosco.detalle_ventas d JOIN kiosco.ventas v USING (id_venta)
        WHERE d.id_producto = p.id_producto AND v.estado = 'confirmada'
          AND v.fecha_hora >= current_date - 90)$q$,
 $q$WITH vendidos_90d AS MATERIALIZED (
        SELECT DISTINCT d.id_producto
        FROM kiosco.ventas v JOIN kiosco.detalle_ventas d USING (id_venta)
        WHERE v.estado = 'confirmada' AND v.fecha_hora >= current_date - 90)
    SELECT p.id_producto, p.nombre
    FROM kiosco.productos p
    WHERE NOT EXISTS (SELECT 1 FROM vendidos_90d x WHERE x.id_producto = p.id_producto)$q$),

(99, 'Escritura: INSERT de 50.000 ventas + 50.000 movimientos',
     'El precio de los índices: se mantienen en cada INSERT (ver costo_escritura.sql)',
 '-- se mide en costo_escritura.sql', NULL);
