-- =====================================================================
-- 02_vistas_materializadas.sql
--
-- Una vista materializada GUARDA el resultado: se consulta como una tabla
-- (rápido) pero muestra los datos del último REFRESH (no está al día).
-- Encajan para agregados históricos que se leen mucho y cambian poco:
-- las ventas de ayer ya no cambian.
--
-- Limitación a tener en cuenta (etapa 10): una MV NO aplica row-level
-- security; sus datos se calcularon con los permisos de quien la refrescó.
-- Por eso solo los roles de reportes tendrán acceso a ellas.
-- =====================================================================

-- ---------------------------------------------------------------------
-- _resumen_diario: LA definición de "resumen de un día", en un único
-- lugar. La usan la MV (días cerrados) y la vista en vivo (lo que todavía
-- no se refrescó), así no pueden dar números distintos.
--
-- LANGUAGE sql + STABLE + un SELECT + sin SET => PostgreSQL la INLINEA y
-- empuja los filtros de fecha hacia la tabla (aprovecha índices).
-- Intervalo semiabierto [desde, hasta): sin solapamientos ni huecos.
--
-- LATERAL (etapa 9): la versión anterior agregaba TODO el detalle en una
-- subconsulta (GROUP BY id_venta) y después filtraba por fecha: el filtro
-- no puede "entrar" en una subconsulta agregada, así que pedir 7 días
-- costaba lo mismo que pedir el año (249 ms con 220.000 ventas).
-- Con LATERAL, primero se filtran las ventas por fecha (ixr_ventas_fecha)
-- y para cada una se suman solo SUS líneas (por la PK del detalle): 10 ms.
-- Costo aceptado: para el año completo (refresh nocturno de la MV) es un
-- 38 % más lenta (605 vs 439 ms). Se optimiza el camino caliente
-- (cada apertura del tablero), no el que corre una vez por noche.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco._resumen_diario(p_desde TIMESTAMPTZ, p_hasta TIMESTAMPTZ)
RETURNS TABLE (dia DATE, tickets BIGINT, anuladas BIGINT, facturacion NUMERIC,
               costo NUMERIC, ganancia NUMERIC, ticket_promedio NUMERIC)
LANGUAGE sql STABLE AS $$
    SELECT v.fecha_hora::DATE,
           count(*) FILTER (WHERE v.estado = 'confirmada'),
           count(*) FILTER (WHERE v.estado = 'anulada'),
           COALESCE(sum(t.total) FILTER (WHERE v.estado = 'confirmada'), 0),
           COALESCE(sum(t.costo) FILTER (WHERE v.estado = 'confirmada'), 0),
           COALESCE(sum(t.total - t.costo) FILTER (WHERE v.estado = 'confirmada'), 0),
           round(sum(t.total) FILTER (WHERE v.estado = 'confirmada')
                 / NULLIF(count(*) FILTER (WHERE v.estado = 'confirmada'), 0), 2)
    FROM kiosco.ventas v
    CROSS JOIN LATERAL (
        SELECT sum(round(d.cantidad * d.precio_unitario, 2) - d.descuento) AS total,
               sum(round(d.cantidad * d.costo_unitario, 2))               AS costo
        FROM kiosco.detalle_ventas d
        WHERE d.id_venta = v.id_venta
    ) t
    WHERE v.fecha_hora >= p_desde
      AND v.fecha_hora <  p_hasta
    GROUP BY v.fecha_hora::DATE
$$;

-- ---------------------------------------------------------------------
-- Ventas diarias: solo días CERRADOS (hasta ayer, al momento del refresh).
-- El índice UNIQUE es obligatorio para REFRESH ... CONCURRENTLY.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW kiosco.mv_ventas_diarias AS
SELECT * FROM kiosco._resumen_diario('-infinity', current_date);

CREATE UNIQUE INDEX ux_mv_ventas_diarias ON kiosco.mv_ventas_diarias (dia);

-- ---------------------------------------------------------------------
-- Ventas mensuales: se construye SOBRE la diaria (unos 400 renglones en
-- vez de 80.000 líneas). Consecuencia: hay que refrescarla DESPUÉS de la
-- diaria (ver refrescar_reportes).
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW kiosco.mv_ventas_mensuales AS
SELECT date_trunc('month', dia)::DATE                                 AS mes,
       count(*)                                                      AS dias_con_ventas,
       sum(tickets)                                                  AS tickets,
       sum(anuladas)                                                 AS anuladas,
       sum(facturacion)                                              AS facturacion,
       sum(costo)                                                    AS costo,
       sum(ganancia)                                                 AS ganancia,
       round(100 * sum(ganancia) / NULLIF(sum(facturacion), 0), 1)   AS margen_pct,
       round(sum(facturacion) / NULLIF(sum(tickets), 0), 2)          AS ticket_promedio,
       round(sum(facturacion) / count(*), 2)                         AS venta_diaria_promedio
FROM kiosco.mv_ventas_diarias
GROUP BY date_trunc('month', dia);

CREATE UNIQUE INDEX ux_mv_ventas_mensuales ON kiosco.mv_ventas_mensuales (mes);

-- ---------------------------------------------------------------------
-- Ranking de productos (histórico, días cerrados). Varios rankings a la
-- vez con funciones de ventana:
--   RANK(): empates comparten puesto y se saltea el siguiente (1, 1, 3);
--   PARTITION BY: el ranking se reinicia en cada categoría.
-- No hay "puesto por unidades" global: sumar unidades con kilos no tiene
-- sentido. Las unidades se comparan dentro de la categoría.
-- ---------------------------------------------------------------------
CREATE MATERIALIZED VIEW kiosco.mv_ranking_productos AS
WITH base AS (
    SELECT p.id_producto,
           p.codigo,
           p.nombre,
           c.nombre                                                         AS categoria,
           p.unidad,
           COALESCE(sum(l.cantidad), 0)                                     AS cantidad_vendida,
           COALESCE(sum(l.importe), 0)                                      AS facturacion,
           COALESCE(sum(l.ganancia), 0)                                     AS ganancia,
           COALESCE(sum(l.cantidad) FILTER (WHERE l.fecha_hora >= current_date - 30), 0) AS cantidad_30d
    FROM kiosco.productos p
    JOIN kiosco.categorias c USING (id_categoria)
    LEFT JOIN kiosco.v_lineas_venta l
           ON l.id_producto = p.id_producto
          AND l.estado = 'confirmada'
          AND l.fecha_hora < current_date
    GROUP BY p.id_producto, p.codigo, p.nombre, c.nombre, p.unidad
)
SELECT base.*,
       RANK() OVER (ORDER BY facturacion DESC)                          AS puesto_facturacion,
       RANK() OVER (ORDER BY ganancia DESC)                             AS puesto_ganancia,
       RANK() OVER (PARTITION BY categoria ORDER BY cantidad_vendida DESC) AS puesto_en_categoria,
       round(100 * facturacion / NULLIF(sum(facturacion) OVER (), 0), 2) AS participacion_pct
FROM base;

CREATE UNIQUE INDEX ux_mv_ranking_productos ON kiosco.mv_ranking_productos (id_producto);

-- ---------------------------------------------------------------------
-- v_ventas_diarias: lo mejor de los dos mundos.
--   días ya materializados   -> de la MV (instantáneo)
--   días posteriores (hoy, o varios si no se refrescó) -> en vivo
-- Siempre completa y al día, y el cálculo en vivo solo recorre los días
-- que faltan, no el año entero.
-- ---------------------------------------------------------------------
CREATE VIEW kiosco.v_ventas_diarias WITH (security_invoker = true) AS
SELECT m.*, FALSE AS en_vivo
FROM kiosco.mv_ventas_diarias m
UNION ALL
SELECT r.*, TRUE
FROM kiosco._resumen_diario(
         COALESCE((SELECT max(dia) + 1 FROM kiosco.mv_ventas_diarias)::TIMESTAMPTZ, '-infinity'),
         'infinity') r;

-- ---------------------------------------------------------------------
-- Registro de refrescos: para que un reporte pueda decir "datos al ...".
-- PostgreSQL no guarda cuándo se refrescó una MV.
-- ---------------------------------------------------------------------
CREATE TABLE kiosco.refrescos_reportes (
    vista          VARCHAR(63) PRIMARY KEY,
    refrescada_en  TIMESTAMPTZ NOT NULL,
    duracion_ms    NUMERIC     NOT NULL
);

-- ---------------------------------------------------------------------
-- refrescar_reportes(): PROCEDURE, con COMMIT después de cada MV.
--
-- CONCURRENTLY: el refresh no bloquea las lecturas; los reportes siguen
-- viendo la versión anterior hasta que termina. El costo: es más lento
-- (calcula el nuevo resultado y aplica las diferencias) y requiere un
-- índice UNIQUE.
-- COMMIT entre vistas: cada refresh libera sus bloqueos enseguida y, si
-- falla el ranking, las ventas diarias y mensuales ya quedan actualizadas.
-- El orden importa: la mensual se calcula SOBRE la diaria.
--
-- Programación: pg_cron (CALL kiosco.refrescar_reportes() a las 03:00),
-- o un cron / Programador de tareas que ejecute psql.
-- ---------------------------------------------------------------------
CREATE PROCEDURE kiosco.refrescar_reportes()
LANGUAGE plpgsql AS $$
DECLARE
    v_vista TEXT;
    t0      TIMESTAMPTZ;
BEGIN
    FOREACH v_vista IN ARRAY ARRAY['mv_ventas_diarias', 'mv_ventas_mensuales', 'mv_ranking_productos'] LOOP
        t0 := clock_timestamp();
        EXECUTE format('REFRESH MATERIALIZED VIEW CONCURRENTLY kiosco.%I', v_vista);
        INSERT INTO kiosco.refrescos_reportes (vista, refrescada_en, duracion_ms)
        VALUES (v_vista, now(), round(extract(EPOCH FROM clock_timestamp() - t0) * 1000, 1))
        ON CONFLICT (vista) DO UPDATE
            SET refrescada_en = EXCLUDED.refrescada_en, duracion_ms = EXCLUDED.duracion_ms;
        COMMIT;
    END LOOP;
END $$;
