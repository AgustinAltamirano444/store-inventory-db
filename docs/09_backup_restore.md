# 09 · Backup y restore

> Un backup que nunca se restauró no es un backup: es una esperanza.

| Desde Windows | Qué hace |
|---|---|
| `.\scripts\backup.ps1` | Backup en `backups\` (conserva los últimos 7) |
| `.\scripts\restore.ps1 -Archivo kiosco_AAAAMMDD_HHMMSS.dump` | Restaura en una base **nueva** (`kiosco_restore`) |
| `.\scripts\restore.ps1 -Archivo … -Reemplazar` | Reemplaza la base `kiosco` (pide confirmación escrita) |
| `docker compose exec db bash /kiosco/scripts/verificar_backup.sh` | **Backup + restore + comparación completa** |

La lógica está en scripts bash que corren dentro del contenedor ([backup.sh](../scripts/backup.sh), [restaurar.sh](../scripts/restaurar.sh), [verificar_backup.sh](../scripts/verificar_backup.sh)). Los `.ps1` son envoltorios para Windows.

---

## 1. Qué se guarda

| Archivo | Herramienta | Contenido |
|---|---|---|
| `kiosco_AAAAMMDD_HHMMSS.dump` | `pg_dump --format=custom --compress=zstd` | Esquema, datos, funciones, triggers, vistas, políticas de RLS, permisos sobre objetos y configuración de la base: **267 objetos, 2,6 MB, ~0,5 s** |
| `globals_AAAAMMDD_HHMMSS.sql` | `pg_dumpall --globals-only` | **Roles** y sus membresías |

**¿Por qué dos archivos?** Los roles (`kiosco_vendedor`, `vend_lucia`, …) son objetos del **clúster**, no de la base, y `pg_dump` no los incluye. Si se restaura solo el `.dump` en un servidor nuevo, los `GRANT` y las políticas de RLS no tienen a quién apuntar. En un desastre, se restaura primero `globals_*.sql` y después el `.dump`.

### Formatos de `pg_dump`

| Formato | Ventajas | Cuándo |
|---|---|---|
| plain (`.sql`) | Legible, se restaura con `psql` | Bases chicas, revisar el contenido, migrar a otra versión |
| **custom** (`-Fc`) ✅ | **Comprimido**, restauración **paralela** (`-j`), restauración **selectiva** (`-t`, `-L`) | El caso general: el usado acá |
| directory (`-Fd`) | Como custom, pero también el **dump** es paralelo | Bases grandes |

---

## 2. La verificación automática

```
== 2. Restauración en 'kiosco_verif' ==
Restaurado 'kiosco_20261130_155457.dump' en la base 'kiosco_verif' en 1463 ms

== 3. Comparación original vs restaurada ==
  [IDÉNTICO]  tablas      (17 líneas comparadas)
  [IDÉNTICO]  secuencias  (11 líneas comparadas)
  [IDÉNTICO]  objetos     (7 líneas comparadas)
  [IDÉNTICO]  permisos    (330 líneas comparadas)
  [IDÉNTICO]  config      (4 líneas comparadas)

== 4. ¿Funciona la base restaurada? ==
  [OK]  test_triggers sobre kiosco_verif: 27 casos
  [OK]  test_seguridad sobre kiosco_verif: 39 casos

BACKUP VERIFICADO: kiosco_20261130_155457.dump restaura una base idéntica y funcional.
```

| Huella | Cómo se compara |
|---|---|
| tablas | Por cada tabla y vista materializada: cantidad de filas + **md5 de todas las filas** ordenadas. Una sola fila distinta cambia el hash. |
| secuencias | `last_value` de cada una: la próxima venta tiene que seguir desde el mismo número |
| objetos | Cantidad de funciones, triggers, políticas de RLS, tablas con RLS, índices, vistas y restricciones |
| permisos | Los 330 permisos de tabla, columna y función de los roles del kiosco |
| config | `ALTER DATABASE … SET` y permisos de la base (CONNECT, TEMPORARY) |

Que los datos estén **no alcanza**: la base tiene que funcionar. Por eso se corren los tests de triggers y de seguridad **sobre la copia restaurada**. Así se prueba que los triggers disparan, que la RLS filtra y que los permisos por columna siguen vigentes.

El script sale con código distinto de 0 si algo difiere. Se puede programar junto al backup.

---

## 3. La trampa de restaurar en otra base

Restaurar "al costado" es lo más común (para recuperar algo puntual sin tocar la base en uso). Con un `pg_restore -d otra_base` simple pasan dos cosas que **no dan ningún error**.

**1. Se pierde la configuración de la base** (`ALTER DATABASE … SET`). Va atada al nombre original y solo se aplica con `--create`:

```
-- conectada como vend_lucia a la base restaurada "a secas"
   search_path
-----------------
 "$user", public

ERROR:  relation "ventas" does not exist
```

Lo engañoso es que **el DBA no lo ve**: conectado como `kiosco`, `"$user"` se resuelve al esquema `kiosco` (tienen el mismo nombre) y todo parece funcionar. Falla para todos los demás usuarios, o sea, en producción.

**2. Se pierden los permisos de la base**, que vuelven a los valores por defecto, más abiertos:

```
    datname    |                         permisos
---------------+------------------------------------------------------------------------
 kiosco        | {kiosco=CTc/kiosco,kiosco_vendedor=c/kiosco,kiosco_encargado=T/kiosco}
 kiosco_trampa | NULL (default: PUBLIC conecta y crea temporales)
```

Es una **regresión de seguridad silenciosa**: cualquier rol del servidor podría conectarse.

**Solución en [restaurar.sh](../scripts/restaurar.sh):** extrae del propio backup las sentencias `ALTER DATABASE` y `GRANT/REVOKE … ON DATABASE` (`pg_restore --create --file=-`), cambia el nombre de la base y las aplica. La verificación lo confirma: `config [IDÉNTICO]`.

---

## 4. Escenarios

### Recuperar algo puntual (lo más frecuente)

"Ayer alguien cambió mal 30 precios" o "necesito ver cómo estaba el stock el lunes". **No** se restaura sobre la base en uso, porque se perdería todo lo vendido desde el backup:

```powershell
.\scripts\restore.ps1 -Archivo kiosco_20261129_030000.dump
```

Eso deja una base `kiosco_restore` al costado: se consulta, se comparan los datos y se corrige en la base real solo lo necesario.

El formato custom también permite extraer **una sola tabla**:

```sh
pg_restore --list kiosco_….dump | grep 'TABLE DATA'
#   3801; 0 25677 TABLE DATA kiosco productos kiosco
pg_restore --data-only -t productos -f productos.sql kiosco_….dump
#   COPY kiosco.productos (id_producto, codigo, nombre, ...) FROM stdin;
```

### Desastre: reemplazar la base completa

```powershell
.\scripts\restore.ps1 -Archivo kiosco_20261130_155457.dump -Reemplazar
```

1. Pide **escribir el nombre de la base** para confirmar (un `-y` se escribe sin pensar; un nombre, no).
2. Corta las sesiones abiertas (`pg_terminate_backend`): no se puede borrar una base en uso.
3. `pg_restore --create --clean`: borra y recrea la base **con** su configuración y sus permisos.

Resultado verificado: **1,8 s**, el hash de los datos es idéntico al original (`7246d21b…`), `random_page_cost` y la zona horaria restaurados, y la RLS funcionando (`vend_lucia ve 9444 ventas`).

### Servidor nuevo (perdí la máquina)

```sh
psql -U kiosco -d postgres -f globals_AAAAMMDD_HHMMSS.sql             # 1. roles
pg_restore -U kiosco --create -d postgres kiosco_AAAAMMDD_HHMMSS.dump  # 2. base completa
```

---

## 5. Detalles que importan

- **Durante la restauración los triggers no disparan.** `pg_dump` ordena el archivo así: tablas → datos (`COPY`) → índices, restricciones y **triggers** al final. Si los triggers existieran durante la carga, cada línea de venta restaurada volvería a descontar stock y a escribir movimientos y auditoría. (Con `--data-only` sobre tablas existentes hace falta `--disable-triggers`.)
- **Las vistas materializadas se restauran con datos:** el archivo trae un `REFRESH` por cada una (`MATERIALIZED VIEW DATA`).
- **Restauración paralela** (`-j 4`): con formato custom, los datos y los índices de distintas tablas se cargan en 4 procesos.
- **Consistencia sin frenar el negocio:** `pg_dump` lee todo desde **una sola foto** (snapshot, transacción `REPEATABLE READ`). Las ventas que entran durante el backup no lo afectan ni quedan "a medias", y el backup no bloquea las ventas.
- **RLS y `pg_dump`:** el backup lo hace el dueño (no sujeto a RLS). Si lo hiciera un rol sujeto a RLS, `pg_dump` falla a propósito en lugar de generar un backup incompleto sin avisar.
- **PowerShell 5.1 y archivos binarios:** `docker compose exec db pg_dump -Fc > archivo.dump` **corrompe** el dump, porque `>` reescribe la salida como texto UTF-16, sin ningún error. Por eso `pg_dump` escribe directamente en `/backups`, una carpeta montada desde el proyecto.
- **Retención:** `backup.sh kiosco 7` conserva los últimos 7 y borra los más viejos, junto con sus `globals`.

---

## 6. Para producción

| Tema | Recomendación |
|---|---|
| **Programación** | Programador de tareas de Windows: `schtasks /Create /TN "Backup kiosco" /SC DAILY /ST 03:00 /TR "powershell -NoProfile -File <ruta>\scripts\backup.ps1"`. En Linux, cron. Conviene correr `verificar_backup.sh` al menos una vez por semana. |
| **Regla 3-2-1** | 3 copias, en 2 medios distintos, 1 fuera del local (nube o disco que se lleva el dueño). Un backup en el mismo disco que la base no sirve si se rompe el disco. |
| **Cifrado** | El `.dump` tiene todos los datos, sin RLS ni permisos de columna: los costos, los clientes, todo. Hay que cifrarlo antes de sacarlo del servidor (por ejemplo, `age` o `gpg`). |
| **RPO** (cuánto puedo perder) | Con un backup diario, hasta un día de ventas. Para perder segundos: **archivado continuo de WAL** + `pg_basebackup` (*point-in-time recovery*), que permite volver al estado de las 14:32:05. Es el paso siguiente si el negocio lo justifica. |
| **RTO** (cuánto tardo en volver) | Medido: **1,8 s** para restaurar la base completa (2,6 MB). El tiempo real lo dominan la detección del problema y la decisión, no el restore. |

---

## 7. Preguntas probables de entrevista

**¿Cómo sabés que tus backups funcionan?**
Porque los restauro automáticamente en otra base y comparo tabla por tabla (filas + md5), secuencias, objetos, permisos y configuración. Además corro los tests sobre la copia: tiene que funcionar, no solo tener datos.

**¿Qué no incluye pg_dump?**
Los roles y los tablespaces, que son del clúster. Para eso está `pg_dumpall --globals-only`. Y si se restaura en una base con otro nombre sin `--create`, la configuración y los permisos de la base tampoco se aplican: lo encontré y lo resuelve el script.

**¿El backup bloquea las ventas?**
No. `pg_dump` trabaja sobre un snapshot: ve la base como estaba al empezar, sin bloquear escrituras. El backup es consistente aunque entren ventas mientras corre.

**¿Por qué no disparan los triggers al restaurar?**
Porque `pg_dump` crea los triggers después de cargar los datos. Si no, al restaurar cada venta se volvería a descontar el stock.

**¿Qué diferencia hay entre un backup lógico y PITR?**
El lógico (`pg_dump`) es una foto de un momento: se pierde lo posterior al último backup. PITR combina un backup físico con el archivo continuo del WAL y permite restaurar a cualquier segundo. Para un kiosco, un dump diario verificado es razonable; para un sistema que no puede perder ventas, PITR.
