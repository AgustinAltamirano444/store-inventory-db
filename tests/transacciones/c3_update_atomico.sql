-- =====================================================================
-- Escenario 3 — UPDATE CONDICIONAL ATÓMICO: validar y descontar en UNA
-- sentencia. UPDATE ... SET stock = stock - 1 WHERE stock >= 1.
-- Si otra transacción tiene la fila, el UPDATE espera; cuando la otra hace
-- COMMIT, PostgreSQL RE-EVALÚA el WHERE sobre la versión nueva de la fila
-- (READ COMMITTED) y, si ya no hay stock, actualiza 0 filas.
-- =====================================================================
\set ON_ERROR_STOP on
\set codigo 'DEMO-C3'
\set ts 'to_char(clock_timestamp(), ''MI:SS.MS'')'

SELECT :ts || ' [' || :'sesion' || '] UPDATE ... WHERE stock_actual >= 1';
BEGIN;
WITH u AS (
    UPDATE productos SET stock_actual = stock_actual - 1
    WHERE codigo = :'codigo' AND stock_actual >= 1
    RETURNING 1
)
SELECT count(*) = 1 AS hay_stock FROM u \gset
SELECT :ts || ' [' || :'sesion' || '] filas actualizadas: ' || CASE WHEN :'hay_stock'::BOOLEAN THEN '1' ELSE '0' END;

\if :hay_stock
    SELECT pg_sleep(2) \g /dev/null    -- resto de la venta, con la fila ya bloqueada por el UPDATE
    \ir _vender_uno.sql
    COMMIT;
    SELECT :ts || ' [' || :'sesion' || '] COMMIT: vendió 1';
\else
    ROLLBACK;
    SELECT :ts || ' [' || :'sesion' || '] ROLLBACK: sin stock';
\endif
