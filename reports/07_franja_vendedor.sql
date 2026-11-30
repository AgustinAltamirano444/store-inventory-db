-- =====================================================================
-- 07_franja_vendedor.sql — ¿Cuándo se vende y quién vende?
--
-- Técnicas: CASE para agrupar en franjas, tabla cruzada hora × día de la
-- semana con FILTER, normalización por cantidad de días/horas (comparar
-- totales sería injusto), RANK() sobre un agregado.
-- =====================================================================

CREATE OR REPLACE TEMP VIEW tickets_hora AS
SELECT v.id_venta,
       v.fecha_hora,
       v.estado,
       v.id_empleado,
       extract(HOUR   FROM v.fecha_hora)::INT AS hora,
       extract(ISODOW FROM v.fecha_hora)::INT AS dow,      -- 1 = lunes ... 7 = domingo
       t.total
FROM ventas v
JOIN (SELECT id_venta, sum(importe) AS total FROM v_lineas_venta GROUP BY id_venta) t USING (id_venta);

\echo '== Ventas por franja horaria =='
-- tickets_por_hora normaliza: la noche tiene 4 horas y la tarde 4, pero
-- el mediodía solo 3. Sin normalizar, una franja "gana" por ser más larga.
WITH f AS (
    SELECT CASE WHEN hora < 12 THEN '1. Mañana (8 a 12)'
                WHEN hora < 15 THEN '2. Mediodía (12 a 15)'
                WHEN hora < 19 THEN '3. Tarde (15 a 19)'
                ELSE                '4. Noche (19 a 23)' END        AS franja,
           CASE WHEN hora < 12 THEN 4 WHEN hora < 15 THEN 3
                WHEN hora < 19 THEN 4 ELSE 4 END                   AS horas,
           total
    FROM tickets_hora
    WHERE estado = 'confirmada'
),
dias AS (SELECT count(DISTINCT fecha_hora::DATE) AS n FROM tickets_hora)
SELECT franja,
       count(*)                                               AS tickets,
       round(100.0 * count(*) / sum(count(*)) OVER (), 1)     AS pct_tickets,
       sum(total)                                             AS facturacion,
       round(avg(total))                                      AS ticket_promedio,
       round(count(*)::NUMERIC / (min(horas) * (SELECT n FROM dias)), 1) AS tickets_por_hora
FROM f
GROUP BY franja
ORDER BY franja;

\echo '== Mapa de calor: tickets promedio por hora y día de la semana =='
WITH dias_semana AS (       -- cuántos lunes, martes... hubo en el período
    SELECT extract(ISODOW FROM d)::INT AS dow, count(*) AS n
    FROM generate_series((SELECT min(fecha_hora)::DATE FROM ventas),
                         (SELECT max(fecha_hora)::DATE FROM ventas), INTERVAL '1 day') AS d
    GROUP BY 1
),
c AS (
    SELECT t.hora, t.dow, count(*)::NUMERIC / ds.n AS promedio
    FROM tickets_hora t
    JOIN dias_semana ds USING (dow)
    WHERE t.estado = 'confirmada'
    GROUP BY t.hora, t.dow, ds.n
)
SELECT lpad(hora::TEXT, 2, '0') || ' h' AS hora,
       round(sum(promedio) FILTER (WHERE dow = 1), 1) AS lun,
       round(sum(promedio) FILTER (WHERE dow = 2), 1) AS mar,
       round(sum(promedio) FILTER (WHERE dow = 3), 1) AS mie,
       round(sum(promedio) FILTER (WHERE dow = 4), 1) AS jue,
       round(sum(promedio) FILTER (WHERE dow = 5), 1) AS vie,
       round(sum(promedio) FILTER (WHERE dow = 6), 1) AS sab,
       round(sum(promedio) FILTER (WHERE dow = 7), 1) AS dom
FROM c
GROUP BY hora
ORDER BY hora;

\echo '== Desempeño por vendedor =='
-- Tres sesgos a corregir antes de rankear:
--  1. Días trabajados distintos (Diego se fue, Valentina entró hace 5
--     meses)  -> se divide por días trabajados.
--  2. INFLACIÓN: quien trabajó en los meses recientes vende con precios
--     más altos -> se lleva cada ticket a pesos de HOY:
--     total × inflacion ^ (meses transcurridos).
--  3. TURNO: la tarde/noche tiene los picos (ver mapa de calor) -> se
--     muestra el turno principal (mode(): el valor más frecuente, un
--     agregado de conjunto ordenado como percentile_cont).
-- El ranking final es por facturación REAL por día trabajado.
\if :{?inflacion}
\else
    \set inflacion 1.022
\endif
WITH v AS (
    SELECT e.nombre || ' ' || e.apellido                              AS vendedor,
           e.rol,
           e.activo,
           mode() WITHIN GROUP (ORDER BY CASE WHEN t.hora < 15 THEN 'mañana' ELSE 'tarde-noche' END) AS turno,
           count(*) FILTER (WHERE t.estado = 'confirmada')            AS tickets,
           count(*) FILTER (WHERE t.estado = 'anulada')               AS anuladas,
           count(DISTINCT t.fecha_hora::DATE)                         AS dias_trabajados,
           sum(t.total) FILTER (WHERE t.estado = 'confirmada')        AS facturacion,
           sum(t.total * power(:inflacion, (current_date - t.fecha_hora::DATE) / 30.4))
               FILTER (WHERE t.estado = 'confirmada')                 AS facturacion_pesos_hoy
    FROM tickets_hora t
    JOIN empleados e USING (id_empleado)
    GROUP BY e.id_empleado, e.nombre, e.apellido, e.rol, e.activo
)
SELECT RANK() OVER (ORDER BY facturacion_pesos_hoy / dias_trabajados DESC) AS puesto,
       vendedor,
       rol,
       CASE WHEN activo THEN 'sí' ELSE 'no' END                       AS activo,
       turno,
       dias_trabajados,
       tickets,
       round(tickets::NUMERIC / dias_trabajados, 1)                   AS tickets_por_dia,
       round(facturacion / dias_trabajados)                           AS fact_nominal_por_dia,
       round(facturacion_pesos_hoy / dias_trabajados)                 AS fact_real_por_dia,
       round(100.0 * anuladas / (tickets + anuladas), 2)              AS pct_anuladas
FROM v
ORDER BY puesto;
