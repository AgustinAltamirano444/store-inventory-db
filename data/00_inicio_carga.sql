-- =====================================================================
-- 00_inicio_carga.sql — Preparación de la carga histórica.
--
-- Los scripts de data/ son una carga MASIVA basada en conjuntos (como una
-- migración desde un sistema anterior), no ventas "en vivo":
--   * Se desactivan los triggers de usuario (no los de FK: las FK siguen
--     validándose). Disparar triggers fila por fila para ~100.000 líneas
--     es lento, y la carga ya calcula movimientos y stock por su cuenta.
--   * Al final (99_fin_carga.sql) se reactivan y se VERIFICA que todo
--     cierre: stock = suma de movimientos, stock histórico nunca negativo,
--     pagos = total de cada venta.
--
-- Comparten tablas temporales (tmp_*): se ejecutan en orden y en la
-- misma sesión, vía run_all.sql.
--
-- Parámetros (opcionales):
--   psql -v escala=5          multiplica la cantidad de ventas
--   psql -v fecha_fin=2026-11-29   fija el último día simulado
-- Misma semilla + misma fecha_fin => datos IDÉNTICOS byte a byte.
-- Sin fecha_fin se usa "ayer", así los reportes relativos a hoy
-- ("sin rotación en 90 días") siempre tienen sentido.
-- =====================================================================

\if :{?escala}
\else
    \set escala 1
\endif
\if :{?fecha_fin}
\else
    \set fecha_fin ''
\endif

-- Semilla fija: los datos "aleatorios" salen IGUALES en cada corrida,
-- así los resultados que muestra el README son reproducibles.
DO $$ BEGIN PERFORM setseed(0.42); END $$;

-- Desactiva los triggers de usuario de todas las tablas del esquema.
DO $$
DECLARE t RECORD;
BEGIN
    FOR t IN SELECT tablename FROM pg_tables WHERE schemaname = 'kiosco' LOOP
        EXECUTE format('ALTER TABLE kiosco.%I DISABLE TRIGGER USER', t.tablename);
    END LOOP;
END $$;

-- Período: 12 meses calendario COMPLETOS + el mes en curso hasta fecha_fin.
-- Empezar a mitad de mes dejaría un primer "mes" de pocos días y
-- arruinaría las comparaciones mes contra mes (LAG) de la etapa 8.
DROP TABLE IF EXISTS tmp_param;
CREATE TEMP TABLE tmp_param AS
WITH f AS (SELECT COALESCE(NULLIF(:'fecha_fin', '')::DATE, current_date - 1) AS fin)
SELECT (date_trunc('month', f.fin) - INTERVAL '12 months')::DATE AS inicio,
       f.fin,
       f.fin - (date_trunc('month', f.fin) - INTERVAL '12 months')::DATE AS dias,
       f.fin - 120                   AS corte_dormidos,   -- productos que dejan de venderse
       CAST(:'escala' AS NUMERIC)    AS escala,
       1.022::NUMERIC                AS inflacion_mensual, -- 2,2 % mensual
       -- "Lotería" de horarios: cada hora aparece tantas veces como su peso.
       -- Picos: apertura (8-10), mediodía (12-13) y salida del trabajo (18-21).
       ARRAY[8,8,9,9,10,10,11,12,12,13,13,13,14,15,16,17,17,
             18,18,19,19,19,20,20,20,21,21,22]  AS horas
FROM f;
