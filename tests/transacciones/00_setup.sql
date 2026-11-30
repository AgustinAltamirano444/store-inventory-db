-- =====================================================================
-- 00_setup.sql — Base de demo descartable (kiosco_demo): esquema + datos mínimos.
-- Las demos hacen COMMIT de verdad (si no, no habría concurrencia que mostrar),
-- así que corren aparte para no alterar los datos reproducibles de "kiosco".
-- =====================================================================
\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = warning;

\ir ../../schema/00_reset.sql
\ir ../../schema/01_tipos_dominios.sql
\ir ../../schema/02_tablas.sql
\ir ../../schema/03_indices_base.sql

INSERT INTO categorias (nombre) VALUES ('Demo');
INSERT INTO proveedores (razon_social, cuit) VALUES ('Proveedor demo', '30-00000000-0');
INSERT INTO medios_pago (nombre) VALUES ('Efectivo');
INSERT INTO empleados (legajo, nombre, apellido, usuario, rol)
VALUES ('D001', 'Vendedor', 'Demo', 'vend_demo', 'vendedor');

INSERT INTO productos (codigo, nombre, id_categoria, precio_costo, precio_venta)
SELECT x.codigo, x.nombre, 1, x.costo, x.precio
FROM (VALUES ('DEMO-GASEOSA', 'Gaseosa cola 500 ml', 1000, 1500),
             ('DEMO-ALFAJOR', 'Alfajor triple',       950, 1500),
             ('DEMO-C1', 'Último alfajor (escenario 1)', 950, 1500),
             ('DEMO-C2', 'Último alfajor (escenario 2)', 950, 1500),
             ('DEMO-C3', 'Último alfajor (escenario 3)', 950, 1500),
             ('DEMO-C4', 'Último alfajor (escenario 4)', 950, 1500)) AS x(codigo, nombre, costo, precio);

-- El stock inicial entra por una compra con sus movimientos, como siempre:
-- así se mantiene stock_actual = SUM(movimientos) y se puede verificar al final.
INSERT INTO compras (id_proveedor, id_empleado, nro_comprobante) VALUES (1, 1, 'A-0001-00000001');
INSERT INTO detalle_compras (id_compra, id_producto, cantidad, costo_unitario)
SELECT 1, id_producto,
       CASE codigo WHEN 'DEMO-GASEOSA' THEN 10 WHEN 'DEMO-ALFAJOR' THEN 5 ELSE 1 END,
       precio_costo
FROM productos;
INSERT INTO movimientos_stock (id_producto, tipo, cantidad, id_compra, id_empleado)
SELECT id_producto, 'compra', cantidad, id_compra, 1 FROM detalle_compras;
UPDATE productos p SET stock_actual = d.cantidad
FROM detalle_compras d WHERE d.id_producto = p.id_producto;
