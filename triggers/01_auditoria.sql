-- =====================================================================
-- 01_auditoria.sql — Un trigger GENÉRICO de auditoría, reutilizado en
-- todas las tablas modificables.
--
-- * INSERT guarda la fila nueva; DELETE, la fila borrada.
-- * UPDATE guarda SOLO las columnas que cambiaron (antes/después), no la
--   fila entera: un cambio de precio ocupa ~60 bytes, no ~400.
--   Un UPDATE que no cambia nada no genera registro.
-- * El argumento del trigger es el nombre de la PK, para saber QUÉ fila
--   cambió aunque el diff no la incluya.
--
-- SECURITY DEFINER: la función corre con los permisos de su dueño, así
-- (etapa 10) ningún rol de aplicación necesita permiso de INSERT sobre
-- auditoria: no pueden escribirla ni falsificarla, solo los triggers.
-- Por lo mismo, adentro current_user es el DUEÑO de la función; el usuario
-- real de la conexión es session_user.
-- SET search_path fijo: evita que un usuario "secuestre" la función
-- creando un objeto con el mismo nombre en otro esquema.
-- =====================================================================

CREATE FUNCTION kiosco.fn_auditoria() RETURNS TRIGGER
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
DECLARE
    v_antes   JSONB;
    v_despues JSONB;
    v_id      TEXT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_despues := to_jsonb(NEW);
        v_id      := v_despues ->> TG_ARGV[0];
    ELSIF TG_OP = 'DELETE' THEN
        v_antes := to_jsonb(OLD);
        v_id    := v_antes ->> TG_ARGV[0];
    ELSE
        -- Diff: pares clave/valor que difieren entre OLD y NEW.
        SELECT jsonb_object_agg(n.key, o.value), jsonb_object_agg(n.key, n.value)
          INTO v_antes, v_despues
        FROM jsonb_each(to_jsonb(NEW)) AS n
        JOIN jsonb_each(to_jsonb(OLD)) AS o USING (key)
        WHERE n.value IS DISTINCT FROM o.value;

        IF v_antes IS NULL THEN
            RETURN NULL;               -- UPDATE sin cambios reales
        END IF;
        v_id := to_jsonb(NEW) ->> TG_ARGV[0];
    END IF;

    INSERT INTO auditoria (tabla, id_registro, operacion, datos_antes, datos_despues, usuario_db)
    VALUES (TG_TABLE_NAME, v_id, TG_OP, v_antes, v_despues, session_user);

    RETURN NULL;                       -- AFTER trigger: el valor de retorno se ignora
END $$;

-- Tablas auditadas: las que tienen filas MODIFICABLES.
-- No se auditan detalle_ventas, detalle_compras ni movimientos_stock: son
-- inmutables (ver fn_inmutable) y movimientos_stock ya ES un historial.
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.categorias  FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_categoria');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.proveedores FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_proveedor');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.clientes    FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_cliente');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.empleados   FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_empleado');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.medios_pago FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_medio_pago');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.productos   FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_producto');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.ventas      FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_venta');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.pagos       FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_pago');
CREATE TRIGGER trg_auditoria AFTER INSERT OR UPDATE OR DELETE ON kiosco.compras     FOR EACH ROW EXECUTE FUNCTION kiosco.fn_auditoria('id_compra');

-- ---------------------------------------------------------------------
-- Inmutabilidad: documentos e historiales no se editan ni se borran.
-- Un error se corrige con un movimiento nuevo (anulación, ajuste), como
-- en contabilidad: el pasado no se reescribe.
-- Sirve para triggers de fila y de sentencia (TRUNCATE).
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.fn_inmutable() RETURNS TRIGGER
LANGUAGE plpgsql AS $$
BEGIN
    RAISE EXCEPTION 'La tabla "%" no admite %: sus registros son inmutables', TG_TABLE_NAME, TG_OP
        USING ERRCODE = 'K0003',
              HINT = CASE TG_TABLE_NAME
                         WHEN 'ventas'            THEN 'Use anular_venta().'
                         WHEN 'movimientos_stock' THEN 'Registre un ajuste con ajustar_stock().'
                         ELSE 'Registre un movimiento o documento nuevo que lo corrija.' END;
END $$;

CREATE TRIGGER trg_inmutable BEFORE UPDATE OR DELETE ON kiosco.detalle_ventas    FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE UPDATE OR DELETE ON kiosco.detalle_compras   FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE UPDATE OR DELETE ON kiosco.pagos             FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE UPDATE OR DELETE ON kiosco.movimientos_stock FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE UPDATE OR DELETE ON kiosco.auditoria         FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE DELETE           ON kiosco.ventas            FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable BEFORE DELETE           ON kiosco.compras           FOR EACH ROW EXECUTE FUNCTION kiosco.fn_inmutable();
-- TRUNCATE no dispara triggers de fila: hace falta uno de sentencia.
CREATE TRIGGER trg_inmutable_truncate BEFORE TRUNCATE ON kiosco.auditoria         FOR EACH STATEMENT EXECUTE FUNCTION kiosco.fn_inmutable();
CREATE TRIGGER trg_inmutable_truncate BEFORE TRUNCATE ON kiosco.movimientos_stock FOR EACH STATEMENT EXECUTE FUNCTION kiosco.fn_inmutable();
