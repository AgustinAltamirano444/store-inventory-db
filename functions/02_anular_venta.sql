-- =====================================================================
-- 02_anular_venta.sql
--
--   SELECT * FROM kiosco.anular_venta(1234, 'El cliente desistió de la compra');
--
-- La devolución del stock la hace el trigger trg_venta_anulada_devolver_stock
-- (etapa 5): esta función decide QUIÉN puede anular y deja constancia.
--
-- Regla de permisos (realista para una caja):
--   * encargado / administrador: cualquier venta, en cualquier momento;
--   * vendedor: solo SUS ventas y dentro de los 15 minutos (el típico
--     "me equivoqué al cobrar"). Fuera de eso, necesita a un encargado.
--
-- Devuelve cuántas líneas se revirtieron y cuánto hay que reintegrar.
-- =====================================================================

CREATE FUNCTION kiosco.anular_venta(
    p_id_venta    BIGINT,
    p_motivo      TEXT,
    p_id_empleado INT DEFAULT NULL
) RETURNS TABLE (lineas_devueltas INT, importe_a_reintegrar NUMERIC)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosco, pg_temp
SET lock_timeout = '5s'
AS $$
DECLARE
    c_minutos_vendedor CONSTANT INT := 15;
    v_emp  empleados;
    v      ventas;
BEGIN
    v_emp := _operador(p_id_empleado);

    IF COALESCE(btrim(p_motivo), '') = '' THEN
        RAISE EXCEPTION 'Indique el motivo de la anulación' USING ERRCODE = 'invalid_parameter_value';
    END IF;

    -- Bloquea la venta: dos anulaciones simultáneas de la misma venta se
    -- serializan y la segunda ve estado = 'anulada'.
    SELECT * INTO v FROM ventas WHERE id_venta = p_id_venta FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'La venta % no existe', p_id_venta USING ERRCODE = 'no_data_found';
    END IF;
    IF v.estado = 'anulada' THEN
        RAISE EXCEPTION 'La venta % ya fue anulada el %', p_id_venta, to_char(v.anulada_en, 'DD/MM/YYYY HH24:MI')
            USING ERRCODE = 'K0003';
    END IF;

    IF v_emp.rol = 'vendedor'
       AND NOT (v.id_empleado = v_emp.id_empleado
                AND now() - v.fecha_hora <= make_interval(mins => c_minutos_vendedor)) THEN
        RAISE EXCEPTION 'Un vendedor solo puede anular sus propias ventas dentro de los % minutos', c_minutos_vendedor
            USING ERRCODE = 'insufficient_privilege',
                  HINT    = 'Pida la anulación a un encargado.';
    END IF;

    UPDATE ventas
    SET estado           = 'anulada',
        anulada_en       = now(),
        anulada_por      = v_emp.id_empleado,
        motivo_anulacion = btrim(p_motivo)
    WHERE id_venta = p_id_venta;          -- -> trigger: devuelve el stock

    RETURN QUERY
    SELECT (SELECT count(*)::INT FROM detalle_ventas WHERE id_venta = p_id_venta),
           (SELECT COALESCE(sum(monto), 0) FROM pagos WHERE id_venta = p_id_venta);
END $$;
