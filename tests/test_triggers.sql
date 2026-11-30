-- =====================================================================
-- test_triggers.sql — Verifica el comportamiento de los triggers.
--
--   docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_triggers.sql
--
-- Escenario completo sobre un producto de prueba: compra, venta, intentos
-- inválidos, anulación. Todo en una transacción que termina en ROLLBACK.
-- SET CONSTRAINTS ALL IMMEDIATE fuerza a verificar en el momento los
-- constraint triggers diferidos (que normalmente esperan al COMMIT).
-- =====================================================================
\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
BEGIN;

\ir _helpers.sql

-- ---------- Datos de prueba (por los caminos normales) ----------
INSERT INTO categorias (nombre) VALUES ('Test triggers');
INSERT INTO productos (codigo, nombre, id_categoria, precio_costo, precio_venta)
SELECT 'TRG-1', 'Producto trigger', id_categoria, 100, 150 FROM categorias WHERE nombre = 'Test triggers';
INSERT INTO productos (codigo, nombre, id_categoria, precio_costo, precio_venta, activo)
SELECT 'TRG-BAJA', 'Producto dado de baja', id_categoria, 100, 150, FALSE FROM categorias WHERE nombre = 'Test triggers';

CREATE TEMP VIEW t AS
SELECT (SELECT id_producto FROM productos WHERE codigo = 'TRG-1')    AS prod,
       (SELECT id_producto FROM productos WHERE codigo = 'TRG-BAJA') AS baja,
       (SELECT id_proveedor FROM proveedores ORDER BY 1 LIMIT 1)     AS prov,
       (SELECT id_empleado FROM empleados ORDER BY 1 LIMIT 1)        AS emp,
       (SELECT id_medio_pago FROM medios_pago WHERE NOT permite_cuotas ORDER BY 1 LIMIT 1) AS medio_sin_cuotas,
       (SELECT id_medio_pago FROM medios_pago WHERE permite_cuotas ORDER BY 1 LIMIT 1)     AS medio_con_cuotas;

-- ---------- 1. Compra: ingresa stock y actualiza costo ----------
INSERT INTO compras (id_proveedor, id_empleado, nro_comprobante)
SELECT prov, emp, 'TEST-TRG-001' FROM t;
INSERT INTO detalle_compras (id_compra, id_producto, cantidad, costo_unitario)
SELECT (SELECT max(id_compra) FROM compras), prod, 10, 110 FROM t;

SELECT pg_temp.afirmar('compra de 10 -> stock 10',
    (SELECT stock_actual FROM productos WHERE codigo = 'TRG-1') = 10);
SELECT pg_temp.afirmar('compra -> movimiento "compra" de +10',
    EXISTS (SELECT 1 FROM movimientos_stock m, t WHERE m.id_producto = t.prod AND m.tipo = 'compra' AND m.cantidad = 10));
SELECT pg_temp.afirmar('compra -> precio_costo = último costo (110)',
    (SELECT precio_costo FROM productos WHERE codigo = 'TRG-1') = 110);

-- ---------- 2. Venta: descuenta stock, completa precio, audita ----------
INSERT INTO ventas (id_empleado) SELECT emp FROM t;
CREATE TEMP VIEW v AS SELECT max(id_venta) AS id FROM ventas;
-- Solo producto y cantidad: el trigger completa precio y costo vigentes.
INSERT INTO detalle_ventas (id_venta, id_producto, cantidad)
SELECT v.id, t.prod, 3 FROM v, t;
INSERT INTO pagos (id_venta, id_medio_pago, monto)
SELECT v.id, t.medio_sin_cuotas, 450 FROM v, t;
SET CONSTRAINTS ALL IMMEDIATE;   -- verifica YA el cuadre de la venta (450 = 3 x 150)
SET CONSTRAINTS ALL DEFERRED;

SELECT pg_temp.afirmar('venta de 3 -> stock 7',
    (SELECT stock_actual FROM productos WHERE codigo = 'TRG-1') = 7);
SELECT pg_temp.afirmar('venta -> precio 150 y costo 110 completados por el trigger',
    (SELECT (precio_unitario, costo_unitario) = (150::NUMERIC, 110::NUMERIC) FROM detalle_ventas, v WHERE id_venta = v.id));
SELECT pg_temp.afirmar('venta -> movimiento "venta" de -3',
    EXISTS (SELECT 1 FROM movimientos_stock m, v WHERE m.id_venta = v.id AND m.tipo = 'venta' AND m.cantidad = -3));
SELECT pg_temp.afirmar('auditoría guarda SOLO lo que cambió: stock 10 -> 7',
    EXISTS (SELECT 1 FROM auditoria a, t
            WHERE a.tabla = 'productos' AND a.id_registro = t.prod::TEXT AND a.operacion = 'UPDATE'
              AND a.datos_antes = '{"stock_actual": 10.000}' AND a.datos_despues = '{"stock_actual": 7.000}'));

-- ---------- 3. Reglas que los triggers rechazan ----------
SELECT pg_temp.esperar_error('vender más que el stock (K0001)',
  $q$INSERT INTO ventas (id_empleado) SELECT emp FROM t;
     INSERT INTO detalle_ventas (id_venta, id_producto, cantidad) SELECT (SELECT max(id_venta) FROM ventas), prod, 50 FROM t$q$, 'K0001');
SELECT pg_temp.esperar_error('modificar stock_actual a mano (K0002)',
  $q$UPDATE productos SET stock_actual = 999 WHERE codigo = 'TRG-1'$q$, 'K0002');
SELECT pg_temp.esperar_error('crear un producto con stock (K0002)',
  $q$INSERT INTO productos (codigo, nombre, id_categoria, precio_costo, precio_venta, stock_actual)
     SELECT 'TRG-2', 'x', id_categoria, 1, 2, 5 FROM categorias WHERE nombre = 'Test triggers'$q$, 'K0002');
SELECT pg_temp.esperar_error('vender 1,5 de un producto por unidad (K0004)',
  $q$INSERT INTO detalle_ventas (id_venta, id_producto, cantidad) SELECT v.id, t.prod, 1.5 FROM v, t$q$, 'K0004');
SELECT pg_temp.esperar_error('vender un producto dado de baja (K0004)',
  $q$INSERT INTO detalle_ventas (id_venta, id_producto, cantidad) SELECT v.id, t.baja, 1 FROM v, t$q$, 'K0004');
SELECT pg_temp.esperar_error('3 cuotas con un medio que no las admite (K0004)',
  $q$INSERT INTO pagos (id_venta, id_medio_pago, monto, cuotas) SELECT v.id, t.medio_sin_cuotas, 1, 3 FROM v, t$q$, 'K0004');
SELECT pg_temp.esperar_error('editar una línea de venta (K0003)',
  $q$UPDATE detalle_ventas SET cantidad = 1 WHERE id_venta = (SELECT id FROM v)$q$, 'K0003');
SELECT pg_temp.esperar_error('borrar un movimiento de stock (K0003)',
  $q$DELETE FROM movimientos_stock WHERE id_producto = (SELECT prod FROM t)$q$, 'K0003');
SELECT pg_temp.esperar_error('borrar la auditoría (K0003)',
  $q$DELETE FROM auditoria$q$, 'K0003');
SELECT pg_temp.esperar_error('vaciar la auditoría con TRUNCATE (K0003)',
  $q$TRUNCATE auditoria$q$, 'K0003');
SELECT pg_temp.esperar_error('borrar una venta (K0003)',
  $q$DELETE FROM ventas WHERE id_venta = (SELECT id FROM v)$q$, 'K0003');
SELECT pg_temp.esperar_error('cambiar el cliente de una venta (K0003)',
  $q$UPDATE ventas SET id_cliente = (SELECT min(id_cliente) FROM clientes) WHERE id_venta = (SELECT id FROM v)$q$, 'K0003');
SELECT pg_temp.esperar_error('venta cobrada de menos, al COMMIT (K0005)',
  $q$INSERT INTO ventas (id_empleado) SELECT emp FROM t;
     INSERT INTO detalle_ventas (id_venta, id_producto, cantidad) SELECT (SELECT max(id_venta) FROM ventas), prod, 1 FROM t;
     INSERT INTO pagos (id_venta, id_medio_pago, monto) SELECT (SELECT max(id_venta) FROM ventas), medio_sin_cuotas, 100 FROM t;
     SET CONSTRAINTS ALL IMMEDIATE$q$, 'K0005');
SELECT pg_temp.esperar_error('venta sin líneas, al COMMIT (K0005)',
  $q$INSERT INTO ventas (id_empleado) SELECT emp FROM t;
     SET CONSTRAINTS ALL IMMEDIATE$q$, 'K0005');

SELECT pg_temp.afirmar('después de todos los rechazos el stock sigue en 7',
    (SELECT stock_actual FROM productos WHERE codigo = 'TRG-1') = 7);

-- ---------- 4. Anulación: devuelve el stock ----------
UPDATE ventas
SET estado = 'anulada', anulada_en = now(), anulada_por = (SELECT emp FROM t), motivo_anulacion = 'Test'
WHERE id_venta = (SELECT id FROM v);

SELECT pg_temp.afirmar('anulación -> stock vuelve a 10',
    (SELECT stock_actual FROM productos WHERE codigo = 'TRG-1') = 10);
SELECT pg_temp.afirmar('anulación -> movimiento "anulacion_venta" de +3',
    EXISTS (SELECT 1 FROM movimientos_stock m, v WHERE m.id_venta = v.id AND m.tipo = 'anulacion_venta' AND m.cantidad = 3));
SELECT pg_temp.esperar_error('anular dos veces (K0003)',
  $q$UPDATE ventas SET motivo_anulacion = 'otra vez' WHERE id_venta = (SELECT id FROM v)$q$, 'K0003');
SELECT pg_temp.esperar_error('agregar una línea a una venta anulada (K0004)',
  $q$INSERT INTO detalle_ventas (id_venta, id_producto, cantidad)
     SELECT v.id, p.id_producto, 1 FROM v, productos p WHERE p.activo AND p.stock_actual > 0 AND p.codigo <> 'TRG-1' LIMIT 1$q$, 'K0004');

-- ---------- 5. Invariante ----------
SELECT pg_temp.afirmar('stock_actual = SUM(movimientos) para el producto de prueba',
    (SELECT stock_actual FROM productos WHERE codigo = 'TRG-1')
  = (SELECT sum(cantidad) FROM movimientos_stock m, t WHERE m.id_producto = t.prod));

\echo 'Todos los tests de triggers pasaron.'
ROLLBACK;
