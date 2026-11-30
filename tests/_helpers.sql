-- =====================================================================
-- _helpers.sql — Funciones de aserción compartidas por los tests.
-- Viven en pg_temp: desaparecen al cerrar la sesión y no ensucian el esquema.
-- =====================================================================

-- esperar_error(caso, sentencia, SQLSTATE): la sentencia DEBE fallar con ese código.
-- Corre en una subtransacción (bloque EXCEPTION): lo que haga se deshace.
CREATE OR REPLACE FUNCTION pg_temp.esperar_error(p_caso TEXT, p_sql TEXT, p_sqlstate TEXT)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    EXECUTE p_sql;
    RAISE EXCEPTION 'FALLÓ: se aceptó -> %', p_caso;
EXCEPTION WHEN OTHERS THEN
    IF SQLERRM LIKE 'FALLÓ:%' THEN RAISE; END IF;
    IF SQLSTATE <> p_sqlstate THEN
        RAISE EXCEPTION 'FALLÓ: % -> se esperaba %, llegó % (%)', p_caso, p_sqlstate, SQLSTATE, SQLERRM;
    END IF;
    RAISE NOTICE 'OK  %  [%] %', p_caso, SQLSTATE, SQLERRM;
END $$;

-- afirmar(caso, condición): la condición DEBE ser verdadera (NULL cuenta como falso).
CREATE OR REPLACE FUNCTION pg_temp.afirmar(p_caso TEXT, p_condicion BOOLEAN)
RETURNS VOID LANGUAGE plpgsql AS $$
BEGIN
    IF p_condicion IS NOT TRUE THEN
        RAISE EXCEPTION 'FALLÓ: %', p_caso;
    END IF;
    RAISE NOTICE 'OK  %', p_caso;
END $$;
