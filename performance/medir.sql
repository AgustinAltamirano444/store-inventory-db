-- =====================================================================
-- medir.sql — Mide cada consulta de bench.consultas y guarda el resultado.
--   PGOPTIONS='-c bench.fase=antes -c random_page_cost=4' psql -f medir.sql
-- En la fase "final" usa la versión reescrita de cada consulta (sql_final).
--
-- Método:
--  * 1 ejecución de calentamiento (carga las páginas en caché) y después
--    el MEJOR tiempo de 7: medimos el costo de la consulta, no el del
--    disco ni el ruido de otros procesos.
--  * EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON): tiempo real de ejecución y
--    páginas de 8 kB tocadas (más estable que el tiempo para comparar).
--  * Resumen del plan: qué tipo de acceso usó cada tabla (Seq Scan,
--    Index Scan, Index Only Scan, Bitmap...).
-- =====================================================================
\set ON_ERROR_STOP on

DO $$
DECLARE
    c       RECORD;
    j       JSONB;
    v_ms    NUMERIC;
    v_best  NUMERIC;
    v_buf   BIGINT;
    v_plan  TEXT;
    i       INT;
BEGIN
    FOR c IN
        SELECT orden,
               CASE WHEN current_setting('bench.fase') = 'final'
                    THEN COALESCE(sql_final, sql) ELSE sql END AS sql
        FROM bench.consultas
        WHERE orden < 99
        ORDER BY orden
    LOOP
        EXECUTE 'EXPLAIN (ANALYZE, FORMAT JSON) ' || c.sql INTO j;           -- calentamiento
        v_best := NULL;
        FOR i IN 1..7 LOOP
            EXECUTE 'EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) ' || c.sql INTO j;
            v_ms := (j -> 0 ->> 'Execution Time')::NUMERIC;
            IF v_best IS NULL OR v_ms < v_best THEN
                v_best := v_ms;
                v_buf  := COALESCE((j -> 0 -> 'Plan' ->> 'Shared Hit Blocks')::BIGINT, 0)
                        + COALESCE((j -> 0 -> 'Plan' ->> 'Shared Read Blocks')::BIGINT, 0);
            END IF;
        END LOOP;

        -- Nodos de acceso a tablas (cualquier profundidad del plan).
        SELECT string_agg(DISTINCT
                   (n ->> 'Node Type')
                   || COALESCE(' ' || (n ->> 'Index Name'), '')
                   || COALESCE(' (' || (n ->> 'Relation Name') || ')', ''), ' · ')
          INTO v_plan
        FROM jsonb_path_query(j, 'strict $.**') AS n
        WHERE jsonb_typeof(n) = 'object'
          AND n ->> 'Node Type' ~ 'Scan'
          AND n ->> 'Node Type' NOT IN ('Subquery Scan', 'Function Scan', 'CTE Scan');

        INSERT INTO bench.resultados (fase, orden, ms, buffers, plan)
        VALUES (current_setting('bench.fase'), c.orden, round(v_best, 2), v_buf, v_plan)
        ON CONFLICT (fase, orden) DO UPDATE
            SET ms = EXCLUDED.ms, buffers = EXCLUDED.buffers, plan = EXCLUDED.plan;
    END LOOP;
END $$;
