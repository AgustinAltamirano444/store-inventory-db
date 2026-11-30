# 08 · Seguridad: roles, permisos y row-level security

```powershell
docker compose exec db psql -U kiosco -d kiosco -q -f /kiosco/tests/test_seguridad.sql
```

```powershell
docker compose exec db psql -U vend_lucia -d kiosco -c "SELECT count(*) FROM ventas"
```

El primer comando corre los 39 casos de seguridad. El segundo es una conexión real como vendedora: devuelve 9.444, sus ventas, no las 43.890 del comercio.

---

## 1. Tres capas, cada una con su propósito

| Capa | Responde a | Dónde |
|---|---|---|
| **GRANT** (tablas, columnas, funciones) | ¿Qué objetos puede usar este rol? | [security/01_roles.sql](../security/01_roles.sql) |
| **Row-level security** | ¿Qué **filas** ve? | [security/02_rls.sql](../security/02_rls.sql) |
| **Funciones `SECURITY DEFINER`** (etapa 6) | ¿Cómo escribe, si no tiene `INSERT`? Por una API que valida | [functions/](../functions/) |

Y por debajo, lo que garantizan las etapas anteriores **para todos, incluido el administrador**: CHECK, triggers de inmutabilidad (K0003) y la guardia de stock (K0002).

---

## 2. Roles

```
kiosco_admin          gestiona maestros y ve la auditoría
  └─ kiosco_encargado   ve todo para reportes, compras y conteos
       └─ kiosco_vendedor   vende, anula lo suyo, registra mermas
```

- **Roles de grupo `NOLOGIN`**: los permisos se dan a los grupos, nunca a personas. Si Lucía pasa a ser encargada, se cambia su grupo y no 40 `GRANT`.
- **Herencia por membresía**: el encargado **es** un vendedor más permisos; el administrador **es** un encargado más permisos.
- **Un usuario de login por empleado**: el nombre es `empleados.usuario`. `CALL sincronizar_usuarios()` crea los que faltan, quita el login a los inactivos (Diego: `role "vend_diego" is not permitted to log in`) y reasigna el grupo si cambió el rol.

### Matriz de permisos (verificada por los tests)

| | Vendedor | Encargado | Admin |
|---|---|---|---|
| Ver catálogo (precio de venta, stock) | ✅ `v_catalogo` | ✅ | ✅ |
| Ver **costos** y ganancia | ❌ (permiso por columna) | ✅ | ✅ |
| Ver ventas | ✅ **solo las suyas** (RLS) | ✅ todas | ✅ todas |
| Email y teléfono de clientes | ❌ | ✅ | ✅ |
| Reportes, vistas materializadas | ❌ | ✅ | ✅ |
| Movimientos de stock | ❌ | ✅ | ✅ |
| Auditoría | ❌ | ❌ | ✅ (solo lectura) |
| `registrar_venta()` | ✅ a su nombre | ✅ | ✅ (en nombre de otro también) |
| `anular_venta()` | ✅ propia y dentro de 15 min | ✅ cualquiera | ✅ |
| `ajustar_stock()` | ✅ solo mermas | ✅ | ✅ |
| `registrar_compra()`, conteo de inventario | ❌ | ✅ | ✅ |
| Alta y modificación de maestros (productos, precios, empleados) | ❌ | ❌ | ✅ |
| `INSERT` directo en ventas | ❌ | ❌ | ❌ |
| `UPDATE` de `stock_actual` | ❌ | ❌ | ❌ |
| `DELETE` de ventas o auditoría | ❌ | ❌ | ❌ |

Las últimas tres filas son la clave: **ni el administrador** escribe ventas fuera de la API, toca el stock sin un movimiento o borra la auditoría. "Gestiona todo" significa gestionar el negocio, no saltearse las reglas.

---

## 3. Decisiones

### Cerrar lo que PostgreSQL abre por defecto

| Por defecto, `PUBLIC` (todos) puede… | Se cambió a |
|---|---|
| Conectarse a la base | Solo los grupos del kiosco (`REVOKE CONNECT … FROM PUBLIC`) |
| Crear tablas temporales | Solo el encargado (los reportes usan vistas temporales) |
| **Ejecutar cualquier función nueva** | Nadie, salvo `GRANT` explícito. También para las funciones futuras: `ALTER DEFAULT PRIVILEGES … REVOKE EXECUTE ON ROUTINES FROM PUBLIC` |

El tercer punto es el menos conocido. Sin él, un vendedor podría llamar a `_operador()` o a `registrar_compra()` por más que nadie se lo haya otorgado. El test lo verifica: `permission denied for function _operador`.

### Permisos por columna

```sql
GRANT SELECT (id_producto, codigo, nombre, ..., precio_venta, stock_actual) ON productos TO kiosco_vendedor;
```

El vendedor no ve `precio_costo`. Hasta un `SELECT * FROM productos` le da error, porque `*` incluye la columna prohibida. Para la caja tiene `v_catalogo`, y para sus tickets `v_mis_ventas`, sin costos ni ganancia. Ese es el "permiso por vista": **cada rol recibe una vista con exactamente lo que necesita**.

Lo mismo con escritura: el admin tiene `UPDATE` sobre todas las columnas de `productos` **excepto `stock_actual`**.

| Protección de `stock_actual` | Contra qué |
|---|---|
| Permiso de columna (etapa 10) | **Seguridad**: alguien que intenta tocarlo a propósito |
| Guardia del trigger K0002 (etapa 5) | **Errores**: código propio con un bug, incluso ejecutado por el dueño |

### Row-level security

```sql
ALTER TABLE ventas ENABLE ROW LEVEL SECURITY;

CREATE POLICY p_ventas_propias ON ventas FOR SELECT TO kiosco_vendedor
    USING (id_empleado = (SELECT kiosco._id_empleado_sesion()));

CREATE POLICY p_ventas_todas ON ventas FOR SELECT TO kiosco_encargado USING (TRUE);

CREATE POLICY p_detalle_visible ON detalle_ventas FOR SELECT TO kiosco_vendedor
    USING (EXISTS (SELECT 1 FROM ventas v WHERE v.id_venta = detalle_ventas.id_venta));
```

- **Denegar por defecto**: con RLS activo, un rol sin una política que le aplique no ve ninguna fila.
- **Las políticas permisivas se combinan con OR**: el encargado es miembro de vendedor (ve las suyas) y además tiene `p_ventas_todas` (ve todas).
- **La regla se escribe una sola vez**: la política de `detalle_ventas` consulta `ventas`, que a su vez está filtrada por RLS. "Ves las líneas de las ventas que podés ver".
- **`(SELECT f())` y no `f()`**: envuelta en un subselect, la función se evalúa una sola vez por consulta (un `InitPlan`) y no una vez por fila. Además, el filtro se convierte en una condición de índice:
  ```
  InitPlan 1 -> Result
  Index Only Scan using ix_ventas_empleado on ventas
    Index Cond: (id_empleado = (InitPlan 1).col1)
  ```
- **Las vistas también filtran** porque tienen `security_invoker` (etapa 7). **Las vistas materializadas no aplican RLS**: se calcularon con los permisos del dueño. Por eso el vendedor no tiene acceso a ellas (`permission denied for materialized view mv_ventas_diarias`).
- **Sin `FORCE ROW LEVEL SECURITY`**: el dueño de la tabla no está sujeto a RLS. Así las funciones `SECURITY DEFINER` (que corren como el dueño) pueden validar el stock y bloquear filas viendo todo, aunque las llame un vendedor que solo ve lo suyo.

### `session_user` en todos lados

`_id_empleado_sesion()`, `_operador()` y la auditoría usan `session_user`, la persona que se conectó, y no `current_user`, que dentro de una función `SECURITY DEFINER` es el dueño. El test lo demuestra:

- El stock que descontó la venta de Lucía (modificado **dentro** de varias funciones y triggers `SECURITY DEFINER`) quedó auditado como **`vend_lucia`**.
- El cambio de precio quedó auditado como **`admin_ricardo`**.

### `sincronizar_usuarios()` no puede apropiarse de un rol ajeno

El procedure corre con permisos de superusuario (crea roles). Si el administrador cargara un empleado con usuario `kiosco` o `postgres`, una versión ingenua le cambiaría los grupos al superusuario o le quitaría el login. La función solo gestiona roles **nuevos** o que **ya pertenecen al kiosco**:

```
[42501] El rol "kiosco" ya existe y no es un usuario del kiosco
```

### Contraseñas y conexiones

- **Ningún script tiene contraseñas** (el test verifica que ningún usuario de empleado tenga una).
- `pg_hba.conf` de la imagen oficial:
  - `local` y `127.0.0.1` → **trust**: solo quien ya entró al contenedor (`docker exec`), es decir, el administrador del servidor.
  - Cualquier otra dirección → **scram-sha-256**. Probado desde otro contenedor por la red: `fe_sendauth: no password supplied`. **Sin contraseña, nadie entra desde afuera.**
- El puerto está publicado solo en `127.0.0.1` (etapa 2).

### Para producción

1. Cada empleado define su contraseña con `\password` (se guarda como hash SCRAM, nunca en texto plano).
2. TLS obligatorio: `hostssl … scram-sha-256` en `pg_hba.conf`.
3. La aplicación se conecta con un usuario por empleado (o por cajero), nunca con el superusuario.
4. Al dar de baja a un empleado, además de `sincronizar_usuarios()`, `pg_terminate_backend()` para cortar sus sesiones abiertas: `NOLOGIN` solo impide las nuevas.
5. Backups cifrados y con acceso restringido (etapa 11): un dump tiene todos los datos, sin RLS.

---

## 4. Tests

[tests/test_seguridad.sql](../tests/test_seguridad.sql) se mete en la piel de cada rol con `SET SESSION AUTHORIZATION`, que cambia `session_user` igual que una conexión real. Cubre 39 casos:
- **Vendedora**: ve solo lo suyo (en tablas y vistas); 11 intentos prohibidos dan `42501`; vende y anula por la API.
- **Encargada**: ve todo, incluidos costos y reportes; no lee la auditoría; registra compras.
- **Admin**: cambia precios, pero no el stock ni la auditoría; alta de empleado con su usuario; intento de apropiarse del superusuario.
- **Auditoría**: queda el nombre de la persona real.

Corre en una transacción con `ROLLBACK`: hasta los roles que crea se deshacen, porque `CREATE ROLE` es transaccional en PostgreSQL. Está integrado en `run_tests.sh`: la suite completa suma **146 casos** más la prueba de concurrencia.

---

## 5. Preguntas probables de entrevista

**¿Qué diferencia hay entre GRANT y row-level security?**
GRANT controla a qué tablas y columnas accede un rol; RLS, a qué filas. Un vendedor tiene SELECT sobre `ventas`, pero RLS le muestra solo las suyas, aunque escriba `SELECT *` sin WHERE desde cualquier programa.

**Si el vendedor no tiene INSERT, ¿cómo vende?**
Por `registrar_venta()`, que es `SECURITY DEFINER`: corre con los permisos del dueño y valida todo. Solo puede vender por el camino que aplica las reglas.

**¿Las funciones SECURITY DEFINER no saltean RLS?**
Sí, porque corren como el dueño de la tabla, y es intencional: para validar el stock tienen que ver todo. Lo que la función devuelve o hace está controlado por su código, y el usuario real se identifica con `session_user`.

**¿Qué riesgo tiene que las funciones sean ejecutables por PUBLIC?**
Que cualquier usuario pueda llamar funciones internas que nadie le otorgó, porque PostgreSQL da EXECUTE a PUBLIC por defecto. Lo revoqué en las existentes y en las futuras con `ALTER DEFAULT PRIVILEGES`.

**¿Una vista materializada respeta RLS?**
No: guarda datos calculados con los permisos del dueño. Por eso el vendedor no tiene acceso a ninguna.
