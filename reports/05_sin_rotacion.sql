-- =====================================================================
-- 05_sin_rotacion.sql — Productos sin ventas en los últimos 90 días,
-- y cuánta plata hay inmovilizada en ellos (stock × costo).
--
-- Técnicas:
--  * ANTI-JOIN con NOT EXISTS: "productos para los que NO existe una venta
--    reciente". Preferible a NOT IN (subconsulta): si la subconsulta
--    devolviera un solo NULL, NOT IN no devolvería NINGUNA fila (lógica de
--    tres valores). NOT EXISTS no tiene esa trampa.
--  * CTE MATERIALIZED (etapa 9): el conjunto "vendidos en 90 días" se
--    calcula UNA vez (un hash join sobre las ventas recientes). Escrita
--    como subconsulta correlacionada, el planificador recorría, POR CADA
--    producto, todas sus líneas buscando una reciente: 469 ms y 1,37
--    millones de páginas con 220.000 ventas, contra 49 ms así.
--  * LEFT JOIN LATERAL para la última venta (NULL si nunca se vendió).
--  * SUM() OVER () sin ORDER BY: el total general en cada fila.
-- =====================================================================

WITH vendidos_90d AS MATERIALIZED (
    SELECT DISTINCT d.id_producto
    FROM ventas v
    JOIN detalle_ventas d USING (id_venta)
    WHERE v.estado = 'confirmada'
      AND v.fecha_hora >= current_date - 90
)
SELECT p.codigo,
       p.nombre,
       c.nombre                                         AS categoria,
       CASE WHEN p.activo THEN 'sí' ELSE 'baja' END     AS activo,
       u.ultima_venta::DATE                             AS ultima_venta,
       current_date - u.ultima_venta::DATE              AS dias_sin_vender,
       trim_scale(p.stock_actual)                       AS stock,
       round(p.stock_actual * p.precio_costo, 2)        AS capital_inmovilizado,
       round(SUM(p.stock_actual * p.precio_costo) OVER (), 2) AS total_inmovilizado
FROM productos p
JOIN categorias c USING (id_categoria)
LEFT JOIN LATERAL (
    SELECT max(v.fecha_hora) AS ultima_venta
    FROM detalle_ventas d
    JOIN ventas v USING (id_venta)
    WHERE d.id_producto = p.id_producto
      AND v.estado = 'confirmada'
) u ON TRUE
WHERE NOT EXISTS (SELECT 1 FROM vendidos_90d x WHERE x.id_producto = p.id_producto)
ORDER BY capital_inmovilizado DESC, p.nombre;
