-- =====================================================================
-- 02_stock.sql — El núcleo: UN SOLO lugar modifica productos.stock_actual.
--
--   venta / compra / anulación / ajuste / merma
--        └─> INSERT en movimientos_stock
--               └─> trg_movimiento_aplicar: stock_actual += cantidad
--
-- Así "stock_actual = SUM(movimientos)" se cumple POR CONSTRUCCIÓN, sea
-- cual sea el origen del cambio, y el bloqueo de stock negativo vive en
-- un único lugar.
--
-- Códigos de error propios (SQLSTATE clase K0, libre en PostgreSQL),
-- para que la aplicación distinga cada caso sin parsear mensajes:
--   K0001 stock insuficiente            K0004 regla de negocio de venta/pago
--   K0002 stock modificado sin movimiento  K0005 venta descuadrada (al COMMIT)
--   K0003 registro inmutable
-- =====================================================================

CREATE FUNCTION kiosco.fn_movimiento_aplicar() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
DECLARE
    v_nombre TEXT;
    v_stock  NUMERIC;
BEGIN
    -- UPDATE condicional y RELATIVO (escenario 3 de la etapa 4):
    --  * stock_actual + cantidad, nunca un valor calculado afuera;
    --  * si otra transacción tiene la fila, espera y RE-EVALÚA el WHERE.
    -- Es correcto con o sin el FOR UPDATE previo de registrar_venta().
    UPDATE productos
    SET stock_actual = stock_actual + NEW.cantidad
    WHERE id_producto = NEW.id_producto
      AND stock_actual + NEW.cantidad >= 0;

    IF NOT FOUND THEN
        SELECT nombre, stock_actual INTO v_nombre, v_stock
        FROM productos WHERE id_producto = NEW.id_producto;
        RAISE EXCEPTION 'Stock insuficiente para "%": disponible %, se intentó descontar %',
                        v_nombre, trim_scale(v_stock), trim_scale(-NEW.cantidad)
            USING ERRCODE = 'K0001',
                  HINT    = 'Registre una compra o un ajuste de stock antes de vender.';
    END IF;

    RETURN NULL;
END $$;

-- AFTER: primero se validan los CHECK del movimiento (signo según tipo,
-- referencias, motivo); recién si el movimiento es válido se aplica.
CREATE TRIGGER trg_movimiento_aplicar
AFTER INSERT ON kiosco.movimientos_stock
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_movimiento_aplicar();

-- ---------------------------------------------------------------------
-- Guardia de productos.
--  * Nadie modifica stock_actual directo: solo trg_movimiento_aplicar.
--    pg_trigger_depth() = 1 significa "UPDATE escrito por un usuario";
--    desde el trigger de movimientos la profundidad es 2.
--    (Es una protección contra ERRORES de programación. La protección de
--    SEGURIDAD son los permisos por columna de la etapa 10.)
--  * Un producto nace con stock 0: el stock inicial entra con una compra.
--  * actualizado_en se mantiene solo, cuando cambian los DATOS del
--    producto (no en cada venta).
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_productos_guardia() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF TG_OP = 'INSERT' THEN
        IF NEW.stock_actual <> 0 THEN
            RAISE EXCEPTION 'Un producto nuevo no puede tener stock (se indicó %)', trim_scale(NEW.stock_actual)
                USING ERRCODE = 'K0002',
                      HINT    = 'El stock inicial se carga registrando una compra o con ajustar_stock().';
        END IF;
        RETURN NEW;
    END IF;

    IF NEW.stock_actual IS DISTINCT FROM OLD.stock_actual AND pg_trigger_depth() < 2 THEN
        RAISE EXCEPTION 'stock_actual no se modifica directamente (producto %)', OLD.id_producto
            USING ERRCODE = 'K0002',
                  HINT    = 'Use ajustar_stock(), o registre una compra o una venta.';
    END IF;

    IF (NEW.codigo, NEW.nombre, NEW.id_categoria, NEW.unidad, NEW.precio_costo,
        NEW.precio_venta, NEW.stock_minimo, NEW.activo)
       IS DISTINCT FROM
       (OLD.codigo, OLD.nombre, OLD.id_categoria, OLD.unidad, OLD.precio_costo,
        OLD.precio_venta, OLD.stock_minimo, OLD.activo) THEN
        NEW.actualizado_en := now();
    END IF;

    RETURN NEW;
END $$;

CREATE TRIGGER trg_productos_guardia
BEFORE INSERT OR UPDATE ON kiosco.productos
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_productos_guardia();
