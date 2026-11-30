-- =====================================================================
-- 03_ventas.sql — Triggers de ventas, detalle y pagos.
-- =====================================================================

-- ---------------------------------------------------------------------
-- detalle_ventas BEFORE INSERT: valida y completa la línea.
--  * No se agregan líneas a una venta anulada.
--  * No se vende un producto dado de baja.
--  * Un producto "por unidad" no se vende en fracciones.
--  * Si no se indican precio y costo, toma los VIGENTES (snapshot).
-- Un BEFORE trigger puede modificar NEW: los NOT NULL y los CHECK de la
-- tabla se validan DESPUÉS, sobre la fila ya completada.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_detalle_venta_validar() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_estado kiosco.estado_venta;
    p        kiosco.productos%ROWTYPE;
BEGIN
    SELECT estado INTO v_estado FROM kiosco.ventas WHERE id_venta = NEW.id_venta;
    IF FOUND AND v_estado <> 'confirmada' THEN
        RAISE EXCEPTION 'La venta % está anulada: no admite líneas nuevas', NEW.id_venta
            USING ERRCODE = 'K0004';
    END IF;

    SELECT * INTO p FROM kiosco.productos WHERE id_producto = NEW.id_producto;
    IF NOT FOUND THEN
        RETURN NEW;                  -- que lo rechace la FK, con su mensaje estándar
    END IF;

    IF NOT p.activo THEN
        RAISE EXCEPTION 'El producto "%" está dado de baja', p.nombre
            USING ERRCODE = 'K0004';
    END IF;

    IF p.unidad = 'unidad' AND NEW.cantidad <> trunc(NEW.cantidad) THEN
        RAISE EXCEPTION '"%" se vende por unidad: la cantidad debe ser entera (se indicó %)',
                        p.nombre, trim_scale(NEW.cantidad)
            USING ERRCODE = 'K0004';
    END IF;

    NEW.precio_unitario := COALESCE(NEW.precio_unitario, p.precio_venta);
    NEW.costo_unitario  := COALESCE(NEW.costo_unitario,  p.precio_costo);
    RETURN NEW;
END $$;

CREATE TRIGGER trg_detalle_venta_validar
BEFORE INSERT ON kiosco.detalle_ventas
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_detalle_venta_validar();

-- ---------------------------------------------------------------------
-- detalle_ventas AFTER INSERT: genera la salida de stock.
-- El descuento real (y el bloqueo si no alcanza) lo hace
-- trg_movimiento_aplicar al insertarse este movimiento.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_detalle_venta_movimiento() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
BEGIN
    INSERT INTO movimientos_stock (id_producto, fecha_hora, tipo, cantidad, id_venta, id_empleado)
    SELECT NEW.id_producto, v.fecha_hora, 'venta', -NEW.cantidad, NEW.id_venta, v.id_empleado
    FROM ventas v
    WHERE v.id_venta = NEW.id_venta;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_detalle_venta_movimiento
AFTER INSERT ON kiosco.detalle_ventas
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_detalle_venta_movimiento();

-- ---------------------------------------------------------------------
-- ventas BEFORE UPDATE: lo único que se puede hacer con una venta es
-- anularla (confirmada -> anulada), una sola vez.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_ventas_guardia() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.estado = 'anulada' THEN
        RAISE EXCEPTION 'La venta % ya está anulada', OLD.id_venta
            USING ERRCODE = 'K0003';
    END IF;

    IF (NEW.id_venta, NEW.fecha_hora, NEW.id_cliente, NEW.id_empleado)
       IS DISTINCT FROM (OLD.id_venta, OLD.fecha_hora, OLD.id_cliente, OLD.id_empleado) THEN
        RAISE EXCEPTION 'Los datos de la venta % no se modifican', OLD.id_venta
            USING ERRCODE = 'K0003',
                  HINT    = 'Anule la venta y registre una nueva.';
    END IF;

    RETURN NEW;   -- los CHECK de la tabla validan que la anulación esté completa
END $$;

CREATE TRIGGER trg_ventas_guardia
BEFORE UPDATE ON kiosco.ventas
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_ventas_guardia();

-- ---------------------------------------------------------------------
-- ventas AFTER UPDATE: al anular, DEVUELVE el stock de cada línea con un
-- movimiento 'anulacion_venta'. Al estar en un trigger, ningún camino
-- puede anular una venta sin devolver la mercadería.
-- ORDER BY id_producto: mismo orden de bloqueo que registrar_venta()
-- (evita deadlocks, ver docs/02).
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_venta_anulada_devolver_stock() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
BEGIN
    INSERT INTO movimientos_stock (id_producto, fecha_hora, tipo, cantidad, id_venta, id_empleado, motivo)
    SELECT d.id_producto, NEW.anulada_en, 'anulacion_venta', d.cantidad, NEW.id_venta,
           NEW.anulada_por, 'Anulación: ' || NEW.motivo_anulacion
    FROM detalle_ventas d
    WHERE d.id_venta = NEW.id_venta
    ORDER BY d.id_producto;
    RETURN NULL;
END $$;

CREATE TRIGGER trg_venta_anulada_devolver_stock
AFTER UPDATE OF estado ON kiosco.ventas
FOR EACH ROW
WHEN (OLD.estado = 'confirmada' AND NEW.estado = 'anulada')
EXECUTE FUNCTION kiosco.fn_venta_anulada_devolver_stock();

-- ---------------------------------------------------------------------
-- pagos BEFORE INSERT: medio activo, cuotas solo si el medio las admite,
-- y no se cobra una venta anulada.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_pago_validar() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    m kiosco.medios_pago%ROWTYPE;
BEGIN
    IF EXISTS (SELECT 1 FROM kiosco.ventas WHERE id_venta = NEW.id_venta AND estado = 'anulada') THEN
        RAISE EXCEPTION 'La venta % está anulada: no admite pagos', NEW.id_venta USING ERRCODE = 'K0004';
    END IF;

    SELECT * INTO m FROM kiosco.medios_pago WHERE id_medio_pago = NEW.id_medio_pago;
    IF FOUND AND NOT m.activo THEN
        RAISE EXCEPTION 'El medio de pago "%" no está habilitado', m.nombre USING ERRCODE = 'K0004';
    END IF;
    IF FOUND AND NEW.cuotas > 1 AND NOT m.permite_cuotas THEN
        RAISE EXCEPTION '"%" no admite pago en cuotas (se indicaron %)', m.nombre, NEW.cuotas
            USING ERRCODE = 'K0004';
    END IF;
    RETURN NEW;
END $$;

CREATE TRIGGER trg_pago_validar
BEFORE INSERT ON kiosco.pagos
FOR EACH ROW EXECUTE FUNCTION kiosco.fn_pago_validar();

-- ---------------------------------------------------------------------
-- CONSTRAINT TRIGGER DIFERIDO: al hacer COMMIT, cada venta tocada en la
-- transacción debe tener al menos una línea y pagos que sumen EXACTAMENTE
-- su total.
--
-- ¿Por qué diferido? Una venta se arma en varias sentencias (cabecera,
-- líneas, pagos): a mitad de camino SIEMPRE está "descuadrada". La regla
-- solo tiene sentido al final de la transacción. INITIALLY DEFERRED hace
-- que se verifique en el COMMIT (o antes, con SET CONSTRAINTS ... IMMEDIATE).
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_venta_cuadra() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
DECLARE
    v_lineas INT;
    v_total  NUMERIC;
    v_pagado NUMERIC;
BEGIN
    SELECT count(*), COALESCE(sum(round(cantidad * precio_unitario, 2) - descuento), 0)
      INTO v_lineas, v_total
    FROM kiosco.detalle_ventas WHERE id_venta = NEW.id_venta;

    SELECT COALESCE(sum(monto), 0) INTO v_pagado
    FROM kiosco.pagos WHERE id_venta = NEW.id_venta;

    IF v_lineas = 0 THEN
        RAISE EXCEPTION 'La venta % no tiene líneas', NEW.id_venta USING ERRCODE = 'K0005';
    END IF;
    IF v_pagado <> v_total THEN
        RAISE EXCEPTION 'La venta % no cuadra: total $%, pagado $%', NEW.id_venta, v_total, v_pagado
            USING ERRCODE = 'K0005';
    END IF;
    RETURN NULL;
END $$;

CREATE CONSTRAINT TRIGGER trg_venta_cuadra AFTER INSERT ON kiosco.ventas
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION kiosco.fn_venta_cuadra();
CREATE CONSTRAINT TRIGGER trg_venta_cuadra AFTER INSERT ON kiosco.detalle_ventas
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION kiosco.fn_venta_cuadra();
CREATE CONSTRAINT TRIGGER trg_venta_cuadra AFTER INSERT ON kiosco.pagos
    DEFERRABLE INITIALLY DEFERRED FOR EACH ROW EXECUTE FUNCTION kiosco.fn_venta_cuadra();
