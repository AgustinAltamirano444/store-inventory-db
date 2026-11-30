-- =====================================================================
-- 01_mes_vs_mes.sql — ¿Cómo evolucionan las ventas mes contra mes?
--
-- Técnicas: LAG() sobre una ventana nombrada (WINDOW w), LAG(x, 12) para
-- la comparación interanual, y normalización por días.
--
-- Por qué comparar la VENTA DIARIA PROMEDIO y no el total del mes:
-- febrero tiene 28 días y marzo 31; el mes en curso está incompleto.
-- Comparar totales mostraría caídas y subas que son puro calendario.
--
-- Variación REAL: con inflación, vender 2 % más en pesos puede ser vender
-- MENOS. Se descuenta la inflación mensual (parámetro :inflacion).
-- =====================================================================
\if :{?inflacion}
\else
    \set inflacion 1.022
\endif

WITH m AS (
    SELECT mes,
           dias_con_ventas,
           tickets,
           facturacion,
           venta_diaria_promedio,
           extract(DAY FROM (mes + INTERVAL '1 month' - INTERVAL '1 day'))::INT AS dias_del_mes
    FROM mv_ventas_mensuales
)
SELECT to_char(mes, 'YYYY-MM')                                                         AS mes,
       tickets,
       facturacion,
       venta_diaria_promedio                                                           AS venta_diaria,
       round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio) OVER w - 1), 1) AS var_diaria_pct,
       round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio) OVER w / :inflacion - 1), 1) AS var_real_pct,
       round(100 * (tickets::NUMERIC / dias_con_ventas
                    / (LAG(tickets) OVER w::NUMERIC / LAG(dias_con_ventas) OVER w) - 1), 1)  AS var_tickets_dia_pct,
       round(100 * (venta_diaria_promedio / LAG(venta_diaria_promedio, 12) OVER w - 1), 1) AS var_interanual_pct,
       CASE WHEN dias_con_ventas < dias_del_mes
            THEN 'parcial (' || dias_con_ventas || ' días)' END                         AS nota
FROM m
WINDOW w AS (ORDER BY mes)
ORDER BY mes;
