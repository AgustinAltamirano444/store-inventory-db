-- =====================================================================
-- Escenario 2 — BLOQUEO PESIMISTA: SELECT ... FOR UPDATE.
-- La segunda sesión ESPERA en el SELECT hasta que la primera termine,
-- y entonces lee el stock ya actualizado.
-- =====================================================================
\set ON_ERROR_STOP on
\set codigo 'DEMO-C2'
\set ts 'to_char(clock_timestamp(), ''MI:SS.MS'')'

SELECT :ts || ' [' || :'sesion' || '] pide el lock (SELECT ... FOR UPDATE)';
BEGIN;
SELECT stock_actual AS stock_leido FROM productos WHERE codigo = :'codigo' FOR UPDATE \gset
SELECT :ts || ' [' || :'sesion' || '] obtiene el lock, lee stock = ' || :stock_leido;

SELECT pg_sleep(2) \g /dev/null

SELECT :stock_leido >= 1 AS hay_stock \gset
\if :hay_stock
    UPDATE productos SET stock_actual = stock_actual - 1 WHERE codigo = :'codigo';
    \ir _vender_uno.sql
    COMMIT;
    SELECT :ts || ' [' || :'sesion' || '] COMMIT: vendió 1 (libera el lock)';
\else
    ROLLBACK;
    SELECT :ts || ' [' || :'sesion' || '] ROLLBACK: sin stock';
\endif
