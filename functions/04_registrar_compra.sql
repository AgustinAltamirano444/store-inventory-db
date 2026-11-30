-- =====================================================================
-- 04_registrar_compra.sql
--
--   SELECT kiosco.registrar_compra(1, 'A-0001-00012345',
--       '[{"codigo": "7790001047292", "cantidad": 24, "costo_unitario": 1050}]');
--
-- El ingreso de stock y la actualización del costo los hace el trigger
-- de detalle_compras (etapa 5). Devuelve el id de la compra.
-- =====================================================================

-- Resuelve código -> id. A diferencia de las ventas NO suma repetidos: en
-- una factura, el mismo producto dos veces (quizás a costos distintos) es
-- un error de carga y se rechaza.
CREATE FUNCTION kiosco._items_compra(p_items JSONB)
RETURNS TABLE (ref TEXT, id_producto INT, cantidad NUMERIC, costo_unitario NUMERIC)
LANGUAGE sql STABLE SET search_path = kiosco, pg_temp AS $$
    SELECT COALESCE(x.codigo, x.id_producto::TEXT), p.id_producto, x.cantidad, x.costo_unitario
    FROM jsonb_to_recordset(p_items) AS x(codigo TEXT, id_producto INT, cantidad NUMERIC, costo_unitario NUMERIC)
    LEFT JOIN productos p
           ON p.id_producto = COALESCE(x.id_producto,
                                       (SELECT q.id_producto FROM productos q WHERE q.codigo = x.codigo))
$$;

CREATE FUNCTION kiosco.registrar_compra(
    p_id_proveedor    INT,
    p_nro_comprobante TEXT,
    p_items           JSONB,
    p_id_empleado     INT DEFAULT NULL
) RETURNS INT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosco, pg_temp
SET lock_timeout = '5s'
AS $$
DECLARE
    v_emp       empleados;
    v_id_compra INT;
    v_lista     TEXT;
BEGIN
    v_emp := _operador(p_id_empleado);

    IF v_emp.rol = 'vendedor' THEN
        RAISE EXCEPTION 'Solo un encargado o administrador puede registrar compras'
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    IF NOT EXISTS (SELECT 1 FROM proveedores WHERE id_proveedor = p_id_proveedor AND activo) THEN
        RAISE EXCEPTION 'El proveedor % no existe o está inactivo', p_id_proveedor
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF EXISTS (SELECT 1 FROM compras WHERE id_proveedor = p_id_proveedor AND nro_comprobante = p_nro_comprobante) THEN
        RAISE EXCEPTION 'El comprobante % de este proveedor ya fue cargado', p_nro_comprobante
            USING ERRCODE = 'unique_violation',
                  HINT    = 'Cargarlo de nuevo duplicaría el stock.';
    END IF;
    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'La compra debe tener al menos un producto' USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- Validar todo junto.
    SELECT string_agg(ref, ', ') INTO v_lista FROM _items_compra(p_items) WHERE id_producto IS NULL;
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Productos inexistentes: %', v_lista USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF EXISTS (SELECT 1 FROM _items_compra(p_items)
               WHERE cantidad IS NULL OR cantidad <= 0 OR costo_unitario IS NULL OR costo_unitario < 0) THEN
        RAISE EXCEPTION 'Cada producto necesita "cantidad" > 0 y "costo_unitario" >= 0'
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    SELECT string_agg(DISTINCT ref, ', ') INTO v_lista
    FROM (SELECT ref, count(*) OVER (PARTITION BY id_producto) AS n FROM _items_compra(p_items)) d WHERE n > 1;
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Productos repetidos en la compra: %', v_lista USING ERRCODE = 'invalid_parameter_value';
    END IF;

    INSERT INTO compras (id_proveedor, id_empleado, nro_comprobante)
    VALUES (p_id_proveedor, v_emp.id_empleado, p_nro_comprobante)
    RETURNING id_compra INTO v_id_compra;

    -- Ordenado por id: los triggers bloquean productos en el mismo orden
    -- que registrar_venta() (sin deadlocks entre compras y ventas).
    INSERT INTO detalle_compras (id_compra, id_producto, cantidad, costo_unitario)
    SELECT v_id_compra, id_producto, cantidad, costo_unitario
    FROM _items_compra(p_items)
    ORDER BY id_producto;

    RETURN v_id_compra;
END $$;
