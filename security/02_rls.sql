-- =====================================================================
-- 02_rls.sql — Row-level security y vistas por rol.
--
-- Los GRANT dicen QUÉ TABLAS y COLUMNAS; RLS dice QUÉ FILAS.
-- Un vendedor tiene SELECT sobre ventas, pero solo VE las suyas, aunque
-- escriba "SELECT * FROM ventas" sin WHERE, desde cualquier programa.
--
-- Quiénes NO están sujetos a RLS:
--  * el dueño de la tabla (salvo FORCE ROW LEVEL SECURITY) y los superusuarios;
--  * por lo tanto, las funciones SECURITY DEFINER (corren como el dueño):
--    registrar_venta() puede validar y bloquear stock mirando TODAS las
--    filas, aunque la llame un vendedor que solo ve las suyas. Por eso NO
--    se usa FORCE: rompería las funciones de la API.
-- =====================================================================

-- ¿Qué empleado es el usuario conectado? session_user: dentro de una
-- política o de una función SECURITY DEFINER, current_user puede no ser
-- la persona que se conectó.
CREATE FUNCTION kiosco._id_empleado_sesion() RETURNS INT
LANGUAGE sql STABLE SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
    SELECT id_empleado FROM empleados WHERE usuario = session_user
$$;
GRANT EXECUTE ON FUNCTION kiosco._id_empleado_sesion() TO kiosco_vendedor;

ALTER TABLE kiosco.ventas         ENABLE ROW LEVEL SECURITY;
ALTER TABLE kiosco.detalle_ventas ENABLE ROW LEVEL SECURITY;
ALTER TABLE kiosco.pagos          ENABLE ROW LEVEL SECURITY;

-- Con RLS activo y SIN políticas que apliquen, un rol no ve NINGUNA fila
-- (denegar por defecto). Las políticas permisivas se combinan con OR.

-- (SELECT f()) y no f() a secas: así se evalúa UNA vez por consulta (un
-- InitPlan), no una vez por cada una de las 44.000 filas.
CREATE POLICY p_ventas_propias ON kiosco.ventas
    FOR SELECT TO kiosco_vendedor
    USING (id_empleado = (SELECT kiosco._id_empleado_sesion()));

-- El encargado (y el admin, que es miembro de encargado) ve todas.
CREATE POLICY p_ventas_todas ON kiosco.ventas
    FOR SELECT TO kiosco_encargado
    USING (TRUE);

-- Detalle y pagos: "ves las líneas de las ventas que podés ver". La
-- subconsulta sobre ventas está, a su vez, filtrada por la RLS de ventas:
-- la regla se escribe una sola vez y se propaga.
CREATE POLICY p_detalle_visible ON kiosco.detalle_ventas
    FOR SELECT TO kiosco_vendedor
    USING (EXISTS (SELECT 1 FROM kiosco.ventas v WHERE v.id_venta = detalle_ventas.id_venta));

CREATE POLICY p_pagos_visibles ON kiosco.pagos
    FOR SELECT TO kiosco_vendedor
    USING (EXISTS (SELECT 1 FROM kiosco.ventas v WHERE v.id_venta = pagos.id_venta));

-- No hay políticas de INSERT/UPDATE/DELETE: nadie (salvo el dueño) tiene
-- esos permisos sobre estas tablas. Se escribe por las funciones.

-- ---------------------------------------------------------------------
-- Permisos POR VISTA: lo que cada rol necesita, sin columnas sensibles.
-- security_invoker: las vistas respetan la RLS y los permisos de columna
-- de quien consulta (etapa 7).
-- ---------------------------------------------------------------------

-- Catálogo para la caja: precio de venta y stock, nunca el costo.
CREATE VIEW kiosco.v_catalogo WITH (security_invoker = true) AS
SELECT p.codigo,
       p.nombre,
       c.nombre         AS categoria,
       p.unidad,
       p.precio_venta   AS precio,
       p.stock_actual   AS stock
FROM kiosco.productos p
JOIN kiosco.categorias c USING (id_categoria)
WHERE p.activo;

-- Tickets sin costos ni ganancia. Para un vendedor son SUS ventas (RLS);
-- para el encargado, todas. Una sola vista, el filtro lo pone la base.
CREATE VIEW kiosco.v_mis_ventas WITH (security_invoker = true) AS
SELECT v.id_venta,
       v.fecha_hora,
       v.estado,
       COALESCE(c.apellido || ', ' || c.nombre, 'Consumidor final') AS cliente,
       t.lineas,
       t.total
FROM kiosco.ventas v
LEFT JOIN kiosco.clientes c USING (id_cliente)
CROSS JOIN LATERAL (
    SELECT count(*) AS lineas,
           sum(round(d.cantidad * d.precio_unitario, 2) - d.descuento) AS total
    FROM kiosco.detalle_ventas d
    WHERE d.id_venta = v.id_venta
) t;

GRANT SELECT ON kiosco.v_catalogo, kiosco.v_mis_ventas TO kiosco_vendedor;
