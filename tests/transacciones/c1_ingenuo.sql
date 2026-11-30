-- =====================================================================
-- Escenario 1 — INGENUO (el bug clásico): leer, decidir y escribir un
-- valor ABSOLUTO calculado con lo que se leyó.
-- Lo corren dos sesiones a la vez (-v sesion=A / B), ver demo.sh.
-- =====================================================================
\set ON_ERROR_STOP on
\set codigo 'DEMO-C1'
\set ts 'to_char(clock_timestamp(), ''MI:SS.MS'')'

BEGIN;
SELECT stock_actual AS stock_leido FROM productos WHERE codigo = :'codigo' \gset
SELECT :ts || ' [' || :'sesion' || '] lee stock = ' || :stock_leido;

SELECT pg_sleep(2) \g /dev/null    -- el cajero sigue cargando el ticket y cobrando

SELECT :stock_leido >= 1 AS hay_stock \gset
\if :hay_stock
    -- BUG: escribe "lo que leí - 1". Si otro vendió mientras tanto, lo pisa.
    UPDATE productos SET stock_actual = :stock_leido - 1 WHERE codigo = :'codigo';
    \ir _vender_uno.sql
    COMMIT;
    SELECT :ts || ' [' || :'sesion' || '] COMMIT: vendió 1 (escribió stock = ' || (:stock_leido - 1) || ')';
\else
    ROLLBACK;
    SELECT :ts || ' [' || :'sesion' || '] ROLLBACK: sin stock';
\endif
