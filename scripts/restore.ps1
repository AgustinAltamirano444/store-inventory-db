# =====================================================================
# restore.ps1 — Restauración desde Windows (envoltorio de scripts/restaurar.sh).
#
#   .\scripts\restore.ps1 -Archivo kiosco_20261130_120000.dump
#       Restaura en una base NUEVA (kiosco_restore). No toca la original.
#
#   .\scripts\restore.ps1 -Archivo kiosco_20261130_120000.dump -Reemplazar
#       Reemplaza la base kiosco. Pide escribir el nombre para confirmar.
# =====================================================================
param(
    [Parameter(Mandatory = $true)][string]$Archivo,
    [string]$Base = 'kiosco_restore',
    [switch]$Reemplazar
)
$ErrorActionPreference = 'Stop'
Set-Location (Split-Path $PSScriptRoot -Parent)

$nombre = Split-Path $Archivo -Leaf
if (-not (Test-Path (Join-Path 'backups' $nombre))) {
    throw "No existe backups\$nombre"
}

if ($Reemplazar) {
    $Base = 'kiosco'
    Write-Warning "Se va a BORRAR la base '$Base' y reemplazarla por $nombre."
    $confirmacion = Read-Host "Escriba el nombre de la base para confirmar"
    if ($confirmacion -ne $Base) { Write-Host 'Cancelado.'; exit 1 }
    docker compose exec -T -e CONFIRMAR=si db bash /kiosco/scripts/restaurar.sh $nombre $Base
} else {
    docker compose exec -T db bash /kiosco/scripts/restaurar.sh $nombre $Base
}
if ($LASTEXITCODE -ne 0) { throw "La restauración falló (código $LASTEXITCODE)." }
