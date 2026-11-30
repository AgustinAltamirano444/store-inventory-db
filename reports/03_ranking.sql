-- =====================================================================
-- 03_ranking.sql — Los 3 más vendidos de cada categoría (últimos 90 días).
--
-- Técnica: "top N por grupo" con una función de ventana PARTITION BY y un
-- filtro en la consulta externa (el WHERE no puede usar funciones de
-- ventana: se evalúan DESPUÉS del WHERE).
--
-- Las tres funciones de numeración difieren solo en los EMPATES:
--   cantidades 50, 40, 40, 30  ->  ROW_NUMBER 1,2,3,4 · RANK 1,2,2,4 · DENSE_RANK 1,2,2,3
-- Se filtra por DENSE_RANK <= 3: "los 3 primeros niveles de venta",
-- incluyendo a todos los empatados (ROW_NUMBER dejaría afuera a uno al azar).
-- Se rankea por CANTIDAD dentro de la categoría (ahí sí son comparables).
-- =====================================================================

WITH ventas_90d AS (
    SELECT l.id_producto,
           sum(l.cantidad) AS cantidad,
           sum(l.importe)  AS facturacion
    FROM v_lineas_venta l
    WHERE l.estado = 'confirmada'
      AND l.fecha_hora >= current_date - 90
    GROUP BY l.id_producto
),
rankeado AS (
    SELECT c.nombre                    AS categoria,
           p.nombre                    AS producto,
           v.cantidad,
           v.facturacion,
           ROW_NUMBER() OVER w         AS row_number,
           RANK()       OVER w         AS rank,
           DENSE_RANK() OVER w         AS dense_rank
    FROM ventas_90d v
    JOIN productos p  USING (id_producto)
    JOIN categorias c USING (id_categoria)
    WINDOW w AS (PARTITION BY c.nombre ORDER BY v.cantidad DESC)
)
SELECT categoria, dense_rank AS puesto, producto, trim_scale(cantidad) AS cantidad, facturacion,
       row_number, rank
FROM rankeado
WHERE dense_rank <= 3
ORDER BY categoria, dense_rank, producto;
