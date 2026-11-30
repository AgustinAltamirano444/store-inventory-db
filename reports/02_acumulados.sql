-- =====================================================================
-- 02_acumulados.sql — Acumulado del mes, del año y promedio móvil.
--
-- Técnicas: SUM() OVER (PARTITION BY ... ORDER BY ...) = suma acumulada
-- que se reinicia en cada mes/año; AVG() OVER con marco RANGE de 7 días.
--
-- RANGE BETWEEN INTERVAL '6 days' PRECEDING vs ROWS BETWEEN 6 PRECEDING:
-- ROWS cuenta FILAS; si un día no hubo ventas (feriado), "las 7 filas
-- anteriores" abarcarían 8 días. RANGE cuenta por VALOR de la fecha:
-- siempre son los 7 días calendario.
--
-- Muestra las últimas 2 semanas; las ventanas se calculan sobre TODO el
-- historial ANTES del filtro (por eso el filtro va afuera: si estuviera en
-- el WHERE de la consulta interna, el acumulado empezaría de cero).
-- =====================================================================

SELECT *
FROM (
    SELECT dia,
           -- Nombre del día sin depender del idioma del servidor (to_char 'TMDay' usa lc_time).
           (ARRAY['lun','mar','mié','jue','vie','sáb','dom'])[extract(ISODOW FROM dia)::INT] AS dia_semana,
           facturacion,
           SUM(facturacion) OVER (PARTITION BY date_trunc('month', dia) ORDER BY dia) AS acumulado_mes,
           SUM(facturacion) OVER (PARTITION BY date_trunc('year', dia)  ORDER BY dia) AS acumulado_anio,
           round(AVG(facturacion) OVER (ORDER BY dia
                 RANGE BETWEEN INTERVAL '6 days' PRECEDING AND CURRENT ROW), 0)  AS promedio_movil_7d,
           en_vivo
    FROM v_ventas_diarias
) d
WHERE dia >= (SELECT max(dia) FROM v_ventas_diarias) - 13
ORDER BY dia;
