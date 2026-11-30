-- =====================================================================
-- quitar_indices.sql — Vuelve al estado "antes" del benchmark: borra los
-- índices ixr_* y restaura los índices simples de FK que estos reemplazan.
-- =====================================================================
DO $$
DECLARE r RECORD;
BEGIN
    FOR r IN SELECT indexname FROM pg_indexes
             WHERE schemaname = 'kiosco' AND indexname LIKE 'ixr\_%' LOOP
        EXECUTE format('DROP INDEX kiosco.%I', r.indexname);
    END LOOP;
END $$;

CREATE INDEX IF NOT EXISTS ix_ventas_empleado      ON kiosco.ventas (id_empleado);
CREATE INDEX IF NOT EXISTS ix_ventas_cliente       ON kiosco.ventas (id_cliente);
CREATE INDEX IF NOT EXISTS ix_movimientos_producto ON kiosco.movimientos_stock (id_producto);
