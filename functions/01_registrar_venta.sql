-- =====================================================================
-- 01_registrar_venta.sql
--
--   SELECT kiosco.registrar_venta(
--       '[{"codigo": "7790001047292", "cantidad": 2},
--         {"id_producto": 15, "cantidad": 1, "descuento": 100}]',
--       '[{"medio": "Efectivo", "monto": 2000}, {"medio": "Tarjeta de débito"}]',
--       p_id_cliente => 12);
--
-- Devuelve el id de la venta. Un pago sin "monto" se completa con el saldo
-- (lo normal: un único pago por el total, que es el valor por defecto).
--
-- FUNCTION y no PROCEDURE: necesitamos DEVOLVER el id_venta y queremos que
-- la venta forme parte de la transacción de quien llama (que decide el
-- COMMIT). Un PROCEDURE sirve cuando hace falta controlar la transacción
-- desde adentro (COMMIT por lotes): ver aplicar_conteo_inventario().
-- =====================================================================

-- Normaliza los ítems: resuelve código -> id y SUMA los productos repetidos
-- (escanear dos veces el mismo alfajor = una línea con cantidad 2).
-- Los no encontrados vuelven con id_producto NULL y su referencia original.
CREATE FUNCTION kiosco._items_venta(p_items JSONB)
RETURNS TABLE (ref TEXT, id_producto INT, cantidad NUMERIC, descuento NUMERIC)
LANGUAGE sql STABLE SET search_path = kiosco, pg_temp AS $$
    SELECT min(COALESCE(x.codigo, x.id_producto::TEXT)),
           p.id_producto,
           sum(x.cantidad),
           sum(COALESCE(x.descuento, 0))
    FROM jsonb_to_recordset(p_items) AS x(codigo TEXT, id_producto INT, cantidad NUMERIC, descuento NUMERIC)
    LEFT JOIN productos p
           ON p.id_producto = COALESCE(x.id_producto,
                                       (SELECT q.id_producto FROM productos q WHERE q.codigo = x.codigo))
    GROUP BY p.id_producto,
             CASE WHEN p.id_producto IS NULL THEN COALESCE(x.codigo, x.id_producto::TEXT) END
$$;

CREATE FUNCTION kiosco.registrar_venta(
    p_items       JSONB,
    p_pagos       JSONB DEFAULT '[{"medio": "Efectivo"}]',
    p_id_cliente  INT   DEFAULT NULL,
    p_id_empleado INT   DEFAULT NULL
) RETURNS BIGINT
LANGUAGE plpgsql
SECURITY DEFINER                       -- etapa 10: el vendedor solo tiene EXECUTE, no INSERT directo
SET search_path = kiosco, pg_temp
SET lock_timeout = '5s'                -- si otra caja retiene un producto, error en 5 s (no pantalla congelada)
AS $$
DECLARE
    v_emp        empleados;
    v_id_venta   BIGINT;
    v_lista      TEXT;
    v_total      NUMERIC;
    v_pagado     NUMERIC;
    v_sin_monto  INT;
BEGIN
    v_emp := _operador(p_id_empleado);

    -- 1. Forma de la entrada ------------------------------------------
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'La venta debe tener al menos un producto' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF EXISTS (SELECT 1
               FROM jsonb_to_recordset(p_items) AS x(codigo TEXT, id_producto INT, cantidad NUMERIC, descuento NUMERIC)
               WHERE (x.codigo IS NULL AND x.id_producto IS NULL)
                  OR x.cantidad IS NULL OR x.cantidad <= 0 OR x.descuento < 0) THEN
        RAISE EXCEPTION 'Cada producto necesita "codigo" o "id_producto" y una "cantidad" mayor a 0'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF p_pagos IS NULL OR jsonb_typeof(p_pagos) <> 'array' OR jsonb_array_length(p_pagos) = 0 THEN
        RAISE EXCEPTION 'La venta debe tener al menos un pago' USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT string_agg(ref, ', ') INTO v_lista FROM _items_venta(p_items) WHERE id_producto IS NULL;
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Productos inexistentes: %', v_lista USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT string_agg(x.medio, ', ') INTO v_lista
    FROM jsonb_to_recordset(p_pagos) AS x(medio TEXT)
    WHERE NOT EXISTS (SELECT 1 FROM medios_pago m WHERE lower(m.nombre) = lower(x.medio));
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Medios de pago inexistentes: %', v_lista USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- 2. Bloquear los productos, SIEMPRE en orden de id (sin deadlocks) --
    PERFORM 1
    FROM productos p
    WHERE p.id_producto IN (SELECT i.id_producto FROM _items_venta(p_items) i)
    ORDER BY p.id_producto
    FOR UPDATE;

    -- 3. Validar con los datos ya bloqueados, informando TODO junto ----
    --    (el trigger frenaría en el primer producto; acá la cajera ve
    --    la lista completa de una vez).
    SELECT string_agg(format('"%s"', p.nombre), ', ' ORDER BY p.nombre) INTO v_lista
    FROM _items_venta(p_items) i JOIN productos p USING (id_producto)
    WHERE NOT p.activo;
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Productos dados de baja: %', v_lista USING ERRCODE = 'K0004';
    END IF;

    SELECT string_agg(format('"%s" (disponible %s, pedido %s)',
                             p.nombre, trim_scale(p.stock_actual), trim_scale(i.cantidad)),
                      '; ' ORDER BY p.nombre) INTO v_lista
    FROM _items_venta(p_items) i JOIN productos p USING (id_producto)
    WHERE p.stock_actual < i.cantidad;
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Stock insuficiente: %', v_lista USING ERRCODE = 'K0001';
    END IF;

    -- 4. Cabecera y líneas. Los triggers completan precio/costo vigentes,
    --    generan los movimientos y descuentan el stock.
    INSERT INTO ventas (id_cliente, id_empleado)
    VALUES (p_id_cliente, v_emp.id_empleado)
    RETURNING id_venta INTO v_id_venta;

    INSERT INTO detalle_ventas (id_venta, id_producto, cantidad, descuento)
    SELECT v_id_venta, i.id_producto, i.cantidad, i.descuento
    FROM _items_venta(p_items) i
    ORDER BY i.id_producto;

    SELECT sum(round(cantidad * precio_unitario, 2) - descuento) INTO v_total
    FROM detalle_ventas WHERE id_venta = v_id_venta;

    -- 5. Pagos. Uno puede omitir el monto: se completa con el saldo.
    SELECT count(*) FILTER (WHERE x.monto IS NULL), COALESCE(sum(x.monto), 0)
      INTO v_sin_monto, v_pagado
    FROM jsonb_to_recordset(p_pagos) AS x(monto NUMERIC);

    IF v_sin_monto > 1 THEN
        RAISE EXCEPTION 'Solo un pago puede omitir el monto (se completa con el saldo)'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF (v_sin_monto = 0 AND v_pagado <> v_total) OR (v_sin_monto = 1 AND v_pagado >= v_total) THEN
        RAISE EXCEPTION 'Los pagos ($%) no coinciden con el total de la venta ($%)',
                        v_pagado, v_total
            USING ERRCODE = 'K0005';
    END IF;

    INSERT INTO pagos (id_venta, id_medio_pago, monto, cuotas, referencia)
    SELECT v_id_venta, m.id_medio_pago,
           COALESCE(x.monto, v_total - v_pagado), COALESCE(x.cuotas, 1), x.referencia
    FROM jsonb_to_recordset(p_pagos) AS x(medio TEXT, monto NUMERIC, cuotas INT, referencia TEXT)
    JOIN medios_pago m ON lower(m.nombre) = lower(x.medio);

    RETURN v_id_venta;
END $$;
