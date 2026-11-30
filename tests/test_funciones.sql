-- =====================================================================
-- test_funciones.sql — Funciones de negocio y el procedure de conteo.
--
-- A diferencia de los otros tests, este HACE COMMIT (el procedure
-- controla la transacción y no puede correr dentro de un BEGIN). Por eso
-- se niega a correr sobre "kiosco": lo ejecuta tests/run_tests.sh sobre
-- una base descartable kiosco_test.
-- =====================================================================
\set ON_ERROR_STOP on
SELECT current_database() <> 'kiosco' AS base_ok \gset
\if :base_ok
\else
    \echo 'Este test hace COMMIT: ejecutarlo con tests/run_tests.sh (usa la base kiosco_test).'
    \quit
\endif
\o /dev/null
SET client_min_messages = notice;
\ir _helpers.sql

-- ---------- Datos de prueba ----------
INSERT INTO productos (codigo, nombre, id_categoria, unidad, precio_costo, precio_venta, activo)
SELECT x.codigo, x.nombre, c.id_categoria, x.unidad::unidad_medida, x.costo, x.precio, x.activo
FROM categorias c,
     (VALUES ('FN-A',    'Test A',         'unidad',  500,  1000, TRUE),
             ('FN-B',    'Test B',         'unidad',  250,   500, TRUE),
             ('FN-KG',   'Test al peso',   'kg',     6000, 10000, TRUE),
             ('FN-BAJA', 'Test dado de baja', 'unidad', 100,  200, FALSE)) AS x(codigo, nombre, unidad, costo, precio, activo)
WHERE c.nombre = 'Golosinas';

CREATE TEMP VIEW f AS
SELECT (SELECT id_empleado FROM empleados WHERE legajo = 'E001') AS ricardo,   -- administrador
       (SELECT id_empleado FROM empleados WHERE legajo = 'E002') AS silvia,    -- encargada
       (SELECT id_empleado FROM empleados WHERE legajo = 'E003') AS lucia,     -- vendedora
       (SELECT id_empleado FROM empleados WHERE legajo = 'E004') AS martin,    -- vendedor
       (SELECT id_empleado FROM empleados WHERE legajo = 'E006') AS diego,     -- inactivo
       (SELECT id_proveedor FROM proveedores ORDER BY 1 LIMIT 1)  AS prov;
CREATE TEMP VIEW stock AS
SELECT codigo, stock_actual FROM productos WHERE codigo LIKE 'FN-%';
SELECT * FROM f \gset

\echo '--- registrar_compra ---'
SELECT pg_temp.esperar_error('un vendedor no registra compras',
  $q$SELECT registrar_compra((SELECT prov FROM f), 'FN-X', '[{"codigo":"FN-A","cantidad":1,"costo_unitario":1}]', (SELECT lucia FROM f))$q$, '42501');
SELECT registrar_compra(:prov, 'FN-0001',
  '[{"codigo":"FN-A","cantidad":10,"costo_unitario":600},
    {"codigo":"FN-B","cantidad":5,"costo_unitario":300},
    {"codigo":"FN-KG","cantidad":3.5,"costo_unitario":7000}]', :silvia) AS id_compra \gset
SELECT pg_temp.afirmar('compra -> stock A=10, B=5, KG=3,5',
  (SELECT array_agg(stock_actual ORDER BY codigo) FROM stock WHERE codigo IN ('FN-A','FN-B','FN-KG')) = '{10,5,3.5}');
SELECT pg_temp.afirmar('compra -> precio_costo de A = 600 (último costo)',
  (SELECT precio_costo FROM productos WHERE codigo = 'FN-A') = 600);
SELECT pg_temp.esperar_error('el mismo comprobante dos veces',
  $q$SELECT registrar_compra((SELECT prov FROM f), 'FN-0001', '[{"codigo":"FN-A","cantidad":1,"costo_unitario":1}]', (SELECT silvia FROM f))$q$, '23505');
SELECT pg_temp.esperar_error('producto repetido en la factura',
  $q$SELECT registrar_compra((SELECT prov FROM f), 'FN-0002', '[{"codigo":"FN-A","cantidad":1,"costo_unitario":1},{"codigo":"FN-A","cantidad":2,"costo_unitario":1}]', (SELECT silvia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('producto inexistente en la compra',
  $q$SELECT registrar_compra((SELECT prov FROM f), 'FN-0003', '[{"codigo":"NO-EXISTE","cantidad":1,"costo_unitario":1}]', (SELECT silvia FROM f))$q$, '22023');

\echo '--- registrar_venta ---'
-- FN-A escaneado dos veces: se consolida en una línea de cantidad 2.
SELECT registrar_venta('[{"codigo":"FN-A","cantidad":1},{"codigo":"FN-A","cantidad":1},{"codigo":"FN-B","cantidad":3}]',
                       p_id_empleado => :lucia) AS v1 \gset
CREATE TEMP TABLE vv AS SELECT :v1::BIGINT AS v1;   -- psql no reemplaza :v1 dentro de $q$...$q$
SELECT pg_temp.afirmar('venta: FN-A repetido se consolida (2 líneas, A x2)',
  (SELECT array_agg((p.codigo, d.cantidad)::TEXT ORDER BY p.codigo) FROM detalle_ventas d JOIN productos p USING (id_producto) WHERE d.id_venta = :v1)
  = '{"(FN-A,2.000)","(FN-B,3.000)"}');
SELECT pg_temp.afirmar('venta: stock A=8, B=2',
  (SELECT array_agg(stock_actual ORDER BY codigo) FROM stock WHERE codigo IN ('FN-A','FN-B')) = '{8,2}');
SELECT pg_temp.afirmar('venta: pago único en efectivo por el total (2x1000 + 3x500 = 3500)',
  (SELECT array_agg((m.nombre, p.monto)::TEXT) FROM pagos p JOIN medios_pago m USING (id_medio_pago) WHERE p.id_venta = :v1)
  = '{"(Efectivo,3500.00)"}');
SELECT pg_temp.afirmar('venta: registrada a nombre de la vendedora',
  (SELECT id_empleado FROM ventas WHERE id_venta = :v1) = :lucia);

SELECT registrar_venta('[{"codigo":"FN-KG","cantidad":0.25}]',
                       '[{"medio":"Efectivo","monto":1000},{"medio":"tarjeta de DÉBITO"}]',
                       p_id_empleado => :lucia) AS v2 \gset
SELECT pg_temp.afirmar('pago dividido: 1000 efectivo + saldo 1500 débito (0,25 kg x 10000)',
  (SELECT array_agg(p.monto ORDER BY p.monto) FROM pagos p WHERE p.id_venta = :v2) = '{1000,1500}');

SELECT pg_temp.esperar_error('venta sin productos',
  $q$SELECT registrar_venta('[]', p_id_empleado => (SELECT lucia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('cantidad 0',
  $q$SELECT registrar_venta('[{"codigo":"FN-A","cantidad":0}]', p_id_empleado => (SELECT lucia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('producto inexistente',
  $q$SELECT registrar_venta('[{"codigo":"NO-EXISTE","cantidad":1}]', p_id_empleado => (SELECT lucia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('stock insuficiente: informa TODOS los productos',
  $q$SELECT registrar_venta('[{"codigo":"FN-A","cantidad":50},{"codigo":"FN-B","cantidad":9}]', p_id_empleado => (SELECT lucia FROM f))$q$, 'K0001');
SELECT pg_temp.esperar_error('pagos que no cuadran con el total',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]', '[{"medio":"Efectivo","monto":1}]', p_id_empleado => (SELECT lucia FROM f))$q$, 'K0005');
SELECT pg_temp.esperar_error('dos pagos sin monto',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]', '[{"medio":"Efectivo"},{"medio":"Transferencia"}]', p_id_empleado => (SELECT lucia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('medio de pago inexistente',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]', '[{"medio":"Bitcoin"}]', p_id_empleado => (SELECT lucia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('producto dado de baja',
  $q$SELECT registrar_venta('[{"codigo":"FN-BAJA","cantidad":1}]', p_id_empleado => (SELECT lucia FROM f))$q$, 'K0004');
SELECT pg_temp.esperar_error('1,5 unidades (lo frena el trigger)',
  $q$SELECT registrar_venta('[{"codigo":"FN-A","cantidad":1.5}]', p_id_empleado => (SELECT lucia FROM f))$q$, 'K0004');
SELECT pg_temp.esperar_error('cuotas con débito (lo frena el trigger)',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]', '[{"medio":"Tarjeta de débito","cuotas":3}]', p_id_empleado => (SELECT lucia FROM f))$q$, 'K0004');
SELECT pg_temp.esperar_error('conexión técnica sin indicar empleado',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]')$q$, '42501');
SELECT pg_temp.esperar_error('empleado inactivo',
  $q$SELECT registrar_venta('[{"codigo":"FN-B","cantidad":1}]', p_id_empleado => (SELECT diego FROM f))$q$, '42501');
SELECT pg_temp.afirmar('tras los rechazos el stock no cambió (A=8, B=2)',
  (SELECT array_agg(stock_actual ORDER BY codigo) FROM stock WHERE codigo IN ('FN-A','FN-B')) = '{8,2}');

\echo '--- anular_venta ---'
SELECT pg_temp.esperar_error('anular sin motivo',
  $q$SELECT anular_venta((SELECT max(id_venta) FROM ventas), '  ', (SELECT silvia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('anular una venta inexistente',
  $q$SELECT anular_venta(-1, 'x', (SELECT silvia FROM f))$q$, 'P0002');
SELECT pg_temp.esperar_error('un vendedor no anula la venta de otro',
  $q$SELECT anular_venta((SELECT v1 FROM vv), 'x', (SELECT martin FROM f))$q$, '42501');
SELECT pg_temp.esperar_error('un vendedor no anula una venta propia vieja',
  $q$SELECT anular_venta((SELECT min(id_venta) FROM ventas WHERE estado = 'confirmada' AND id_empleado = (SELECT lucia FROM f)), 'x', (SELECT lucia FROM f))$q$, '42501');

SELECT pg_temp.afirmar('la vendedora anula SU venta reciente: 2 líneas, reintegrar 3500',
  (SELECT (lineas_devueltas, importe_a_reintegrar) = (2, 3500::NUMERIC) FROM anular_venta(:v1, 'Error de cobro', :lucia)));
SELECT pg_temp.afirmar('anulación -> stock vuelve a A=10, B=5',
  (SELECT array_agg(stock_actual ORDER BY codigo) FROM stock WHERE codigo IN ('FN-A','FN-B')) = '{10,5}');
SELECT pg_temp.esperar_error('anular dos veces',
  $q$SELECT anular_venta((SELECT v1 FROM vv), 'otra vez', (SELECT silvia FROM f))$q$, 'K0003');
SELECT pg_temp.afirmar('la encargada anula una venta vieja de otro vendedor',
  (SELECT lineas_devueltas > 0 FROM anular_venta(
      (SELECT min(id_venta) FROM ventas WHERE estado = 'confirmada' AND id_empleado = :martin), 'Auditoría de caja', :silvia)));

\echo '--- ajustar_stock / registrar_conteo ---'
SELECT pg_temp.esperar_error('un vendedor no hace ajustes',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), 1, 'x', 'ajuste', (SELECT lucia FROM f))$q$, '42501');
SELECT pg_temp.afirmar('un vendedor SÍ registra una merma: A 10 -> 9',
  ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), -1, 'Se cayó', 'merma', :lucia) = 9);
SELECT pg_temp.esperar_error('merma con cantidad positiva',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), 1, 'x', 'merma', (SELECT silvia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('tipo de movimiento no permitido',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), -1, 'x', 'venta', (SELECT silvia FROM f))$q$, '22023');
SELECT pg_temp.esperar_error('ajuste sin motivo',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), 1, '', 'ajuste', (SELECT silvia FROM f))$q$, '22023');
SELECT pg_temp.afirmar('la encargada ajusta +2: A 9 -> 11',
  ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), 2, 'Mercadería en depósito', 'ajuste', :silvia) = 11);
SELECT pg_temp.esperar_error('un ajuste no puede dejar stock negativo',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), -100, 'x', 'ajuste', (SELECT silvia FROM f))$q$, 'K0001');
SELECT pg_temp.esperar_error('ajuste fraccionario de un producto por unidad',
  $q$SELECT ajustar_stock((SELECT id_producto FROM productos WHERE codigo='FN-A'), 0.5, 'x', 'ajuste', (SELECT silvia FROM f))$q$, 'K0004');
SELECT pg_temp.afirmar('conteo: "conté 7" con 11 en sistema -> diferencia -4',
  registrar_conteo((SELECT id_producto FROM productos WHERE codigo='FN-A'), 7, :silvia) = -4);
SELECT pg_temp.afirmar('conteo -> stock 7 y movimiento con el detalle en el motivo',
  (SELECT stock_actual FROM stock WHERE codigo = 'FN-A') = 7
  AND EXISTS (SELECT 1 FROM movimientos_stock m JOIN productos p USING (id_producto)
              WHERE p.codigo = 'FN-A' AND m.motivo = 'Conteo de inventario: sistema 11, contado 7'));

\echo '--- PROCEDURE aplicar_conteo_inventario ---'
SELECT pg_temp.esperar_error('CALL dentro de una transacción no puede hacer COMMIT',
  -- CALL no acepta subconsultas como argumento: el id se arma con format().
  format($q$CALL aplicar_conteo_inventario('[{"codigo":"FN-A","contado":5}]', %s)$q$, (SELECT silvia FROM f)), '2D000');
SELECT pg_temp.esperar_error('un código inválido se rechaza ANTES del primer COMMIT',
  $q$CALL aplicar_conteo_inventario('[{"codigo":"NO-EXISTE","contado":5}]', 1)$q$, '22023');
\o
CALL aplicar_conteo_inventario('[{"codigo":"FN-A","contado":5},{"codigo":"FN-B","contado":5},{"codigo":"FN-KG","contado":3}]', :silvia, 2);
\o /dev/null
SELECT pg_temp.afirmar('procedure: A=5, B=5 (sin diferencia, sin ajuste), KG=3',
  (SELECT array_agg(stock_actual ORDER BY codigo) FROM stock WHERE codigo IN ('FN-A','FN-B','FN-KG')) = '{5,5,3}');
SELECT pg_temp.afirmar('procedure: FN-B sin diferencia no genera ajuste; FN-KG sí',
  (SELECT count(*) FROM movimientos_stock m JOIN productos p USING (id_producto)
   WHERE p.codigo IN ('FN-B', 'FN-KG') AND m.motivo LIKE 'Conteo%') = 1);

\echo '--- Invariantes de toda la base ---'
SELECT pg_temp.afirmar('stock_actual = SUM(movimientos) en TODOS los productos',
  NOT EXISTS (SELECT 1 FROM productos p
              LEFT JOIN (SELECT id_producto, sum(cantidad) s FROM movimientos_stock GROUP BY 1) m USING (id_producto)
              WHERE p.stock_actual <> COALESCE(m.s, 0)));
SELECT pg_temp.afirmar('todas las ventas cuadran (pagos = total)',
  NOT EXISTS (SELECT 1 FROM ventas v
              JOIN (SELECT id_venta, sum(round(cantidad*precio_unitario,2) - descuento) t FROM detalle_ventas GROUP BY 1) d USING (id_venta)
              JOIN (SELECT id_venta, sum(monto) p FROM pagos GROUP BY 1) p USING (id_venta)
              WHERE d.t <> p.p));

\echo 'Todos los tests de funciones pasaron.'
