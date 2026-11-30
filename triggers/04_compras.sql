-- =====================================================================
-- 04_compras.sql — Una línea de compra ingresa stock y actualiza el costo.
-- =====================================================================

CREATE FUNCTION kiosco.fn_detalle_compra_ingresar() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
BEGIN
    -- Entrada de stock: la suma la hace trg_movimiento_aplicar.
    INSERT INTO movimientos_stock (id_producto, fecha_hora, tipo, cantidad, id_compra, id_empleado)
    SELECT NEW.id_producto, c.fecha_hora, 'compra', NEW.cantidad, NEW.id_compra, c.id_empleado
    FROM compras c
    WHERE c.id_compra = NEW.id_compra;

    -- Política de costo: último costo de compra (docs/01 §2.4).
    -- El cambio queda en auditoría (trg_auditoria de productos).
    UPDATE productos
    SET precio_costo = NEW.costo_unitario
    WHERE id_producto = NEW.id_producto
      AND precio_costo IS DISTINCT FROM NEW.costo_unitario;

    RETURN NULL;
END $$;

CREATE TRIGGER trg_detalle_compra_ingresar
AFTER INSERT ON kiosco.detalle_compras
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_detalle_compra_ingresar();
