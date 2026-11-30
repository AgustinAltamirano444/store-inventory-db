-- =====================================================================
-- test_seguridad.sql — Qué puede y qué NO puede hacer cada rol.
--
--   docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_seguridad.sql
--
-- SET SESSION AUTHORIZATION (solo superusuario) cambia session_user y
-- current_user: es exactamente como si se hubiera conectado esa persona.
-- Todo corre en una transacción que termina en ROLLBACK (incluso los roles
-- creados: CREATE ROLE es transaccional).
-- =====================================================================
\set ON_ERROR_STOP on
\o /dev/null
SET client_min_messages = notice;
\ir _helpers.sql
BEGIN;

-- Valores de referencia, vistos como superusuario (sin RLS).
SELECT count(*) AS total_ventas FROM ventas \gset
SELECT count(*) AS ventas_lucia FROM ventas v JOIN empleados e USING (id_empleado) WHERE e.usuario = 'vend_lucia' \gset
SELECT count(*) AS lineas_lucia FROM detalle_ventas d JOIN ventas v USING (id_venta)
       JOIN empleados e USING (id_empleado) WHERE e.usuario = 'vend_lucia' \gset
SELECT id_producto AS prod FROM productos
WHERE activo AND unidad = 'unidad' AND stock_actual >= 2 ORDER BY id_producto LIMIT 1 \gset
SELECT id_empleado AS id_martin FROM empleados WHERE usuario = 'vend_martin' \gset

\echo '--- Roles y usuarios ---'
SELECT pg_temp.afirmar('existen los 3 roles de grupo, sin login',
  (SELECT count(*) FROM pg_roles WHERE rolname LIKE 'kiosco\_%' AND rolname IN ('kiosco_vendedor','kiosco_encargado','kiosco_admin') AND NOT rolcanlogin) = 3);
SELECT pg_temp.afirmar('un usuario por empleado; el inactivo (Diego) no puede iniciar sesión',
  (SELECT bool_and(r.rolcanlogin = e.activo) AND count(*) = (SELECT count(*) FROM empleados)
   FROM empleados e JOIN pg_roles r ON r.rolname = e.usuario));
SELECT pg_temp.afirmar('cada usuario está en el grupo de su rol',
  pg_has_role('vend_lucia', 'kiosco_vendedor', 'MEMBER') AND NOT pg_has_role('vend_lucia', 'kiosco_encargado', 'MEMBER')
  AND pg_has_role('enc_silvia', 'kiosco_encargado', 'MEMBER') AND NOT pg_has_role('enc_silvia', 'kiosco_admin', 'MEMBER')
  AND pg_has_role('admin_ricardo', 'kiosco_admin', 'MEMBER'));
SELECT pg_temp.afirmar('ningún usuario tiene contraseña guardada en el script',
  NOT EXISTS (SELECT 1 FROM pg_authid a JOIN empleados e ON e.usuario = a.rolname WHERE a.rolpassword IS NOT NULL));

\echo '--- Vendedora (vend_lucia) ---'
SET SESSION AUTHORIZATION vend_lucia;
SELECT pg_temp.afirmar('RLS: ve solo SUS ventas', (SELECT count(*) FROM ventas) = :ventas_lucia);
SELECT pg_temp.afirmar('RLS: ve solo el detalle de sus ventas', (SELECT count(*) FROM detalle_ventas) = :lineas_lucia);
SELECT pg_temp.afirmar('RLS se aplica también a través de una vista', (SELECT count(*) FROM v_mis_ventas) = :ventas_lucia);
SELECT pg_temp.afirmar('ve el catálogo (precio de venta y stock)', (SELECT count(*) FROM v_catalogo) > 0);
SELECT pg_temp.esperar_error('no ve el costo (permiso por columna)',
  'SELECT precio_costo FROM productos LIMIT 1', '42501');
SELECT pg_temp.esperar_error('SELECT * de productos falla: incluye el costo',
  'SELECT * FROM productos LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no ve v_ventas (tiene costo y ganancia)',
  'SELECT * FROM v_ventas LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no ve el email de los clientes',
  'SELECT email FROM clientes LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no inserta ventas directo en la tabla',
  'INSERT INTO ventas (id_empleado) VALUES (1)', '42501');
SELECT pg_temp.esperar_error('no cambia precios',
  'UPDATE productos SET precio_venta = 1', '42501');
SELECT pg_temp.esperar_error('no lee los movimientos de stock',
  'SELECT 1 FROM movimientos_stock LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no lee la auditoría',
  'SELECT 1 FROM auditoria LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no lee vistas materializadas (no aplican RLS: verían todo)',
  'SELECT 1 FROM mv_ventas_diarias LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no ejecuta funciones internas',
  'SELECT _operador(NULL)', '42501');
SELECT pg_temp.esperar_error('no registra compras',
  $q$SELECT registrar_compra(1, 'X', '[]')$q$, '42501');

SELECT registrar_venta(jsonb_build_array(jsonb_build_object('id_producto', :prod, 'cantidad', 1))) AS venta_lucia \gset
SELECT pg_temp.afirmar('vende con registrar_venta() sin decir quién es: queda a SU nombre',
  (SELECT count(*) FROM ventas) = :ventas_lucia + 1);
SELECT pg_temp.esperar_error('no puede vender en nombre de otro vendedor',
  format($q$SELECT registrar_venta('[{"id_producto": %s, "cantidad": 1}]', p_id_empleado => %s)$q$, :prod, :id_martin), '42501');
SELECT pg_temp.afirmar('anula SU venta recién hecha',
  (SELECT lineas_devueltas FROM anular_venta(:venta_lucia, 'Me equivoqué de producto')) = 1);
RESET SESSION AUTHORIZATION;

\echo '--- Encargada (enc_silvia) ---'
SET SESSION AUTHORIZATION enc_silvia;
SELECT pg_temp.afirmar('RLS: ve TODAS las ventas (incluida la de Lucía de recién)',
  (SELECT count(*) FROM ventas) = :total_ventas + 1);
SELECT pg_temp.afirmar('ve costos, ganancia y reportes materializados',
  (SELECT sum(ganancia) FROM v_ganancia_categoria) > 0 AND (SELECT count(*) FROM mv_ventas_mensuales) > 0);
SELECT pg_temp.afirmar('usa la vista híbrida (necesita EXECUTE en _resumen_diario)',
  (SELECT count(*) FROM v_ventas_diarias) > 0);
CREATE TEMP VIEW prueba_temp AS SELECT 1 AS x;
SELECT pg_temp.afirmar('puede crear vistas temporales (las usan los reportes)', TRUE);
SELECT pg_temp.esperar_error('no lee la auditoría', 'SELECT 1 FROM auditoria LIMIT 1', '42501');
SELECT pg_temp.esperar_error('no cambia precios', 'UPDATE productos SET precio_venta = 1', '42501');
SELECT pg_temp.esperar_error('no inserta ventas directo', 'INSERT INTO ventas (id_empleado) VALUES (1)', '42501');
SELECT pg_temp.afirmar('registra compras por la API',
  registrar_compra((SELECT min(id_proveedor) FROM proveedores), 'SEG-0001',
                   jsonb_build_array(jsonb_build_object('id_producto', :prod, 'cantidad', 6, 'costo_unitario', 100))) > 0);
RESET SESSION AUTHORIZATION;

\echo '--- Administrador (admin_ricardo) ---'
SET SESSION AUTHORIZATION admin_ricardo;
UPDATE productos SET precio_venta = precio_venta + 10 WHERE id_producto = :prod;
SELECT pg_temp.afirmar('cambia precios', TRUE);
SELECT pg_temp.esperar_error('ni el admin modifica stock_actual (sin permiso sobre esa columna)',
  format('UPDATE productos SET stock_actual = 0 WHERE id_producto = %s', :prod), '42501');
SELECT pg_temp.afirmar('lee la auditoría', (SELECT count(*) FROM auditoria) > 0);
SELECT pg_temp.esperar_error('ni el admin borra la auditoría', 'DELETE FROM auditoria', '42501');
SELECT pg_temp.esperar_error('ni el admin borra ventas', 'DELETE FROM ventas', '42501');
INSERT INTO empleados (legajo, nombre, apellido, usuario, rol)
VALUES ('E900', 'Nuevo', 'Vendedor', 'vend_nuevo', 'vendedor');
CALL sincronizar_usuarios();
SELECT pg_temp.afirmar('da de alta un empleado y sincronizar_usuarios() le crea el usuario',
  (SELECT rolcanlogin FROM pg_roles WHERE rolname = 'vend_nuevo') AND pg_has_role('vend_nuevo', 'kiosco_vendedor', 'MEMBER'));
SELECT pg_temp.esperar_error('no puede apropiarse de un rol ajeno (ej. el superusuario)',
  $q$INSERT INTO empleados (legajo, nombre, apellido, usuario, rol) VALUES ('E901', 'X', 'X', 'kiosco', 'vendedor');
     CALL sincronizar_usuarios()$q$, '42501');
RESET SESSION AUTHORIZATION;

\echo '--- Auditoría: quién fue de verdad ---'
SELECT pg_temp.afirmar('el cambio de precio quedó auditado a nombre de admin_ricardo',
  (SELECT usuario_db FROM auditoria
   WHERE tabla = 'productos' AND id_registro = :'prod' AND datos_despues ? 'precio_venta'
     AND id_transaccion = txid_current()
   ORDER BY id_auditoria DESC LIMIT 1) = 'admin_ricardo');
SELECT pg_temp.afirmar('el stock que descontó la venta de Lucía quedó a nombre de vend_lucia (session_user), no del dueño de la función',
  (SELECT usuario_db FROM auditoria
   WHERE tabla = 'productos' AND id_registro = :'prod' AND datos_despues ? 'stock_actual'
     AND id_transaccion = txid_current()     -- solo lo hecho en ESTE test
   ORDER BY id_auditoria LIMIT 1) = 'vend_lucia');

\echo 'Todos los tests de seguridad pasaron.'
ROLLBACK;
