-- =====================================================================
-- 06_margenes_ticket.sql — Ticket promedio (y por qué el promedio engaña)
-- y márgenes de ganancia.
--
-- Técnicas: agregados ordenados percentile_cont(...) WITHIN GROUP
-- (ORDER BY ...) para mediana y percentil 90; CTE que arma el total por
-- ticket una sola vez y lo reutilizan dos consultas.
-- =====================================================================

-- Total de cada ticket confirmado (una fila por venta).
CREATE OR REPLACE TEMP VIEW tickets AS
SELECT l.id_venta,
       date_trunc('month', l.fecha_hora)::DATE  AS mes,
       l.id_cliente IS NOT NULL                 AS cliente_identificado,
       sum(l.importe)                           AS total
FROM v_lineas_venta l
WHERE l.estado = 'confirmada'
GROUP BY l.id_venta, date_trunc('month', l.fecha_hora), l.id_cliente IS NOT NULL;

\echo '== Ticket por mes: promedio vs mediana vs percentil 90 =='
-- El promedio queda por ENCIMA de la mediana: unos pocos tickets grandes
-- lo "tiran" hacia arriba. La mediana es el ticket típico; el P90 es el
-- umbral del 10 % de tickets más grandes.
SELECT to_char(mes, 'YYYY-MM')                                               AS mes,
       count(*)                                                              AS tickets,
       round(avg(total))                                                     AS promedio,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY total)::NUMERIC)    AS mediana,
       round(percentile_cont(0.9) WITHIN GROUP (ORDER BY total)::NUMERIC)    AS p90
FROM tickets
GROUP BY mes
ORDER BY mes;

\echo '== ¿Compra más el cliente identificado? =='
SELECT CASE WHEN cliente_identificado THEN 'Cliente identificado' ELSE 'Consumidor final' END AS tipo,
       count(*)                                                           AS tickets,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1)                 AS pct_tickets,
       round(avg(total))                                                  AS ticket_promedio,
       round(percentile_cont(0.5) WITHIN GROUP (ORDER BY total)::NUMERIC) AS mediana
FROM tickets
GROUP BY cliente_identificado;

\echo '== Margen: los 10 productos que menos dejan por peso vendido =='
-- Solo productos con facturación relevante (> 0,1 % del total): un margen
-- bajo en algo que casi no se vende no le importa a nadie.
SELECT nombre, categoria, facturacion, ganancia, margen_pct, markup_pct
FROM v_ganancia_producto
WHERE facturacion > 0.001 * (SELECT sum(facturacion) FROM v_ganancia_producto)
ORDER BY margen_pct, facturacion DESC
LIMIT 10;

\echo '== Control: líneas vendidas POR DEBAJO del costo =='
SELECT count(*)                         AS lineas_con_perdida,
       COALESCE(sum(ganancia), 0)       AS perdida_total
FROM v_lineas_venta
WHERE estado = 'confirmada'
  AND ganancia < 0;
