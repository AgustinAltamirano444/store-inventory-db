-- =====================================================================
-- 01_vistas.sql — Vistas (se calculan en cada consulta: siempre al día).
--
-- security_invoker = true (PG 15+): la vista se ejecuta con los permisos
-- de QUIEN CONSULTA, no del dueño. Sin esto, una vista "saltea" la
-- row-level security de las tablas de abajo (etapa 10): un vendedor
-- vería por la vista las ventas que RLS le oculta en la tabla.
--
-- Las vistas no llevan ORDER BY: el orden lo decide cada consulta
-- (ordenar adentro cuesta aunque después se filtre o se reordene).
-- =====================================================================

-- ---------------------------------------------------------------------
-- v_lineas_venta: cada línea con su importe, costo y ganancia.
-- La fórmula del importe vive en UN solo lugar; todo lo demás la reutiliza.
-- ---------------------------------------------------------------------
CREATE VIEW kiosco.v_lineas_venta WITH (security_invoker = true) AS
SELECT d.id_venta,
       v.fecha_hora,
       v.estado,
       v.id_empleado,
       v.id_cliente,
       d.id_producto,
       p.id_categoria,
       d.cantidad,
       d.precio_unitario,
       d.costo_unitario,
       d.descuento,
       round(d.cantidad * d.precio_unitario, 2) - d.descuento                                   AS importe,
       round(d.cantidad * d.costo_unitario, 2)                                                  AS costo,
       round(d.cantidad * d.precio_unitario, 2) - d.descuento - round(d.cantidad * d.costo_unitario, 2) AS ganancia
FROM kiosco.detalle_ventas d
JOIN kiosco.ventas v    USING (id_venta)
JOIN kiosco.productos p USING (id_producto);

-- ---------------------------------------------------------------------
-- v_ventas: el "ticket" completo. Acá vive el TOTAL que la tabla ventas
-- no guarda (docs/01 §2.3).
-- LATERAL: para consultar UNA venta (WHERE id_venta = 123) PostgreSQL
-- calcula solo esa; no agrega toda la tabla para después filtrar.
-- ---------------------------------------------------------------------
CREATE VIEW kiosco.v_ventas WITH (security_invoker = true) AS
SELECT v.id_venta,
       v.fecha_hora,
       v.estado,
       e.nombre || ' ' || e.apellido                                  AS vendedor,
       COALESCE(c.apellido || ', ' || c.nombre, 'Consumidor final')    AS cliente,
       t.lineas,
       t.total,
       t.costo,
       t.total - t.costo                                              AS ganancia,
       pg.medios_pago
FROM kiosco.ventas v
JOIN kiosco.empleados e     USING (id_empleado)
LEFT JOIN kiosco.clientes c USING (id_cliente)
CROSS JOIN LATERAL (
    SELECT count(*)                                                  AS lineas,
           sum(round(d.cantidad * d.precio_unitario, 2) - d.descuento) AS total,
           sum(round(d.cantidad * d.costo_unitario, 2))               AS costo
    FROM kiosco.detalle_ventas d
    WHERE d.id_venta = v.id_venta
) t
LEFT JOIN LATERAL (
    SELECT string_agg(m.nombre || CASE WHEN p.cuotas > 1 THEN ' (' || p.cuotas || ' cuotas)' ELSE '' END,
                      ' + ' ORDER BY p.monto DESC)                    AS medios_pago
    FROM kiosco.pagos p
    JOIN kiosco.medios_pago m USING (id_medio_pago)
    WHERE p.id_venta = v.id_venta
) pg ON TRUE;

-- ---------------------------------------------------------------------
-- v_stock_bajo: qué reponer y con qué urgencia.
-- No alcanza con "stock < mínimo": un producto con 5 unidades que vende
-- 10 por día es más urgente que uno con 2 que vende 1 por semana.
-- Por eso se calcula la COBERTURA: días que dura el stock al ritmo de
-- venta de los últimos 30 días.
-- ---------------------------------------------------------------------
CREATE VIEW kiosco.v_stock_bajo WITH (security_invoker = true) AS
WITH venta_30d AS (
    SELECT d.id_producto, sum(d.cantidad) / 30.0 AS diaria
    FROM kiosco.detalle_ventas d
    JOIN kiosco.ventas v USING (id_venta)
    WHERE v.estado = 'confirmada'
      AND v.fecha_hora >= current_date - 30
    GROUP BY d.id_producto
),
ultimo_proveedor AS (
    SELECT DISTINCT ON (dc.id_producto) dc.id_producto, pr.razon_social
    FROM kiosco.detalle_compras dc
    JOIN kiosco.compras c      USING (id_compra)
    JOIN kiosco.proveedores pr USING (id_proveedor)
    ORDER BY dc.id_producto, c.fecha_hora DESC
)
SELECT p.id_producto,
       p.codigo,
       p.nombre,
       c.nombre                                               AS categoria,
       p.unidad,
       p.stock_actual,
       p.stock_minimo,
       p.stock_minimo - p.stock_actual                        AS faltante,
       round(COALESCE(v.diaria, 0), 2)                        AS venta_diaria_30d,
       CASE WHEN v.diaria > 0 THEN floor(p.stock_actual / v.diaria)::INT END AS dias_de_cobertura,
       up.razon_social                                        AS proveedor_habitual
FROM kiosco.productos p
JOIN kiosco.categorias c         USING (id_categoria)
LEFT JOIN venta_30d v            USING (id_producto)
LEFT JOIN ultimo_proveedor up    USING (id_producto)
WHERE p.activo
  AND p.stock_actual <= p.stock_minimo;

-- ---------------------------------------------------------------------
-- Ganancia por producto y por categoría (histórico completo, solo
-- ventas confirmadas). LEFT JOIN: los productos sin ventas aparecen con 0,
-- que también es información (¿para qué lo tenemos?).
-- margen_pct = ganancia / facturación  (sobre el precio de venta)
-- markup_pct = ganancia / costo        (sobre el costo; el que usa el comerciante para fijar precios)
-- ---------------------------------------------------------------------
CREATE VIEW kiosco.v_ganancia_producto WITH (security_invoker = true) AS
SELECT p.id_producto,
       p.codigo,
       p.nombre,
       c.nombre                                                      AS categoria,
       COALESCE(sum(l.cantidad), 0)                                  AS cantidad_vendida,
       COALESCE(sum(l.importe), 0)                                   AS facturacion,
       COALESCE(sum(l.costo), 0)                                     AS costo,
       COALESCE(sum(l.ganancia), 0)                                  AS ganancia,
       round(100 * sum(l.ganancia) / NULLIF(sum(l.importe), 0), 1)   AS margen_pct,
       round(100 * sum(l.ganancia) / NULLIF(sum(l.costo), 0), 1)     AS markup_pct
FROM kiosco.productos p
JOIN kiosco.categorias c USING (id_categoria)
LEFT JOIN kiosco.v_lineas_venta l
       ON l.id_producto = p.id_producto AND l.estado = 'confirmada'
GROUP BY p.id_producto, p.codigo, p.nombre, c.nombre;

CREATE VIEW kiosco.v_ganancia_categoria WITH (security_invoker = true) AS
SELECT categoria,
       count(*)                                                     AS productos,
       sum(facturacion)                                             AS facturacion,
       sum(costo)                                                   AS costo,
       sum(ganancia)                                                AS ganancia,
       round(100 * sum(ganancia) / NULLIF(sum(facturacion), 0), 1)  AS margen_pct,
       round(100 * sum(facturacion) / sum(sum(facturacion)) OVER (), 1) AS participacion_pct
FROM kiosco.v_ganancia_producto
GROUP BY categoria;

-- ---------------------------------------------------------------------
-- Una vista no recibe parámetros. Para "ganancia por categoría ENTRE dos
-- fechas" se usa una función SQL que devuelve una tabla: una "vista
-- parametrizada". Al ser LANGUAGE sql, STABLE y de un solo SELECT, el
-- planificador la INLINEA: se optimiza como si la consulta estuviera
-- escrita a mano (por eso NO lleva SET search_path: impediría el inlining).
--
--   SELECT * FROM kiosco.ganancia_por_categoria('2026-01-01', '2026-02-01');
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.ganancia_por_categoria(p_desde DATE, p_hasta DATE)
RETURNS TABLE (categoria TEXT, facturacion NUMERIC, ganancia NUMERIC, margen_pct NUMERIC)
LANGUAGE sql STABLE AS $$
    SELECT c.nombre::TEXT,
           sum(l.importe),
           sum(l.ganancia),
           round(100 * sum(l.ganancia) / NULLIF(sum(l.importe), 0), 1)
    FROM kiosco.v_lineas_venta l
    JOIN kiosco.categorias c USING (id_categoria)
    WHERE l.estado = 'confirmada'
      AND l.fecha_hora >= p_desde
      AND l.fecha_hora <  p_hasta              -- intervalo semiabierto [desde, hasta)
    GROUP BY c.nombre
$$;
