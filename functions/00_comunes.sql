-- =====================================================================
-- 00_comunes.sql — Utilidades internas de las funciones de negocio.
--
-- Convención: el prefijo "_" marca funciones INTERNAS. En la etapa 10 se
-- les quita el EXECUTE a PUBLIC (por defecto PostgreSQL da EXECUTE de
-- toda función nueva a todos los usuarios).
-- =====================================================================

-- ---------------------------------------------------------------------
-- _operador: ¿qué empleado está operando?
--
--  * Si el usuario conectado (session_user) es un empleado, es ÉL.
--    Solo un administrador puede operar en nombre de otro.
--  * Si es una conexión técnica (el DBA, un script de carga), debe decir
--    explícitamente en nombre de quién opera (p_id_empleado).
--  * El empleado tiene que estar activo.
--
-- session_user y no current_user: dentro de una función SECURITY DEFINER,
-- current_user es el dueño de la función (ver docs/03).
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco._operador(p_id_empleado INT DEFAULT NULL)
RETURNS kiosco.empleados
LANGUAGE plpgsql STABLE SECURITY DEFINER SET search_path = kiosco, pg_temp AS $$
DECLARE
    v_sesion empleados;
    v_emp    empleados;
BEGIN
    SELECT * INTO v_sesion FROM empleados WHERE usuario = session_user;

    IF FOUND THEN
        IF p_id_empleado IS NOT NULL AND p_id_empleado <> v_sesion.id_empleado
           AND v_sesion.rol <> 'administrador' THEN
            RAISE EXCEPTION 'Un % no puede operar en nombre de otro empleado', v_sesion.rol
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        SELECT * INTO v_emp FROM empleados
        WHERE id_empleado = COALESCE(p_id_empleado, v_sesion.id_empleado);
    ELSE
        IF p_id_empleado IS NULL THEN
            RAISE EXCEPTION 'El usuario "%" no es un empleado: indique p_id_empleado', session_user
                USING ERRCODE = 'insufficient_privilege';
        END IF;
        SELECT * INTO v_emp FROM empleados WHERE id_empleado = p_id_empleado;
    END IF;

    IF v_emp.id_empleado IS NULL THEN
        RAISE EXCEPTION 'El empleado % no existe', p_id_empleado USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF NOT v_emp.activo THEN
        RAISE EXCEPTION 'El empleado % % está inactivo', v_emp.nombre, v_emp.apellido
            USING ERRCODE = 'insufficient_privilege';
    END IF;
    RETURN v_emp;
END $$;
