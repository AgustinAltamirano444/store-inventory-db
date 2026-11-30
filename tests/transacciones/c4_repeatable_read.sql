-- =====================================================================
-- Escenario 4 — MISMO CÓDIGO INGENUO que el 1, pero en REPEATABLE READ.
-- PostgreSQL detecta que la fila cambió después de tomar la foto
-- (snapshot) de la transacción y aborta con SQLSTATE 40001
-- (serialization_failure). La aplicación debe REINTENTAR la transacción
-- completa; demo.sh lo hace, y en el reintento ya ve stock 0.
-- =====================================================================
\set ON_ERROR_STOP on
\set codigo 'DEMO-C4'
\set ts 'to_char(clock_timestamp(), ''MI:SS.MS'')'

BEGIN ISOLATION LEVEL REPEATABLE READ;
SELECT stock_actual AS stock_leido FROM productos WHERE codigo = :'codigo' \gset
SELECT :ts || ' [' || :'sesion' || '] lee stock = ' || :stock_leido || ' (REPEATABLE READ)';

SELECT pg_sleep(2) \g /dev/null

SELECT :stock_leido >= 1 AS hay_stock \gset
\if :hay_stock
    SELECT :ts || ' [' || :'sesion' || '] intenta UPDATE stock = ' || (:stock_leido - 1);
    UPDATE productos SET stock_actual = :stock_leido - 1 WHERE codigo = :'codigo';
    \ir _vender_uno.sql
    COMMIT;
    SELECT :ts || ' [' || :'sesion' || '] COMMIT: vendió 1';
\else
    ROLLBACK;
    SELECT :ts || ' [' || :'sesion' || '] ROLLBACK: sin stock';
\endif
