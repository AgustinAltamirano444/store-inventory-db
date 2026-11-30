-- =====================================================================
-- 04_abc_pareto.sql — Análisis ABC (principio de Pareto), últimos 12 meses.
--
--   A: los productos que suman el primer 80 % de la facturación -> nunca deben faltar
--   B: el siguiente 15 % (hasta 95 %)                            -> control normal
--   C: el último 5 %                                             -> candidatos a revisar
--
-- Técnicas:
--  * % acumulado con SUM() OVER (ORDER BY facturacion DESC ROWS UNBOUNDED PRECEDING).
--    ROWS y el desempate por id_producto importan: con el marco por defecto
--    (RANGE), dos productos con igual facturación recibirían el MISMO
--    acumulado y podrían caer los dos en A aunque solo "entre" uno.
--  * Un producto es A si el acumulado ANTES de sumarlo es < 80 %: así el que
--    cruza la línea del 80 % también es A (es parte de ese 80 %).
--  * Tabla cruzada (pivot) sin extensiones: count(*) FILTER (WHERE ...).
-- =====================================================================

CREATE OR REPLACE TEMP VIEW abc AS
WITH facturacion AS (
    SELECT p.id_producto, p.nombre, c.nombre AS categoria,
           COALESCE(sum(l.importe), 0) AS facturacion
    FROM productos p
    JOIN categorias c USING (id_categoria)
    LEFT JOIN v_lineas_venta l
           ON l.id_producto = p.id_producto
          AND l.estado = 'confirmada'
          AND l.fecha_hora >= current_date - INTERVAL '12 months'
    WHERE p.activo
    GROUP BY p.id_producto, p.nombre, c.nombre
),
acumulado AS (
    SELECT f.*,
           100 * facturacion / SUM(facturacion) OVER () AS pct,
           100 * SUM(facturacion) OVER (ORDER BY facturacion DESC, id_producto
                                        ROWS UNBOUNDED PRECEDING)
               / SUM(facturacion) OVER ()               AS pct_acumulado
    FROM facturacion f
)
SELECT a.*,
       CASE WHEN pct_acumulado - pct < 80 THEN 'A'
            WHEN pct_acumulado - pct < 95 THEN 'B'
            ELSE 'C' END AS clase
FROM acumulado a;

\echo '== Resumen por clase =='
SELECT clase,
       count(*)                                              AS productos,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1)    AS pct_productos,
       round(sum(pct), 1)                                    AS pct_facturacion,
       sum(facturacion)                                      AS facturacion
FROM abc
GROUP BY clase
ORDER BY clase;

\echo '== Clase por categoría (pivot con FILTER) =='
SELECT categoria,
       count(*) FILTER (WHERE clase = 'A') AS "A",
       count(*) FILTER (WHERE clase = 'B') AS "B",
       count(*) FILTER (WHERE clase = 'C') AS "C"
FROM abc
GROUP BY categoria
ORDER BY count(*) FILTER (WHERE clase = 'A') DESC, categoria;

\echo '== Los 10 primeros de la clase A =='
SELECT nombre, categoria, facturacion, round(pct, 2) AS pct, round(pct_acumulado, 1) AS pct_acumulado
FROM abc
WHERE clase = 'A'
ORDER BY pct_acumulado
LIMIT 10;
