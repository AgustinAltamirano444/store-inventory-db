-- =====================================================================
-- 01_tipos_dominios.sql
-- ENUM: conjuntos fijos de valores de los que depende el código
--       (los triggers y funciones preguntan por 'venta', 'anulada', etc.).
-- DOMAIN: un tipo base + una regla, definida UNA vez y reutilizada en
--         todas las columnas que representan lo mismo.
-- =====================================================================

-- ---------- ENUMs ----------
CREATE TYPE kiosco.unidad_medida   AS ENUM ('unidad', 'kg');
CREATE TYPE kiosco.rol_empleado    AS ENUM ('vendedor', 'encargado', 'administrador');
CREATE TYPE kiosco.estado_venta    AS ENUM ('confirmada', 'anulada');
CREATE TYPE kiosco.tipo_movimiento AS ENUM ('compra', 'venta', 'anulacion_venta', 'ajuste', 'merma');

-- ---------- DOMAINs ----------

-- Dinero: NUMERIC exacto (nunca float), 2 decimales, hasta 9.999.999.999,99.
CREATE DOMAIN kiosco.dinero AS NUMERIC(12,2)
    CHECK (VALUE >= 0);

-- Cantidad vendida/comprada: 3 decimales para productos por peso (0,250 kg).
CREATE DOMAIN kiosco.cantidad AS NUMERIC(12,3)
    CHECK (VALUE > 0);

-- Validación mínima de formato. La validación real de un email es mandarle un mail.
-- Un CHECK de dominio se cumple si el valor es NULL: la columna sigue siendo opcional.
CREATE DOMAIN kiosco.email AS VARCHAR(120)
    CHECK (VALUE ~* '^[^@\s]+@[^@\s]+\.[^@\s]+$');

-- CUIT argentino con guiones: 30-71234567-8
CREATE DOMAIN kiosco.cuit AS CHAR(13)
    CHECK (VALUE ~ '^\d{2}-\d{8}-\d$');
