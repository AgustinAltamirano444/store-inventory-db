-- Graba cabecera + detalle + movimiento + pago de 1 unidad de :codigo.
-- NO toca stock_actual: cada escenario lo descuenta a su manera.
INSERT INTO ventas (id_empleado)
SELECT id_empleado FROM empleados WHERE usuario = 'vend_demo'
RETURNING id_venta \gset
INSERT INTO detalle_ventas (id_venta, id_producto, cantidad, precio_unitario, costo_unitario)
SELECT :id_venta, id_producto, 1, precio_venta, precio_costo FROM productos WHERE codigo = :'codigo';
INSERT INTO movimientos_stock (id_producto, tipo, cantidad, id_venta, id_empleado)
SELECT id_producto, 'venta', -1, :id_venta, 1 FROM productos WHERE codigo = :'codigo';
INSERT INTO pagos (id_venta, id_medio_pago, monto)
SELECT :id_venta, 1, precio_venta FROM productos WHERE codigo = :'codigo';
