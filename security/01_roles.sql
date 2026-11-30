-- =====================================================================
-- 01_roles.sql — Roles, usuarios y permisos (principio de MÍNIMO PRIVILEGIO).
--
--   kiosco_admin      gestiona maestros (productos, precios, empleados...) y ve la auditoría
--     └─ kiosco_encargado   ve TODO para reportes, registra compras y conteos
--          └─ kiosco_vendedor   vende, anula lo suyo, registra mermas; ve sus ventas
--
-- La jerarquía se arma con membresía de roles: el encargado ES un vendedor
-- más permisos, el administrador ES un encargado más permisos.
--
-- Los roles son objetos del CLÚSTER (no del esquema): sobreviven al
-- DROP SCHEMA de run_all.sql, por eso se crean "si no existen". Los
-- GRANT sobre objetos sí se pierden con el esquema y se vuelven a dar acá.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Roles de grupo: NOLOGIN, nadie se conecta como "kiosco_vendedor".
-- ---------------------------------------------------------------------
DO $$
DECLARE r TEXT;
BEGIN
    FOREACH r IN ARRAY ARRAY['kiosco_vendedor', 'kiosco_encargado', 'kiosco_admin'] LOOP
        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = r) THEN
            EXECUTE format('CREATE ROLE %I NOLOGIN', r);
        END IF;
    END LOOP;
END $$;
GRANT kiosco_vendedor  TO kiosco_encargado;
GRANT kiosco_encargado TO kiosco_admin;

-- ---------------------------------------------------------------------
-- Cerrar lo que PostgreSQL abre por defecto a PUBLIC (= todos los roles).
-- ---------------------------------------------------------------------
DO $$
BEGIN
    -- Por defecto cualquier rol puede conectarse y crear tablas temporales.
    EXECUTE format('REVOKE CONNECT, TEMPORARY ON DATABASE %I FROM PUBLIC', current_database());
    EXECUTE format('GRANT CONNECT ON DATABASE %I TO kiosco_vendedor', current_database());
    -- Los reportes (reports/) usan vistas temporales.
    EXECUTE format('GRANT TEMPORARY ON DATABASE %I TO kiosco_encargado', current_database());
END $$;

REVOKE ALL ON SCHEMA kiosco FROM PUBLIC;
GRANT USAGE ON SCHEMA kiosco TO kiosco_vendedor;

-- Por defecto, TODA función nueva es ejecutable por PUBLIC. Se revoca en
-- las existentes y en las que se creen en el futuro en este esquema.
-- (Los triggers no necesitan EXECUTE: PostgreSQL no lo verifica al dispararlos.)
REVOKE EXECUTE ON ALL ROUTINES IN SCHEMA kiosco FROM PUBLIC;
ALTER DEFAULT PRIVILEGES IN SCHEMA kiosco REVOKE EXECUTE ON ROUTINES FROM PUBLIC;

-- ---------------------------------------------------------------------
-- VENDEDOR: vende por la API; lee el catálogo SIN costos y sus ventas.
-- ---------------------------------------------------------------------
-- Permisos POR COLUMNA: el vendedor no ve precio_costo (ni la ganancia).
-- Un "SELECT * FROM productos" le da error: tiene que pedir las columnas
-- permitidas, o usar v_catalogo.
GRANT SELECT (id_producto, codigo, nombre, id_categoria, unidad,
              precio_venta, stock_actual, stock_minimo, activo)  ON kiosco.productos   TO kiosco_vendedor;
GRANT SELECT                                                     ON kiosco.categorias,
                                                                    kiosco.medios_pago TO kiosco_vendedor;
-- Del cliente, lo necesario para identificarlo en la caja (no email ni teléfono).
GRANT SELECT (id_cliente, dni, nombre, apellido)                 ON kiosco.clientes    TO kiosco_vendedor;
GRANT SELECT (id_empleado, nombre, apellido)                     ON kiosco.empleados   TO kiosco_vendedor;
-- Ventas: las FILAS las filtra row-level security (02_rls.sql). Del detalle,
-- todo menos el costo.
GRANT SELECT                                                     ON kiosco.ventas,
                                                                    kiosco.pagos       TO kiosco_vendedor;
GRANT SELECT (id_venta, id_producto, cantidad, precio_unitario, descuento)
                                                                 ON kiosco.detalle_ventas TO kiosco_vendedor;

-- Ninguna tabla tiene INSERT/UPDATE/DELETE para el vendedor: escribe SOLO
-- por estas funciones (SECURITY DEFINER), que validan y aplican las reglas
-- de su rol (anular solo lo propio y dentro de 15 min; mermas sí, ajustes no).
GRANT EXECUTE ON FUNCTION kiosco.registrar_venta(JSONB, JSONB, INT, INT),
                          kiosco.anular_venta(BIGINT, TEXT, INT),
                          kiosco.ajustar_stock(INT, NUMERIC, TEXT, kiosco.tipo_movimiento, INT)
      TO kiosco_vendedor;

-- ---------------------------------------------------------------------
-- ENCARGADO: lectura completa para reportes (con costos), sin auditoría.
-- ---------------------------------------------------------------------
GRANT SELECT ON ALL TABLES IN SCHEMA kiosco TO kiosco_encargado;   -- tablas, vistas y MV
REVOKE SELECT ON kiosco.auditoria FROM kiosco_encargado;
GRANT EXECUTE ON FUNCTION kiosco.registrar_compra(INT, TEXT, JSONB, INT),
                          kiosco.registrar_conteo(INT, NUMERIC, INT),
                          kiosco._resumen_diario(TIMESTAMPTZ, TIMESTAMPTZ),   -- la usa v_ventas_diarias
                          kiosco.ganancia_por_categoria(DATE, DATE)
      TO kiosco_encargado;
GRANT EXECUTE ON PROCEDURE kiosco.aplicar_conteo_inventario(JSONB, INT, INT) TO kiosco_encargado;
-- refrescar_reportes() NO se otorga: REFRESH MATERIALIZED VIEW exige ser
-- dueño de la vista. Lo corre el dueño (cron / pg_cron).

-- ---------------------------------------------------------------------
-- ADMINISTRADOR: gestiona los maestros y lee la auditoría.
-- ---------------------------------------------------------------------
GRANT INSERT, UPDATE ON kiosco.categorias, kiosco.proveedores, kiosco.clientes,
                        kiosco.empleados, kiosco.medios_pago TO kiosco_admin;
GRANT INSERT ON kiosco.productos TO kiosco_admin;
-- Todas las columnas de productos MENOS stock_actual: el stock solo cambia
-- con movimientos. Esto es la protección de SEGURIDAD; la guardia del
-- trigger (K0002, etapa 5) es la protección contra ERRORES de programación.
GRANT UPDATE (codigo, nombre, id_categoria, unidad, precio_costo,
              precio_venta, stock_minimo, activo) ON kiosco.productos TO kiosco_admin;
GRANT SELECT ON kiosco.auditoria TO kiosco_admin;
-- Sin DELETE en ninguna tabla: los maestros se desactivan (activo = false),
-- y la auditoría ni el admin la puede tocar.

-- ---------------------------------------------------------------------
-- Usuarios de login: uno por empleado, sincronizados con la tabla.
--
-- El nombre de usuario es empleados.usuario (CHECK: identificador válido).
-- Sin contraseña: solo pueden entrar por la conexión local del contenedor.
-- En producción, la contraseña la pone cada persona o el DBA con \password
-- (se guarda como hash SCRAM); NUNCA en un script versionado en git.
-- ---------------------------------------------------------------------
CREATE PROCEDURE kiosco.sincronizar_usuarios()
LANGUAGE plpgsql SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
DECLARE
    e       RECORD;
    g       RECORD;
    v_grupo TEXT;
BEGIN
    FOR e IN SELECT usuario, rol, activo FROM empleados ORDER BY id_empleado LOOP
        v_grupo := 'kiosco_' || CASE e.rol WHEN 'administrador' THEN 'admin' ELSE e.rol::TEXT END;

        IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = e.usuario) THEN
            EXECUTE format('CREATE ROLE %I', e.usuario);
        -- Defensa: un administrador podría cargar un empleado con usuario
        -- "postgres" o el de otro sistema. Esta función corre con permisos
        -- de superusuario: sin este control, podría quitarle el login o
        -- cambiarle los grupos a un rol ajeno. Solo se gestionan roles que
        -- ya pertenecen al kiosco.
        ELSIF (SELECT rolsuper FROM pg_roles WHERE rolname = e.usuario)
              OR NOT pg_has_role(e.usuario, 'kiosco_vendedor', 'MEMBER') THEN
            RAISE EXCEPTION 'El rol "%" ya existe y no es un usuario del kiosco', e.usuario
                USING ERRCODE = 'insufficient_privilege';
        END IF;

        -- Un empleado inactivo conserva su rol (la auditoría lo referencia)
        -- pero no puede iniciar sesión.
        EXECUTE format('ALTER ROLE %I %s', e.usuario, CASE WHEN e.activo THEN 'LOGIN' ELSE 'NOLOGIN' END);
        -- Si cambió de rol (vendedor -> encargado): quitar los grupos del
        -- kiosco que tenga DIRECTAMENTE y no le correspondan, y dar el suyo.
        FOR g IN
            SELECT gr.rolname
            FROM pg_auth_members m
            JOIN pg_roles gr ON gr.oid = m.roleid
            JOIN pg_roles us ON us.oid = m.member
            WHERE us.rolname = e.usuario
              AND gr.rolname IN ('kiosco_vendedor', 'kiosco_encargado', 'kiosco_admin')
              AND gr.rolname <> v_grupo
        LOOP
            EXECUTE format('REVOKE %I FROM %I', g.rolname, e.usuario);
        END LOOP;
        IF NOT EXISTS (SELECT 1 FROM pg_auth_members m
                       JOIN pg_roles gr ON gr.oid = m.roleid
                       JOIN pg_roles us ON us.oid = m.member
                       WHERE us.rolname = e.usuario AND gr.rolname = v_grupo) THEN
            EXECUTE format('GRANT %I TO %I', v_grupo, e.usuario);
        END IF;
    END LOOP;
END $$;
REVOKE EXECUTE ON PROCEDURE kiosco.sincronizar_usuarios() FROM PUBLIC;
GRANT EXECUTE ON PROCEDURE kiosco.sincronizar_usuarios() TO kiosco_admin;

CALL kiosco.sincronizar_usuarios();
