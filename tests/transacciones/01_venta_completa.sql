-- =====================================================================
-- 01_venta_completa.sql — Una venta como transacción: COMMIT y ROLLBACK.
-- Lo ejecuta demo.sh sobre kiosco_demo.
-- =====================================================================
\set ON_ERROR_STOP on
\set QUIET on
\pset footer off
CREATE TEMP TABLE pedido (codigo TEXT, cantidad NUMERIC);
\set medio 'Efectivo'

\echo
\echo '== Stock inicial =='
SELECT codigo, stock_actual FROM productos WHERE codigo IN ('DEMO-GASEOSA', 'DEMO-ALFAJOR') ORDER BY codigo;

\echo '== Caso 1: 2 gaseosas + 3 alfajores (hay stock) =='
INSERT INTO pedido VALUES ('DEMO-GASEOSA', 2), ('DEMO-ALFAJOR', 3);
\ir _registrar_venta.sql

\echo
\echo '== Caso 2: 1 gaseosa + 50 alfajores (NO hay stock de alfajores) =='
TRUNCATE pedido;
INSERT INTO pedido VALUES ('DEMO-GASEOSA', 1), ('DEMO-ALFAJOR', 50);
\ir _registrar_venta.sql
\echo '   La gaseosa SÍ tenía stock, pero no se descontó: todo o nada (atomicidad).'

\echo
\echo '== Stock después de los casos 1 y 2 =='
SELECT codigo, stock_actual FROM productos WHERE codigo IN ('DEMO-GASEOSA', 'DEMO-ALFAJOR') ORDER BY codigo;

\echo '== Caso 3: un programa con un bug se saltea la validación =='
\echo '   Inserta la cabecera y descuenta 100 alfajores sin verificar el stock.'
\set ON_ERROR_STOP off
BEGIN;
INSERT INTO ventas (id_empleado) VALUES (1) RETURNING id_venta AS venta_fallida \gset
UPDATE productos SET stock_actual = stock_actual - 100 WHERE codigo = 'DEMO-ALFAJOR';
SELECT 'esto ya no se ejecuta';
ROLLBACK;
\set ON_ERROR_STOP on
\echo '   El CHECK (stock_actual >= 0) frenó el UPDATE y la transacción quedó abortada:'
\echo '   todo lo que sigue falla hasta el ROLLBACK, y la cabecera tampoco quedó grabada.'

\echo
\echo '== Las secuencias NO son transaccionales =='
SELECT (SELECT count(*) FROM ventas)                                       AS ventas_grabadas,
       (SELECT max(id_venta) FROM ventas)                                  AS max_id_venta,
       :venta_fallida                                                      AS id_usado_por_la_venta_fallida,
       (SELECT last_value FROM kiosco.ventas_id_venta_seq)                 AS ultimo_valor_secuencia;
\echo '   El ROLLBACK deshizo la fila pero NO devolvió el número: quedan huecos en id_venta.'
\echo '   Es a propósito (si no, todas las transacciones se esperarían por la secuencia).'
\echo '   Por eso un número de ticket fiscal correlativo NO se toma de un IDENTITY.'
