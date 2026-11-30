-- =====================================================================
-- indices.sql — Índices orientados a las consultas medidas (etapa 9).
-- Prefijo ixr_ ("índice de reportes"). Re-ejecutable (IF NOT EXISTS).
--
-- Cada índice responde a una consulta concreta de performance/consultas.sql.
-- Ningún índice "por las dudas": cada uno cuesta espacio y hace más lento
-- CADA INSERT/UPDATE de la tabla (se mide al final del benchmark).
-- =====================================================================

-- [1][2] Rangos de fecha sobre ventas (tablero, rankings recientes).
CREATE INDEX IF NOT EXISTS ixr_ventas_fecha
    ON kiosco.ventas (fecha_hora);

-- [3] Descartado: (id_empleado, fecha_hora). Se probó y pg_stat_user_indexes
--     mostró idx_scan = 0: el planificador prefiere ixr_ventas_fecha y
--     filtrar por vendedor (un mes son pocas filas). Ocupaba 19 MB y
--     encarecía cada INSERT sin beneficio. La mejora de esa consulta vino
--     de random_page_cost (ver schema/00_reset.sql y docs/07).

-- [4] COMPUESTO y PARCIAL.
--   * Compuesto, igualdad primero y rango después: (id_cliente, fecha_hora)
--     deja las ventas de UN cliente contiguas y ordenadas por fecha, así
--     "ORDER BY fecha_hora DESC LIMIT 20" lee el índice hacia atrás y
--     para en 20, sin ordenar. Con (fecha_hora, id_cliente) habría que
--     recorrer todas las ventas de todos los clientes.
--   * Parcial (WHERE id_cliente IS NOT NULL): el 70 % de las ventas es
--     "consumidor final" y nunca se busca por cliente NULL. Indexarlas era
--     pagar espacio y escrituras por nada: 18 MB -> 2 MB.
--     PostgreSQL lo usa igual para "id_cliente = 7" porque deduce que
--     "= 7" implica "IS NOT NULL". También sirve a la FK (borrar un cliente
--     busca id_cliente = X), así que reemplaza al índice simple de la FK.
CREATE INDEX IF NOT EXISTS ixr_ventas_cliente_fecha
    ON kiosco.ventas (id_cliente, fecha_hora)
    WHERE id_cliente IS NOT NULL;
DROP INDEX IF EXISTS kiosco.ix_ventas_cliente;

-- [5] CUBRIENTE (INCLUDE): el kardex solo necesita fecha, tipo y cantidad.
--     Si están en el índice, PostgreSQL responde con un Index Only Scan,
--     sin visitar la tabla (requiere el mapa de visibilidad al día: VACUUM).
--     Reemplaza al índice simple de la FK id_producto.
CREATE INDEX IF NOT EXISTS ixr_movimientos_kardex
    ON kiosco.movimientos_stock (id_producto, fecha_hora, id_movimiento)
    INCLUDE (tipo, cantidad);
DROP INDEX IF EXISTS kiosco.ix_movimientos_producto;

-- [6] PARCIAL: solo indexa las ventas anuladas (0,4 % de la tabla).
--     Es diminuto y casi no cuesta mantenerlo: el 99,6 % de los INSERT
--     (ventas confirmadas) no lo tocan. Lo usa cualquier consulta cuyo
--     WHERE incluya estado = 'anulada'.
CREATE INDEX IF NOT EXISTS ixr_ventas_anuladas
    ON kiosco.ventas (fecha_hora)
    WHERE estado = 'anulada';
