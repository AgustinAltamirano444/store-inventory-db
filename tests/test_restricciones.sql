-- =====================================================================
-- test_restricciones.sql — Verifica que el esquema RECHAZA datos inválidos.
--
--   docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_restricciones.sql
--
-- Cada caso intenta una sentencia que debería fallar. Si falla con el
-- error esperado imprime OK; si se acepta, el test aborta. Todo termina
-- en ROLLBACK: no deja datos. Funciona con la base vacía o cargada.
-- =====================================================================

\set ON_ERROR_STOP on
\o /dev/null
-- \o oculta los resultados de los SELECT; los NOTICE y los \echo se siguen viendo.
SET client_min_messages = notice;
BEGIN;

-- Filas de prueba válidas. Los casos las buscan por clave natural a través
-- de vistas temporales, nunca por un ID fijo.
INSERT INTO kiosco.categorias (nombre) VALUES ('Test');
INSERT INTO kiosco.empleados (legajo, nombre, apellido, usuario, rol)
VALUES ('T001', 'Test', 'Test', 'test_user', 'vendedor');
INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta)
SELECT 'TEST-1', 'Producto test', id_categoria, 100, 150 FROM kiosco.categorias WHERE nombre = 'Test';
INSERT INTO kiosco.medios_pago (nombre) VALUES ('Medio test');
INSERT INTO kiosco.ventas (id_empleado)
SELECT id_empleado FROM kiosco.empleados WHERE legajo = 'T001';

CREATE TEMP VIEW t AS
SELECT (SELECT id_categoria  FROM kiosco.categorias  WHERE nombre = 'Test')       AS cat,
       (SELECT id_empleado   FROM kiosco.empleados   WHERE legajo = 'T001')       AS emp,
       (SELECT id_producto   FROM kiosco.productos   WHERE codigo = 'TEST-1')     AS prod,
       (SELECT id_medio_pago FROM kiosco.medios_pago WHERE nombre = 'Medio test') AS medio,
       (SELECT max(id_venta) FROM kiosco.ventas)                                  AS venta;

\ir _helpers.sql

-- 23514 check_violation · 23505 unique_violation · 23503 foreign_key_violation
SELECT pg_temp.esperar_error('precio de venta 0',
  $q$INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta) SELECT 'X1','x',cat,10,0 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('precio de costo negativo (dominio dinero)',
  $q$INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta) SELECT 'X2','x',cat,-1,10 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('código de producto duplicado',
  $q$INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta) SELECT 'TEST-1','x',cat,10,20 FROM t$q$, '23505');
SELECT pg_temp.esperar_error('nombre vacío',
  $q$INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta) SELECT 'X3','   ',cat,10,20 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('categoría inexistente',
  $q$INSERT INTO kiosco.productos (codigo, nombre, id_categoria, precio_costo, precio_venta) VALUES ('X4','x',-1,10,20)$q$, '23503');
-- Con triggers activos, la guardia (K0002) frena el UPDATE antes que el CHECK.
-- session_replication_role = replica desactiva los triggers para probar que,
-- aun así, el CHECK es la última barrera.
SELECT pg_temp.esperar_error('stock negativo (CHECK, aun sin triggers)',
  $q$SET LOCAL session_replication_role = replica;
     UPDATE kiosco.productos SET stock_actual = -1 WHERE codigo = 'TEST-1'$q$, '23514');
SELECT pg_temp.esperar_error('ID insertado a mano (GENERATED ALWAYS)',
  $q$INSERT INTO kiosco.categorias (id_categoria, nombre) VALUES (5000, 'Manual')$q$, '428C9');
SELECT pg_temp.esperar_error('CUIT con formato inválido',
  $q$INSERT INTO kiosco.proveedores (razon_social, cuit) VALUES ('Prov', '30712345678')$q$, '23514');
SELECT pg_temp.esperar_error('email inválido',
  $q$INSERT INTO kiosco.clientes (nombre, apellido, email) VALUES ('A','B','no-es-un-mail')$q$, '23514');
SELECT pg_temp.esperar_error('usuario de empleado con mayúsculas',
  $q$INSERT INTO kiosco.empleados (legajo, nombre, apellido, usuario, rol) VALUES ('T2','A','B','Ana','vendedor')$q$, '23514');
SELECT pg_temp.esperar_error('cantidad vendida 0',
  $q$INSERT INTO kiosco.detalle_ventas (id_venta, id_producto, cantidad, precio_unitario, costo_unitario) SELECT venta, prod, 0, 150, 100 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('descuento mayor que la línea',
  $q$INSERT INTO kiosco.detalle_ventas (id_venta, id_producto, cantidad, precio_unitario, costo_unitario, descuento) SELECT venta, prod, 2, 150, 100, 301 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('venta anulada sin motivo',
  $q$UPDATE kiosco.ventas SET estado='anulada', anulada_en=now(), anulada_por=(SELECT emp FROM t) WHERE id_venta=(SELECT venta FROM t)$q$, '23514');
SELECT pg_temp.esperar_error('venta confirmada con fecha de anulación',
  $q$UPDATE kiosco.ventas SET anulada_en=now() WHERE id_venta=(SELECT venta FROM t)$q$, '23514');
SELECT pg_temp.esperar_error('merma que suma stock',
  $q$INSERT INTO kiosco.movimientos_stock (id_producto, tipo, cantidad, id_empleado, motivo) SELECT prod,'merma',5,emp,'rotura' FROM t$q$, '23514');
SELECT pg_temp.esperar_error('movimiento de venta sin id_venta',
  $q$INSERT INTO kiosco.movimientos_stock (id_producto, tipo, cantidad, id_empleado) SELECT prod,'venta',-1,emp FROM t$q$, '23514');
SELECT pg_temp.esperar_error('ajuste sin motivo',
  $q$INSERT INTO kiosco.movimientos_stock (id_producto, tipo, cantidad, id_empleado) SELECT prod,'ajuste',3,emp FROM t$q$, '23514');
SELECT pg_temp.esperar_error('pago en 0 cuotas',
  $q$INSERT INTO kiosco.pagos (id_venta, id_medio_pago, monto, cuotas) SELECT venta, medio, 100, 0 FROM t$q$, '23514');
SELECT pg_temp.esperar_error('borrar una categoría con productos',
  $q$DELETE FROM kiosco.categorias WHERE id_categoria = (SELECT cat FROM t)$q$, '23503');

\echo 'Todos los casos de restricciones pasaron.'
ROLLBACK;
