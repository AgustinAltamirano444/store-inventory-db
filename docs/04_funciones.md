# 04 · Funciones y procedimientos (PL/pgSQL)

La API de negocio de la base. La aplicación de caja no hace `INSERT` en tablas: llama funciones.

```sql
-- Vender: 2 gaseosas (por código de barras) + 1 alfajor con $100 de descuento,
-- $2.000 en efectivo y el saldo con débito.
SELECT kiosco.registrar_venta(
    '[{"codigo": "7790001047292", "cantidad": 2},
      {"id_producto": 15, "cantidad": 1, "descuento": 100}]',
    '[{"medio": "Efectivo", "monto": 2000}, {"medio": "Tarjeta de débito"}]');

SELECT * FROM kiosco.anular_venta(1234, 'El cliente desistió de la compra');
SELECT kiosco.ajustar_stock(42, -2, 'Botellas rotas', 'merma');
SELECT kiosco.registrar_conteo(42, 17);                         -- "conté 17"
SELECT kiosco.registrar_compra(1, 'A-0001-00012345',
    '[{"codigo": "7790001047292", "cantidad": 24, "costo_unitario": 1050}]');
CALL   kiosco.aplicar_conteo_inventario('[{"codigo": "7790...", "contado": 17}, ...]');
```

Suite completa sobre una base descartable, construida desde cero:

```powershell
docker compose exec db bash /kiosco/tests/run_tests.sh
```

```
  [OK]    run_all.sql (2196 ventas de prueba)
  [OK]    test_restricciones: 19 casos
  [OK]    test_triggers: 27 casos
  [OK]    test_funciones: 48 casos
  [OK]    B esperó 1541 ms al lock de A y luego recibió: Stock insuficiente: "Última unidad" (disponible 0, pedido 1)
  [OK]    unidades vendidas = 1, stock final = 0
SUITE OK
```

---

## 1. Reparto de responsabilidades: triggers vs funciones

| Capa | Qué garantiza | Ejemplo |
|---|---|---|
| **CHECK / FK / UNIQUE** | Que cada fila sea válida por sí misma | precio > 0, stock ≥ 0 |
| **Triggers** (etapa 5) | Invariantes que **ningún camino** puede saltearse | stock = movimientos; anular devuelve stock |
| **Funciones** (esta etapa) | **Casos de uso**: validar la entrada, controlar permisos, bloquear en orden, devolver errores útiles | registrar una venta completa |

Las funciones son cortas porque **no repiten lo que ya hacen los triggers**: `registrar_venta()` no descuenta stock ni escribe movimientos, solo inserta la cabecera, las líneas y los pagos. Si mañana alguien escribe otra función de venta y se olvida de algo, los triggers igual lo cubren.

---

## 2. `registrar_venta()`

| Paso | Qué hace | Por qué |
|---|---|---|
| 1 | Valida la forma del JSON, los productos y los medios de pago | Error claro **antes** de bloquear nada |
| 2 | `FOR UPDATE` sobre los productos, **ordenado por id** | Concurrencia sin deadlocks (docs/02) |
| 3 | Valida activo y stock **informando todos los problemas juntos** | La cajera ve la lista completa de una vez, no de a uno |
| 4 | Inserta la cabecera y las líneas **sin precio** | El trigger completa el precio y el costo vigentes |
| 5 | Pagos: uno puede omitir el monto y se completa con el saldo | Lo normal es "todo en efectivo": es el valor por defecto |
| — | Devuelve `id_venta` | |

Ejemplos reales de mensajes (salida de `test_funciones.sql`):

```
[K0001] Stock insuficiente: "Test A" (disponible 8, pedido 50); "Test B" (disponible 2, pedido 9)
[K0005] Los pagos ($1) no coinciden con el total de la venta ($500.00)
[42501] El usuario "kiosco" no es un empleado: indique p_id_empleado
```

**Productos repetidos:** escanear dos veces el mismo alfajor genera **una** línea con cantidad 2. `_items_venta()` agrupa por producto. Es un requisito de la PK `(id_venta, id_producto)` y además evita líneas duplicadas en los reportes.

---

## 3. `anular_venta()`: permisos con reglas de negocio

| Rol | Puede anular |
|---|---|
| encargado / administrador | Cualquier venta, en cualquier momento |
| vendedor | Solo **sus** ventas y dentro de los **15 minutos** ("me equivoqué al cobrar") |

Este tipo de regla **no se puede expresar con `GRANT`**: depende de los datos (de quién es la venta, cuándo se hizo). Por eso vive en la función. Además:

- Bloquea la venta con `FOR UPDATE`: dos anulaciones simultáneas se serializan y la segunda recibe "ya fue anulada" (K0003).
- La devolución del stock la hace el trigger. La función decide **quién** puede anular y deja constancia de quién, cuándo y por qué.
- Devuelve `(lineas_devueltas, importe_a_reintegrar)`: lo que la cajera necesita saber.

---

## 4. `ajustar_stock()`, `registrar_conteo()` y el procedure de inventario

- **Merma** (rotura, vencimiento): la puede registrar cualquier empleado y siempre resta.
- **Ajuste** (corrección de inventario): solo un encargado o un administrador.
- **`registrar_conteo(producto, contado)`**: calcula la diferencia con el sistema **con la fila bloqueada**. Sin `FOR UPDATE`, una venta entre la lectura y el ajuste haría que la diferencia calculada fuera incorrecta. El motivo queda autoexplicativo: `Conteo de inventario: sistema 11, contado 7`.

### FUNCTION vs PROCEDURE

| | FUNCTION | PROCEDURE |
|---|---|---|
| Se invoca con | `SELECT f(...)` | `CALL p(...)` |
| Devuelve valores | Sí | Solo parámetros `OUT` |
| Transacción | Corre **dentro** de la de quien la llama | Puede hacer **`COMMIT` / `ROLLBACK`** adentro |
| Uso en este proyecto | Todos los casos de uso | `aplicar_conteo_inventario` |

**¿Por qué el conteo es un PROCEDURE?** Un conteo general recorre cientos de productos. Como función, todo correría en una sola transacción que **mantiene bloqueados los productos ya contados hasta el final**: la caja no podría vender esos productos mientras dure el proceso. El procedure hace `COMMIT` cada `p_lote` productos, libera los bloqueos y conserva lo avanzado si algo falla. Para no dejar un conteo aplicado a medias por un código mal escrito, **valida todo antes del primer COMMIT**.

Restricciones de PostgreSQL que el test verifica:
- Un `CALL` dentro de `BEGIN ... COMMIT` no puede hacer COMMIT: devuelve el error `2D000 invalid_transaction_termination`.
- Un procedure con COMMIT **no puede ser `SECURITY DEFINER` ni tener cláusulas `SET`**. Por eso califica todo con `kiosco.` y delega los permisos en `registrar_conteo()` → `ajustar_stock()`, que sí son `SECURITY DEFINER`.

---

## 5. Decisiones transversales

| Decisión | Por qué |
|---|---|
| **Parámetros en JSONB** | Una venta tiene N líneas y M pagos. Un JSON es lo que manda cualquier frontend o API, y `jsonb_to_recordset()` lo convierte en filas. La alternativa son arrays paralelos (`int[]`, `numeric[]`), frágiles y difíciles de leer. |
| **`SECURITY DEFINER`** | En la etapa 10 el vendedor tiene `EXECUTE` sobre `registrar_venta()` pero **ningún permiso de `INSERT`** sobre las tablas: solo puede vender por el camino validado. |
| **`SET search_path = kiosco, pg_temp`** | Obligatorio con `SECURITY DEFINER`: si no, un usuario podría crear un objeto con el mismo nombre en su esquema y la función lo usaría con permisos elevados. |
| **`SET lock_timeout = '5s'`** en la función | Si otra caja retiene un producto, la venta falla en 5 s (`55P03`) en vez de dejar la pantalla congelada. Se declara en la función: no depende de que la app lo configure. |
| **Quién opera: `_operador()`** | Si quien se conecta es un empleado, es él, y no puede operar en nombre de otro salvo que sea administrador. Si es una conexión técnica (el DBA, un script), tiene que decir en nombre de quién opera. Así **cada venta queda atribuida a una persona**. |
| **SQLSTATE estándar + propios** | Se usa el código estándar cuando existe (`22023` parámetro inválido, `42501` sin permiso, `P0002` no encontrado, `23505` duplicado) y la clase `K0` para las reglas del negocio. La app reacciona según el código, no según el texto. |
| **Prefijo `_` en las funciones internas** | `_operador`, `_items_venta`: no son API. En la etapa 10 se les quita `EXECUTE` a `PUBLIC`, porque **por defecto PostgreSQL da EXECUTE de toda función nueva a todos los usuarios**. |

---

## 6. Tests

- [tests/test_funciones.sql](../tests/test_funciones.sql): 48 casos que cubren el camino feliz, cada validación, los permisos por rol, la anulación con devolución de stock, el conteo y el procedure. Termina verificando dos invariantes **sobre toda la base**: stock = movimientos, y pagos = total en todas las ventas.
- [tests/run_tests.sh](../tests/run_tests.sh): construye `kiosco_test` desde cero, corre las 3 suites y una **prueba de concurrencia real** (dos `registrar_venta()` por la última unidad: B espera unos 1,5 s el lock de A y recibe K0001). Después borra la base. **Sale con código distinto de 0 si algo falla**, así se puede usar tal cual en CI.

---

## 7. Preguntas probables de entrevista

**¿Por qué usar funciones en la base y no hacer todo en la aplicación?**
Las reglas que protegen los datos (stock, inmutabilidad) están en la base para que ningún cliente pueda saltearlas. Las funciones agregan los casos de uso transaccionales con los permisos adecuados: el vendedor no tiene `INSERT` en las tablas, solo puede vender por el camino validado. La lógica de presentación sigue en la aplicación.

**¿Cuándo usás un PROCEDURE en lugar de una FUNCTION?**
Cuando necesito controlar la transacción desde adentro. El conteo de inventario hace COMMIT por lotes para no bloquear la caja durante todo el proceso. Para el resto uso funciones, porque devuelven un valor y forman parte de la transacción de quien las llama.

**¿Qué riesgo tiene `SECURITY DEFINER`?**
La función corre con los privilegios de su dueño. Si no se fija el `search_path`, un usuario puede "inyectar" una tabla o función con el mismo nombre en su esquema y lograr que la función la use. Por eso todas llevan `SET search_path`. Además, adentro `current_user` es el dueño: para saber quién opera se usa `session_user`.

**¿Por qué la validación de stock está en la función y también en el trigger?**
Tienen propósitos distintos. La función informa **todos** los productos sin stock en un solo mensaje, para la cajera. El trigger es la garantía: si otra función o un script se saltea la validación, el trigger igual frena la venta.
