-- =====================================================================
-- _registrar_venta.sql — Registra el pedido de la tabla temporal "pedido"
-- (codigo, cantidad) como UNA transacción. Variable de entrada: :medio.
--
-- Es la versión "a mano" de lo que en la etapa 6 encapsula registrar_venta()
-- y en la etapa 5 automatizan los triggers. Verla paso a paso explica por
-- qué después conviene encapsularla.
-- =====================================================================

BEGIN;   -- nivel por defecto: READ COMMITTED

-- 1. BLOQUEAR las filas de los productos del pedido.
--    Hasta el COMMIT/ROLLBACK, ninguna otra transacción puede modificarlas
--    ni bloquearlas: la validación del paso 2 sigue siendo cierta en el paso 4.
--    ORDER BY id_producto: todas las ventas bloquean en el MISMO orden, así
--    dos tickets con los mismos productos nunca se esperan en círculo (deadlock).
SELECT p.id_producto
FROM productos p
JOIN pedido x USING (codigo)
ORDER BY p.id_producto
FOR UPDATE OF p \g /dev/null

-- 2. VALIDAR: todos los productos existen, están activos y tienen stock.
SELECT COALESCE(count(p.id_producto) = (SELECT count(*) FROM pedido)
                AND bool_and(p.activo AND p.stock_actual >= x.cantidad), FALSE) AS ok
FROM pedido x
LEFT JOIN productos p USING (codigo) \gset

\if :ok
    -- 3. Cabecera.
    INSERT INTO ventas (id_empleado)
    SELECT id_empleado FROM empleados WHERE usuario = 'vend_demo'
    RETURNING id_venta \gset

    -- 4. Detalle, con el precio y el costo VIGENTES (snapshot histórico).
    INSERT INTO detalle_ventas (id_venta, id_producto, cantidad, precio_unitario, costo_unitario)
    SELECT :id_venta, p.id_producto, x.cantidad, p.precio_venta, p.precio_costo
    FROM pedido x JOIN productos p USING (codigo);

    -- 5. Descontar stock (relativo: stock - cantidad, nunca un valor calculado afuera).
    UPDATE productos p
    SET stock_actual = p.stock_actual - x.cantidad, actualizado_en = now()
    FROM pedido x
    WHERE x.codigo = p.codigo;

    -- 6. Historial.
    INSERT INTO movimientos_stock (id_producto, tipo, cantidad, id_venta, id_empleado)
    SELECT d.id_producto, 'venta', -d.cantidad, d.id_venta, v.id_empleado
    FROM detalle_ventas d JOIN ventas v USING (id_venta)
    WHERE d.id_venta = :id_venta;

    -- 7. Pago por el total exacto.
    INSERT INTO pagos (id_venta, id_medio_pago, monto)
    SELECT :id_venta, m.id_medio_pago, sum(round(d.cantidad * d.precio_unitario, 2) - d.descuento)
    FROM detalle_ventas d CROSS JOIN medios_pago m
    WHERE d.id_venta = :id_venta AND m.nombre = :'medio'
    GROUP BY m.id_medio_pago;

    COMMIT;
    \echo '   -> COMMIT: venta' :id_venta 'registrada (cabecera + detalle + stock + movimientos + pago).'
\else
    ROLLBACK;
    \echo '   -> ROLLBACK: stock insuficiente o producto inválido. No se grabó NADA.'
\endif
