-- =====================================================================
-- 03_ajustar_stock.sql — Ajustes, mermas y conteo de inventario.
--
--   SELECT kiosco.ajustar_stock(42, -2, 'Botellas rotas', 'merma');
--   SELECT kiosco.ajustar_stock(42,  3, 'Apareció mercadería en el depósito');
--   SELECT kiosco.registrar_conteo(42, 17);          -- "conté 17"
--   CALL   kiosco.aplicar_conteo_inventario('[{"codigo": "7790...", "contado": 17}, ...]');
-- =====================================================================

-- ---------------------------------------------------------------------
-- ajustar_stock: movimiento manual con signo (+ entra, - sale).
--   * 'merma'  (rotura, vencimiento): cualquier empleado; siempre resta.
--   * 'ajuste' (corrección de inventario): solo encargado/administrador.
-- Devuelve el stock resultante.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.ajustar_stock(
    p_id_producto INT,
    p_cantidad    NUMERIC,
    p_motivo      TEXT,
    p_tipo        kiosco.tipo_movimiento DEFAULT 'ajuste',
    p_id_empleado INT DEFAULT NULL
) RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosco, pg_temp
SET lock_timeout = '5s'
AS $$
DECLARE
    v_emp   empleados;
    p       productos;
BEGIN
    v_emp := _operador(p_id_empleado);

    IF p_tipo NOT IN ('ajuste', 'merma') THEN
        RAISE EXCEPTION 'ajustar_stock solo registra ajustes y mermas (se indicó "%")', p_tipo
            USING ERRCODE = 'invalid_parameter_value',
                  HINT    = 'Las compras y ventas tienen sus propias funciones.';
    END IF;
    IF p_cantidad IS NULL OR p_cantidad = 0 THEN
        RAISE EXCEPTION 'La cantidad del ajuste no puede ser 0' USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF p_tipo = 'merma' AND p_cantidad > 0 THEN
        RAISE EXCEPTION 'Una merma descuenta stock: la cantidad debe ser negativa (se indicó %)', p_cantidad
            USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF COALESCE(btrim(p_motivo), '') = '' THEN
        RAISE EXCEPTION 'Indique el motivo del %', p_tipo USING ERRCODE = 'invalid_parameter_value';
    END IF;
    IF p_tipo = 'ajuste' AND v_emp.rol = 'vendedor' THEN
        RAISE EXCEPTION 'Solo un encargado o administrador puede ajustar stock'
            USING ERRCODE = 'insufficient_privilege',
                  HINT    = 'Un vendedor puede registrar mermas (p_tipo => ''merma'').';
    END IF;

    SELECT * INTO p FROM productos WHERE id_producto = p_id_producto FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto % no existe', p_id_producto USING ERRCODE = 'no_data_found';
    END IF;
    IF p.unidad = 'unidad' AND p_cantidad <> trunc(p_cantidad) THEN
        RAISE EXCEPTION '"%" se maneja por unidad: la cantidad debe ser entera', p.nombre
            USING ERRCODE = 'K0004';
    END IF;

    -- El trigger aplica el movimiento y rechaza (K0001) si el stock quedara negativo.
    INSERT INTO movimientos_stock (id_producto, tipo, cantidad, id_empleado, motivo)
    VALUES (p_id_producto, p_tipo, p_cantidad, v_emp.id_empleado, btrim(p_motivo));

    RETURN (SELECT stock_actual FROM productos WHERE id_producto = p_id_producto);
END $$;

-- ---------------------------------------------------------------------
-- registrar_conteo: "conté N unidades". Calcula la diferencia contra el
-- sistema y, si la hay, registra el ajuste. Devuelve la diferencia.
-- El FOR UPDATE es clave: si se vende entre la lectura y el ajuste, la
-- diferencia calculada sería incorrecta.
-- ---------------------------------------------------------------------
CREATE FUNCTION kiosco.registrar_conteo(
    p_id_producto INT,
    p_contado     NUMERIC,
    p_id_empleado INT DEFAULT NULL
) RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = kiosco, pg_temp
AS $$
DECLARE
    v_stock NUMERIC;
    v_dif   NUMERIC;
BEGIN
    IF p_contado IS NULL OR p_contado < 0 THEN
        RAISE EXCEPTION 'La cantidad contada debe ser 0 o más' USING ERRCODE = 'invalid_parameter_value';
    END IF;

    SELECT stock_actual INTO v_stock FROM productos WHERE id_producto = p_id_producto FOR UPDATE;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'El producto % no existe', p_id_producto USING ERRCODE = 'no_data_found';
    END IF;

    v_dif := p_contado - v_stock;
    IF v_dif <> 0 THEN
        PERFORM ajustar_stock(p_id_producto, v_dif,
                              format('Conteo de inventario: sistema %s, contado %s',
                                     trim_scale(v_stock), trim_scale(p_contado)),
                              'ajuste', p_id_empleado);
    END IF;
    RETURN v_dif;
END $$;

-- ---------------------------------------------------------------------
-- aplicar_conteo_inventario: PROCEDURE, porque controla la transacción.
--
-- Un conteo general recorre cientos de productos. Si fuera una función,
-- todo correría en UNA transacción que mantiene bloqueados los productos
-- ya contados hasta el final: la caja no podría vender esos productos
-- mientras dure el proceso. Con COMMIT cada p_lote productos, los bloqueos
-- se liberan enseguida y, si algo falla, lo ya confirmado queda grabado.
--
-- Restricciones de PostgreSQL para usar COMMIT dentro de un procedure:
--   * se invoca con CALL y FUERA de un BEGIN ... COMMIT explícito;
--   * no puede ser SECURITY DEFINER ni tener cláusulas SET (por eso el
--     search_path se resuelve calificando con kiosco.). Los permisos los
--     controla registrar_conteo() -> ajustar_stock(), que sí son DEFINER.
-- ---------------------------------------------------------------------
CREATE PROCEDURE kiosco.aplicar_conteo_inventario(
    p_conteo      JSONB,
    p_id_empleado INT DEFAULT NULL,
    p_lote        INT DEFAULT 20
)
LANGUAGE plpgsql AS $$
DECLARE
    r        RECORD;
    v_lista  TEXT;
    v_dif    NUMERIC;
    n        INT := 0;
    n_dif    INT := 0;
BEGIN
    -- Validar TODO antes del primer COMMIT: un código inválido no debe
    -- dejar el conteo aplicado a medias.
    SELECT string_agg(x.codigo, ', ') INTO v_lista
    FROM jsonb_to_recordset(p_conteo) AS x(codigo TEXT, contado NUMERIC)
    WHERE NOT EXISTS (SELECT 1 FROM kiosco.productos p WHERE p.codigo = x.codigo);
    IF v_lista IS NOT NULL THEN
        RAISE EXCEPTION 'Códigos inexistentes en el conteo: %', v_lista USING ERRCODE = 'invalid_parameter_value';
    END IF;

    FOR r IN
        SELECT p.id_producto, x.contado
        FROM jsonb_to_recordset(p_conteo) AS x(codigo TEXT, contado NUMERIC)
        JOIN kiosco.productos p USING (codigo)
        ORDER BY p.id_producto
    LOOP
        v_dif := kiosco.registrar_conteo(r.id_producto, r.contado, p_id_empleado);
        n := n + 1;
        IF v_dif <> 0 THEN n_dif := n_dif + 1; END IF;
        IF n % p_lote = 0 THEN
            COMMIT;        -- libera los bloqueos del lote
        END IF;
    END LOOP;
    COMMIT;

    RAISE NOTICE 'Conteo aplicado: % productos contados, % con diferencias', n, n_dif;
END $$;
