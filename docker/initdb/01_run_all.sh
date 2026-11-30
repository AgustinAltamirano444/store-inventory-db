#!/bin/bash
# Lo ejecuta la imagen oficial de Postgres solo cuando el volumen está vacío.
# Se usa un .sh (y no un .sql suelto) porque run_all.sql incluye archivos con \ir,
# que resuelve rutas relativas a /kiosco/run_all.sql.
# Sin "set -u": desde Windows el archivo no es ejecutable y la imagen lo "sourcea",
# así que cualquier opción de shell afectaría al entrypoint. Si psql falla,
# el "set -e" del propio entrypoint corta la inicialización.
psql -v ON_ERROR_STOP=1 --username "$POSTGRES_USER" --dbname "$POSTGRES_DB" -f /kiosco/run_all.sql
