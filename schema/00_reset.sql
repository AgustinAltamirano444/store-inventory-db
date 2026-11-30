-- =====================================================================
-- 00_reset.sql — Borra y recrea el esquema completo.
-- Hace todo el proyecto re-ejecutable: cada corrida parte de cero.
-- Los roles (etapa 10) son objetos del clúster, no del esquema: no se
-- borran acá y su script es idempotente por separado.
-- =====================================================================

DROP SCHEMA IF EXISTS kiosco CASCADE;
CREATE SCHEMA kiosco;
COMMENT ON SCHEMA kiosco IS 'Sistema de ventas y control de stock de un kiosco/almacén';

-- Configuración por defecto de la base (aplica a las conexiones nuevas).
-- ALTER DATABASE no acepta current_database() directo: se arma con format().
DO $$
BEGIN
    EXECUTE format('ALTER DATABASE %I SET timezone = %L',
                   current_database(), 'America/Argentina/Buenos_Aires');
    EXECUTE format('ALTER DATABASE %I SET search_path = kiosco, public',
                   current_database());
    -- Costo relativo de leer una página "al azar" vs secuencial. El valor
    -- por defecto (4) supone discos mecánicos; en SSD el acceso aleatorio
    -- cuesta casi lo mismo. Con 4, el planificador descarta índices que en
    -- SSD convienen (etapa 9: "ventas del mes de un vendedor" 29 -> 10 ms).
    EXECUTE format('ALTER DATABASE %I SET random_page_cost = 1.1', current_database());
END $$;

-- Y para la sesión actual, que ya estaba abierta.
SET timezone = 'America/Argentina/Buenos_Aires';
SET search_path = kiosco, public;
