-- =====================================================================
-- 04_compras_stock.sql — Mermas, ajustes, compras, movimientos y stock.
--
-- El problema: con datos aleatorios es fácil "vender" algo que no estaba
-- en stock. La solución: las compras se DERIVAN de la demanda con una
-- política de reposición "order-up-to":
--
--   Cada semana se repone lo necesario para cubrir toda la demanda de esa
--   semana + un stock de seguridad, redondeado al bulto del proveedor.
--
--   compra_acumulada(w) = bulto × ⌈(demanda_acumulada(w) + seguridad) / bulto⌉
--   compra(w)           = compra_acumulada(w) − compra_acumulada(w−1)
--
-- Como la compra de la semana w llega a las 07:00 del primer día (antes de
-- abrir) y cubre todo lo que sale en esa semana, el stock histórico nunca
-- es negativo. Al final se VERIFICA igual (99_fin_carga.sql).
-- =====================================================================

-- Todos los movimientos que NO son compras.
DROP TABLE IF EXISTS tmp_mov;
CREATE TEMP TABLE tmp_mov AS
SELECT d.id_producto, v.fecha_hora, 'venta'::kiosco.tipo_movimiento AS tipo,
       -d.cantidad AS cantidad, v.id_venta, NULL::INT AS id_compra, v.id_empleado, NULL::TEXT AS motivo
FROM kiosco.detalle_ventas d
JOIN kiosco.ventas v USING (id_venta)
UNION ALL
-- Una venta anulada conserva su salida de stock y suma una entrada que la revierte:
-- el historial muestra los dos hechos.
SELECT d.id_producto, v.anulada_en, 'anulacion_venta', d.cantidad, v.id_venta, NULL, v.anulada_por,
       'Anulación: ' || v.motivo_anulacion
FROM kiosco.detalle_ventas d
JOIN kiosco.ventas v USING (id_venta)
WHERE v.estado = 'anulada';

-- Mermas: productos perecederos que se vencen o se rompen (~300/año).
INSERT INTO tmp_mov
WITH perecederos AS (
    SELECT array_agg(id_producto ORDER BY id_producto) AS ids
    FROM tmp_producto_gen WHERE perecedero AND NOT dormido
),
eventos AS (
    SELECT per.ids[random(1, cardinality(per.ids))] AS id_producto,
           p.inicio + random(0, p.dias) AS dia,
           random()::NUMERIC AS r, random(1, 3) AS u, random(1, 3) AS i_motivo
    FROM tmp_param p
    CROSS JOIN perecederos per
    CROSS JOIN generate_series(1, round(300 * p.escala)::INT)
)
SELECT e.id_producto, (e.dia + TIME '21:30')::TIMESTAMPTZ, 'merma',
       -CASE WHEN g.unidad = 'kg' THEN round(0.20 + e.r * 0.60, 2) ELSE e.u END,
       NULL, NULL, 2,
       (ARRAY['Producto vencido', 'Rotura', 'Mal estado'])[e.i_motivo]
FROM eventos e
JOIN tmp_producto_gen g USING (id_producto);

-- Ajustes por conteo de inventario (~60/año): diferencias de ±1 o ±2 unidades.
INSERT INTO tmp_mov
WITH candidatos AS (
    SELECT array_agg(id_producto ORDER BY id_producto) AS ids
    FROM tmp_producto_gen WHERE unidad = 'unidad' AND NOT dormido
),
eventos AS (
    SELECT c.ids[random(1, cardinality(c.ids))] AS id_producto,
           p.inicio + random(0, p.dias) AS dia,
           (ARRAY[-2, -1, 1, 2])[random(1, 4)] AS cant
    FROM tmp_param p
    CROSS JOIN candidatos c
    CROSS JOIN generate_series(1, round(60 * p.escala)::INT)
)
SELECT id_producto, (dia + TIME '22:30')::TIMESTAMPTZ, 'ajuste', cant, NULL, NULL, 2,
       CASE WHEN cant < 0 THEN 'Conteo de inventario: faltante'
                          ELSE 'Conteo de inventario: sobrante' END
FROM eventos;

-- ---------------------------------------------------------------------
-- Compras derivadas de la demanda semanal.
-- Demanda = todo lo que resta stock (ventas, mermas, ajustes negativos).
-- Las anulaciones y los ajustes positivos solo suman: nunca ponen en riesgo
-- el stock, así que no se descuentan de la demanda.
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS tmp_compras_lineas;
CREATE TEMP TABLE tmp_compras_lineas AS
WITH semanas AS (
    SELECT g.id_producto, w
    FROM tmp_producto_gen g
    CROSS JOIN tmp_param p
    CROSS JOIN generate_series(0, (p.fin - p.inicio) / 7) AS w
),
demanda AS (
    SELECT m.id_producto, (m.fecha_hora::DATE - p.inicio) / 7 AS w, sum(-m.cantidad) AS cant
    FROM tmp_mov m
    CROSS JOIN tmp_param p
    WHERE m.cantidad < 0
    GROUP BY 1, 2
),
acumulada AS (
    SELECT s.id_producto, s.w,
           sum(COALESCE(d.cant, 0)) OVER (PARTITION BY s.id_producto ORDER BY s.w) AS demanda_acum
    FROM semanas s
    LEFT JOIN demanda d USING (id_producto, w)
),
objetivo AS (
    SELECT a.id_producto, a.w,
           g.pack * ceil((a.demanda_acum + g.seguridad) / g.pack) AS compra_acum
    FROM acumulada a
    JOIN tmp_producto_gen g USING (id_producto)
)
SELECT id_producto, w,
       compra_acum - COALESCE(lag(compra_acum) OVER (PARTITION BY id_producto ORDER BY w), 0) AS cantidad
FROM objetivo;

DELETE FROM tmp_compras_lineas WHERE cantidad = 0;

-- Una compra (factura) por proveedor y semana.
DROP TABLE IF EXISTS tmp_compras;
CREATE TEMP TABLE tmp_compras AS
WITH cab AS (
    SELECT DISTINCT l.w, g.id_proveedor
    FROM tmp_compras_lineas l
    JOIN tmp_producto_gen g USING (id_producto)
)
SELECT row_number() OVER (ORDER BY c.w, c.id_proveedor)::INT              AS id_compra,
       c.w, c.id_proveedor,
       'A-0001-' || lpad(row_number() OVER (PARTITION BY c.id_proveedor ORDER BY c.w)::TEXT, 8, '0') AS nro_comprobante,
       ((p.inicio + c.w * 7) + TIME '07:00')::TIMESTAMPTZ                  AS fecha_hora,
       CASE WHEN random() < 0.15 THEN 1 ELSE 2 END                        AS id_empleado
FROM cab c
CROSS JOIN tmp_param p;

INSERT INTO kiosco.compras (id_compra, id_proveedor, id_empleado, nro_comprobante, fecha_hora)
OVERRIDING SYSTEM VALUE
SELECT id_compra, id_proveedor, id_empleado, nro_comprobante, fecha_hora
FROM tmp_compras
ORDER BY id_compra;

DO $$ BEGIN
    PERFORM setval(pg_get_serial_sequence('kiosco.compras', 'id_compra'),
                   (SELECT max(id_compra) FROM kiosco.compras));
END $$;

INSERT INTO kiosco.detalle_compras (id_compra, id_producto, cantidad, costo_unitario)
SELECT c.id_compra, l.id_producto, l.cantidad,
       round(pr.precio_costo * power(p.inflacion_mensual, -((p.fin - c.fecha_hora::DATE) / 30.4)), 2)
FROM tmp_compras_lineas l
JOIN tmp_producto_gen g  USING (id_producto)
JOIN tmp_compras c       ON c.w = l.w AND c.id_proveedor = g.id_proveedor
JOIN kiosco.productos pr ON pr.id_producto = l.id_producto
CROSS JOIN tmp_param p
ORDER BY c.id_compra, l.id_producto;

-- ---------------------------------------------------------------------
-- Movimientos: todo el historial en orden cronológico.
-- ---------------------------------------------------------------------
INSERT INTO kiosco.movimientos_stock
    (id_producto, fecha_hora, tipo, cantidad, id_venta, id_compra, id_empleado, motivo)
SELECT id_producto, fecha_hora, tipo, cantidad, id_venta, id_compra, id_empleado, motivo
FROM (
    SELECT * FROM tmp_mov
    UNION ALL
    SELECT dc.id_producto, c.fecha_hora, 'compra', dc.cantidad, NULL, c.id_compra, c.id_empleado, NULL
    FROM kiosco.detalle_compras dc
    JOIN kiosco.compras c USING (id_compra)
) m
ORDER BY fecha_hora, id_producto;

-- Estado final de productos, DERIVADO del historial (nunca inventado):
--   stock_actual = suma de movimientos
--   precio_costo = costo de la última compra
UPDATE kiosco.productos pr
SET stock_actual = s.stock
FROM (SELECT id_producto, sum(cantidad) AS stock
      FROM kiosco.movimientos_stock GROUP BY id_producto) s
WHERE s.id_producto = pr.id_producto;

UPDATE kiosco.productos pr
SET precio_costo = u.costo_unitario
FROM (SELECT DISTINCT ON (dc.id_producto) dc.id_producto, dc.costo_unitario
      FROM kiosco.detalle_compras dc
      JOIN kiosco.compras c USING (id_compra)
      ORDER BY dc.id_producto, c.fecha_hora DESC) u
WHERE u.id_producto = pr.id_producto;
