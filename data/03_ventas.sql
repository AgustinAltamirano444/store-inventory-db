-- =====================================================================
-- 03_ventas.sql — ~43.000 tickets en 12 meses + el mes en curso (escala 1),
-- con detalle y pagos.
--
-- Todo es basado en conjuntos (sin loops). La realidad que se simula:
--   * Tickets por día: base 110 × día de la semana × estacionalidad
--     (diciembre fuerte) × tendencia de crecimiento × ruido.
--   * Hora: picos de apertura, mediodía y salida del trabajo.
--   * Vendedor según turno (mañana < 15 h, tarde ≥ 15 h) y rotación de personal.
--   * 30 % de los tickets con cliente identificado; los clientes "fieles"
--     (IDs bajos) compran más.
--   * 1 a 8 líneas por ticket, la mayoría 1-2 (distribución exponencial).
--   * Producto elegido por popularidad (lotería ponderada).
--   * Precio histórico = precio de hoy deflactado por inflación mensual.
--   * 0,4 % de ventas anuladas; 4 % de líneas con 10 % de descuento.
--   * Medios de pago: el efectivo pierde terreno frente a la transferencia
--     a lo largo del año; 4 % de tickets pagados con dos medios.
-- =====================================================================

-- Lotería ponderada: cada producto aparece en el arreglo tantas veces como
-- su peso. Elegir arr[random(1, n)] es O(1) por línea, sin JOINs por rango.
-- "recientes" excluye los productos dormidos (para ventas posteriores al corte).
DROP TABLE IF EXISTS tmp_loteria;
CREATE TEMP TABLE tmp_loteria AS
WITH total AS (SELECT sum(peso) AS s FROM tmp_producto_gen),
boletos AS (
    SELECT g.id_producto, g.dormido
    FROM tmp_producto_gen g
    CROSS JOIN total t
    CROSS JOIN LATERAL generate_series(1, greatest(1, round(10000 * g.peso / t.s)::INT))
)
SELECT array_agg(id_producto ORDER BY id_producto)                         AS todos,
       array_agg(id_producto ORDER BY id_producto) FILTER (WHERE NOT dormido) AS recientes
FROM boletos;

-- Cantidad de tickets por día.
DROP TABLE IF EXISTS tmp_dias;
CREATE TEMP TABLE tmp_dias AS
SELECT d::DATE AS dia,
       greatest(1, round(110 * p.escala
           * (ARRAY[0.90, 0.95, 0.95, 1.00, 1.15, 1.20, 0.85])[extract(ISODOW FROM d)::INT]          -- lun..dom
           * (ARRAY[1.10, 1.05, 1.00, 0.95, 0.95, 0.90, 0.95, 0.95, 1.00, 1.00, 1.05, 1.25])[extract(MONTH FROM d)::INT]
           * (0.90 + 0.20 * (d::DATE - p.inicio) / p.dias::NUMERIC)                                -- crecimiento
           * (0.90 + 0.20 * random()::NUMERIC)                                                      -- ruido
       ))::INT AS n_tickets
FROM tmp_param p
CROSS JOIN generate_series(p.inicio, p.fin, INTERVAL '1 day') AS d;

-- Cabeceras. Los IDs se asignan en orden cronológico (como en un sistema real).
DROP TABLE IF EXISTS tmp_tickets;
CREATE TEMP TABLE tmp_tickets AS
WITH base AS (
    SELECT d.dia, g AS k, d.dia - p.inicio AS nro_dia, p.fin, p.dias,
           p.horas[random(1, cardinality(p.horas))] AS hora,
           random(0, 3599) AS seg,
           random() AS r_emp, random() AS r_cli, random() AS r_cli2,
           random() AS r_lin, random() AS r_anul
    FROM tmp_dias d
    CROSS JOIN tmp_param p
    CROSS JOIN LATERAL generate_series(1, d.n_tickets) AS g
)
SELECT row_number() OVER (ORDER BY dia, hora, seg, k)              AS id_venta,
       (dia + make_interval(hours => hora, secs => seg))::TIMESTAMPTZ AS fecha_hora,
       nro_dia / dias::NUMERIC                                     AS t_rel,   -- 0 = inicio, 1 = fin
       CASE WHEN r_cli < 0.30 THEN 1 + floor(50 * r_cli2 ^ 2)::INT END AS id_cliente,
       CASE WHEN r_emp < 0.08       THEN 2                                       -- la encargada
            WHEN hora < 15          THEN CASE WHEN nro_dia % 2 = 0 THEN 3 ELSE 4 END
            WHEN nro_dia % 2 = 0    THEN 5
            WHEN dia < fin - 150    THEN 6                                       -- Diego, antes de irse
            ELSE 7 END                                                           -- Valentina, su reemplazo
                                                                   AS id_empleado,
       least(8, 1 + floor(-ln(1 - r_lin) * 1.3)::INT)              AS n_lineas,
       r_anul < 0.004                                              AS anulada
FROM base;

ALTER TABLE tmp_tickets ADD COLUMN anulada_en TIMESTAMPTZ, ADD COLUMN motivo TEXT;
UPDATE tmp_tickets
SET anulada_en = fecha_hora + make_interval(mins => random(2, 40)),
    motivo     = (ARRAY['Error de cobro', 'El cliente desistió de la compra',
                        'Producto cargado por error', 'Cobro duplicado'])[random(1, 4)]
WHERE anulada;

-- Líneas.
DROP TABLE IF EXISTS tmp_lineas;
CREATE TEMP TABLE tmp_lineas AS
WITH picks AS (
    SELECT t.id_venta, t.fecha_hora,
           CASE WHEN t.fecha_hora::DATE < p.corte_dormidos
                THEN l.todos[random(1, cardinality(l.todos))]
                ELSE l.recientes[random(1, cardinality(l.recientes))] END AS id_producto,
           random()::NUMERIC AS r1, random() AS r2, random() AS r3
    FROM tmp_tickets t
    CROSS JOIN tmp_param p
    CROSS JOIN tmp_loteria l
    CROSS JOIN LATERAL generate_series(1, t.n_lineas)
),
-- Si sale dos veces el mismo producto en un ticket, se suma en una sola línea:
-- la PK (id_venta, id_producto) no admite duplicados.
agrupado AS (
    SELECT k.id_venta, k.fecha_hora, k.id_producto,
           sum(CASE WHEN pr.unidad = 'kg' THEN round(0.10 + k.r1 * 0.40, 2)     -- 100 a 500 g
                    ELSE 1 + (k.r2 < 0.22)::INT + (k.r3 < 0.07)::INT END) AS cantidad
    FROM picks k
    JOIN kiosco.productos pr USING (id_producto)
    GROUP BY k.id_venta, k.fecha_hora, k.id_producto
)
SELECT a.id_venta, a.id_producto, a.cantidad,
       greatest(10, round(pr.precio_venta * f.factor / 10) * 10) AS precio_unitario,  -- redondeo a $10
       round(pr.precio_costo * f.factor, 2)                     AS costo_unitario,
       0::NUMERIC(12,2)                                         AS descuento
FROM agrupado a
JOIN kiosco.productos pr USING (id_producto)
CROSS JOIN tmp_param p
-- Inflación: un precio de hace m meses = precio de hoy / 1,022^m
CROSS JOIN LATERAL (SELECT power(p.inflacion_mensual, -((p.fin - a.fecha_hora::DATE) / 30.4)) AS factor) f;

UPDATE tmp_lineas
SET descuento = round(cantidad * precio_unitario * 0.10, 2)
WHERE random() < 0.04;

-- ---------------------------------------------------------------------
-- Inserción. OVERRIDING SYSTEM VALUE: GENERATED ALWAYS impide cargar IDs a
-- mano por error; en una migración se hace explícito, y después se
-- sincroniza la secuencia para que la próxima venta real siga desde ahí.
-- ---------------------------------------------------------------------
INSERT INTO kiosco.ventas
    (id_venta, fecha_hora, id_cliente, id_empleado, estado, anulada_en, anulada_por, motivo_anulacion)
OVERRIDING SYSTEM VALUE
SELECT id_venta, fecha_hora, id_cliente, id_empleado,
       CASE WHEN anulada THEN 'anulada' ELSE 'confirmada' END::kiosco.estado_venta,
       anulada_en,
       CASE WHEN anulada THEN 2 END,
       motivo
FROM tmp_tickets
ORDER BY id_venta;

DO $$ BEGIN
    PERFORM setval(pg_get_serial_sequence('kiosco.ventas', 'id_venta'),
                   (SELECT max(id_venta) FROM kiosco.ventas));
END $$;

INSERT INTO kiosco.detalle_ventas (id_venta, id_producto, cantidad, precio_unitario, costo_unitario, descuento)
SELECT id_venta, id_producto, cantidad, precio_unitario, costo_unitario, descuento
FROM tmp_lineas
ORDER BY id_venta, id_producto;

-- ---------------------------------------------------------------------
-- Pagos: la suma de pagos de cada venta es EXACTAMENTE su total.
-- ---------------------------------------------------------------------
INSERT INTO kiosco.pagos (id_venta, id_medio_pago, monto, cuotas, referencia)
WITH v AS (
    SELECT t.id_venta, t.t_rel, tot.total,
           random() AS r_medio, random() AS r_split, random(1, 3) AS i_cuotas,
           random(0, 99999999) AS nro_op
    FROM tmp_tickets t
    JOIN (SELECT id_venta, sum(round(cantidad * precio_unitario, 2) - descuento) AS total
          FROM tmp_lineas GROUP BY id_venta) tot USING (id_venta)
),
m AS (
    SELECT v.*,
           -- Efectivo 45 % -> 30 % y transferencia 20 % -> 33 % a lo largo del año.
           CASE WHEN r_medio < 0.45 - 0.15 * t_rel THEN 1      -- efectivo
                WHEN r_medio < 0.65 - 0.02 * t_rel THEN 4      -- transferencia
                WHEN r_medio < 0.90 - 0.02 * t_rel THEN 2      -- débito
                ELSE 3 END                                    AS medio,   -- crédito
           (r_split < 0.04 AND total >= 2000)                 AS dividido,
           round(total * 0.5 / 100) * 100                     AS parte_efectivo
    FROM v
),
pagos AS (
    -- Pago único, o la parte en efectivo de un pago dividido.
    SELECT id_venta,
           CASE WHEN dividido THEN 1 ELSE medio END AS id_medio_pago,
           CASE WHEN dividido THEN parte_efectivo ELSE total END AS monto,
           CASE WHEN NOT dividido AND medio = 3 AND total >= 20000
                THEN (ARRAY[1, 3, 6])[i_cuotas] ELSE 1 END AS cuotas,
           CASE WHEN NOT dividido AND medio <> 1 THEN 'OP' || lpad(nro_op::TEXT, 8, '0') END AS referencia
    FROM m
    UNION ALL
    -- El resto con débito.
    SELECT id_venta, 2, total - parte_efectivo, 1, 'OP' || lpad(nro_op::TEXT, 8, '0')
    FROM m
    WHERE dividido
)
SELECT id_venta, id_medio_pago, monto, cuotas, referencia
FROM pagos
ORDER BY id_venta, id_medio_pago;
