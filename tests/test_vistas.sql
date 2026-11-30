-- =====================================================================
-- test_vistas.sql — Las vistas y las MV cuadran entre sí y con los datos.
--
--   docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_vistas.sql
--
-- Empieza con CALL refrescar_reportes() (hace COMMIT, pero solo refresca:
-- es seguro sobre la base real). Lo que inserta datos corre en una
-- transacción que termina en ROLLBACK.
-- =====================================================================
\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
\ir _helpers.sql

CALL refrescar_reportes();
SELECT pg_temp.afirmar('refrescar_reportes() registró las 3 vistas',
  (SELECT count(*) FROM refrescos_reportes WHERE refrescada_en >= now() - INTERVAL '1 minute') = 3);

-- ---------- Coherencia entre capas ----------
SELECT pg_temp.afirmar('MV diaria = cálculo directo sobre las líneas (días cerrados)',
  (SELECT sum(facturacion) FROM mv_ventas_diarias)
  = (SELECT sum(importe) FROM v_lineas_venta WHERE estado = 'confirmada' AND fecha_hora < current_date));
SELECT pg_temp.afirmar('MV mensual = suma de la MV diaria (facturación, tickets y ganancia)',
  (SELECT (sum(facturacion), sum(tickets), sum(ganancia)) FROM mv_ventas_mensuales)
  = (SELECT (sum(facturacion), sum(tickets), sum(ganancia)) FROM mv_ventas_diarias));
SELECT pg_temp.afirmar('ranking: la participación suma 100 %',
  (SELECT abs(sum(participacion_pct) - 100) < 0.5 FROM mv_ranking_productos));
SELECT pg_temp.afirmar('ranking: el puesto 1 es el de mayor facturación',
  (SELECT facturacion FROM mv_ranking_productos WHERE puesto_facturacion = 1 LIMIT 1)
  = (SELECT max(facturacion) FROM mv_ranking_productos));
SELECT pg_temp.afirmar('ganancia por categoría = ganancia por producto = líneas',
  (SELECT sum(ganancia) FROM v_ganancia_categoria)
  = (SELECT sum(ganancia) FROM v_ganancia_producto)
  AND (SELECT sum(ganancia) FROM v_ganancia_producto)
  = (SELECT sum(ganancia) FROM v_lineas_venta WHERE estado = 'confirmada'));
SELECT pg_temp.afirmar('ganancia_por_categoria(todo el período) = v_ganancia_categoria',
  NOT EXISTS (
      (SELECT categoria, facturacion, ganancia FROM ganancia_por_categoria('2000-01-01', '2100-01-01'))
      EXCEPT
      (SELECT categoria, facturacion, ganancia FROM v_ganancia_categoria WHERE facturacion > 0)));
SELECT pg_temp.afirmar('v_ventas: el total de cada venta = la suma de sus pagos',
  NOT EXISTS (SELECT 1 FROM v_ventas v
              WHERE v.total <> (SELECT sum(monto) FROM pagos p WHERE p.id_venta = v.id_venta)));
SELECT pg_temp.afirmar('v_stock_bajo: solo productos activos con stock <= mínimo, y están todos',
  NOT EXISTS (SELECT 1 FROM v_stock_bajo s JOIN productos p USING (id_producto)
              WHERE NOT p.activo OR p.stock_actual > p.stock_minimo)
  AND (SELECT count(*) FROM v_stock_bajo)
    = (SELECT count(*) FROM productos WHERE activo AND stock_actual <= stock_minimo));
SELECT pg_temp.afirmar('todas las vistas tienen security_invoker (respetan RLS, etapa 10)',
  NOT EXISTS (SELECT 1 FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace
              WHERE n.nspname = 'kiosco' AND c.relkind = 'v'
                AND NOT COALESCE('security_invoker=true' = ANY (c.reloptions), FALSE)));

-- ---------- Vista híbrida: lo nuevo aparece sin refrescar ----------
BEGIN;
CREATE TEMP TABLE antes AS
SELECT (SELECT COALESCE(sum(facturacion), 0) FROM v_ventas_diarias WHERE dia = current_date) AS hoy_vivo,
       (SELECT count(*) FROM mv_ventas_diarias WHERE dia = current_date)                    AS hoy_en_mv;

SELECT registrar_venta(
    jsonb_build_array(jsonb_build_object('id_producto', id_producto, 'cantidad', 1)),
    p_id_empleado => (SELECT id_empleado FROM empleados WHERE legajo = 'E003')) AS id_venta_hoy
FROM productos WHERE activo AND unidad = 'unidad' AND stock_actual >= 1
ORDER BY id_producto LIMIT 1 \gset

SELECT pg_temp.afirmar('venta de hoy: aparece en v_ventas_diarias (en_vivo) sin refrescar',
  (SELECT sum(facturacion) FROM v_ventas_diarias WHERE dia = current_date AND en_vivo)
  = (SELECT hoy_vivo FROM antes) + (SELECT total FROM v_ventas WHERE id_venta = :id_venta_hoy));
SELECT pg_temp.afirmar('venta de hoy: la MV no la tiene (solo guarda días cerrados)',
  (SELECT count(*) FROM mv_ventas_diarias WHERE dia = current_date) = 0);
SELECT pg_temp.afirmar('v_ventas_diarias no duplica días (MV y vivo no se solapan)',
  NOT EXISTS (SELECT dia FROM v_ventas_diarias GROUP BY dia HAVING count(*) > 1));
ROLLBACK;

\echo 'Todos los tests de vistas pasaron.'
