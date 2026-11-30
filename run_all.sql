-- =====================================================================
-- run_all.sql — Construye la base completa desde cero.
--
--   docker compose exec db psql -U kiosco -d kiosco -f /kiosco/run_all.sql
--
-- * \ir (include relative) resuelve rutas relativas a ESTE archivo,
--   no al directorio desde el que se llamó a psql.
-- * Todo corre en UNA transacción: en PostgreSQL el DDL es transaccional,
--   así que si un script falla no queda un esquema a medio construir.
-- * El orden no es el de las etapas: los datos se cargan al final, como
--   una migración masiva (con triggers de usuario desactivados) que
--   termina verificando que stock, movimientos y pagos cierren.
-- * Volumen: psql -v escala=5 -f run_all.sql (por defecto 1 ≈ 40.000 ventas).
-- =====================================================================

\set ON_ERROR_STOP on
\set QUIET on
SET client_min_messages = warning;   -- oculta los NOTICE del DROP ... CASCADE

BEGIN;

\echo '>> Esquema'
\ir schema/00_reset.sql
\ir schema/01_tipos_dominios.sql
\ir schema/02_tablas.sql
\ir schema/03_indices_base.sql

-- Etapas siguientes (se habilitan a medida que se construyen):
\echo '>> Funciones'
\ir functions/00_comunes.sql
\ir functions/01_registrar_venta.sql
\ir functions/02_anular_venta.sql
\ir functions/03_ajustar_stock.sql
\ir functions/04_registrar_compra.sql
\echo '>> Triggers'
\ir triggers/01_auditoria.sql
\ir triggers/02_stock.sql
\ir triggers/03_ventas.sql
\ir triggers/04_compras.sql

\echo '>> Vistas'
\ir views/01_vistas.sql
\ir views/02_vistas_materializadas.sql

\echo '>> Datos de prueba'
\ir data/00_inicio_carga.sql
\ir data/01_catalogos.sql
\ir data/02_maestros.sql
\ir data/03_ventas.sql
\ir data/04_compras_stock.sql
\ir data/99_fin_carga.sql

-- Después de la carga: construir un índice de una vez sobre datos ya
-- cargados es más rápido que mantenerlo fila por fila durante la carga.
\echo '>> Índices de rendimiento'
\ir performance/indices.sql

\echo '>> Seguridad'
\ir security/01_roles.sql
\ir security/02_rls.sql

COMMIT;

\echo '>> Listo.'
