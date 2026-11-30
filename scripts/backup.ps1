# =====================================================================
# backup.ps1 — Backup desde Windows (envoltorio de scripts/backup.sh).
#
#   .\scripts\backup.ps1                  # base kiosco, conserva los últimos 7
#   .\scripts\backup.ps1 -Retencion 30
#
# Los archivos quedan en .\backups\ (carpeta montada en el contenedor).
#
# Por qué NO "docker compose exec db pg_dump -Fc > archivo.dump":
# en Windows PowerShell 5.1 el operador ">" trata la salida como TEXTO y la
# reescribe en UTF-16: un dump binario queda corrupto sin ningún error.
# Por eso pg_dump escribe directamente en la carpeta montada.
# =====================================================================
param(
    [string]$Base = 'kiosco',
    [int]$Retencion = 7
)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

docker compose exec -T db bash /kiosco/scripts/backup.sh $Base $Retencion
if ($LASTEXITCODE -ne 0) { throw "El backup falló (código $LASTEXITCODE)." }
