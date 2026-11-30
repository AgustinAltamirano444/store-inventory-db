-- =====================================================================
-- 02_tablas.sql — Tablas, en orden de dependencia (padres antes que hijos).
--
-- Convenciones:
--   * PK sustituta GENERATED ALWAYS AS IDENTITY (estándar SQL; impide
--     insertar IDs a mano por error, a diferencia de SERIAL).
--   * Restricciones CON NOMBRE (pk_, fk_, uq_, ck_): el error que ve el
--     usuario dice "ck_productos_precio_venta" y no "productos_check1".
--   * NOT NULL no impide el texto vacío: los nombres llevan además
--     CHECK (btrim(x) <> '').
--   * Las FK quedan en ON DELETE RESTRICT (el default): nada se borra en
--     cascada; las ventas se anulan, los productos se desactivan.
-- =====================================================================

-- ---------------------------------------------------------------------
-- Maestros
-- ---------------------------------------------------------------------

CREATE TABLE kiosco.categorias (
    id_categoria  INT GENERATED ALWAYS AS IDENTITY,
    nombre        VARCHAR(60) NOT NULL,
    descripcion   TEXT,
    CONSTRAINT pk_categorias        PRIMARY KEY (id_categoria),
    CONSTRAINT uq_categorias_nombre UNIQUE (nombre),
    CONSTRAINT ck_categorias_nombre CHECK (btrim(nombre) <> '')
);

CREATE TABLE kiosco.proveedores (
    id_proveedor  INT GENERATED ALWAYS AS IDENTITY,
    razon_social  VARCHAR(120) NOT NULL,
    cuit          kiosco.cuit  NOT NULL,
    telefono      VARCHAR(30),
    email         kiosco.email,
    direccion     VARCHAR(200),
    activo        BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT pk_proveedores              PRIMARY KEY (id_proveedor),
    CONSTRAINT uq_proveedores_cuit         UNIQUE (cuit),
    CONSTRAINT ck_proveedores_razon_social CHECK (btrim(razon_social) <> '')
);

CREATE TABLE kiosco.clientes (
    id_cliente  INT GENERATED ALWAYS AS IDENTITY,
    dni         VARCHAR(10),                       -- opcional
    nombre      VARCHAR(60) NOT NULL,
    apellido    VARCHAR(60) NOT NULL,
    email       kiosco.email,
    telefono    VARCHAR(30),
    fecha_alta  DATE NOT NULL DEFAULT CURRENT_DATE,
    CONSTRAINT pk_clientes        PRIMARY KEY (id_cliente),
    CONSTRAINT uq_clientes_dni    UNIQUE (dni),    -- UNIQUE admite varios NULL
    CONSTRAINT ck_clientes_dni    CHECK (dni ~ '^\d{7,8}$'),
    CONSTRAINT ck_clientes_nombre CHECK (btrim(nombre) <> '' AND btrim(apellido) <> '')
);

CREATE TABLE kiosco.empleados (
    id_empleado    INT GENERATED ALWAYS AS IDENTITY,
    legajo         VARCHAR(10) NOT NULL,
    nombre         VARCHAR(60) NOT NULL,
    apellido       VARCHAR(60) NOT NULL,
    usuario        VARCHAR(63) NOT NULL,
    rol            kiosco.rol_empleado NOT NULL,
    fecha_ingreso  DATE NOT NULL DEFAULT CURRENT_DATE,
    activo         BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT pk_empleados         PRIMARY KEY (id_empleado),
    CONSTRAINT uq_empleados_legajo  UNIQUE (legajo),
    CONSTRAINT uq_empleados_usuario UNIQUE (usuario),
    -- Debe ser un nombre de rol PostgreSQL válido sin comillas (etapa 10, RLS).
    CONSTRAINT ck_empleados_usuario CHECK (usuario ~ '^[a-z_][a-z0-9_]*$'),
    CONSTRAINT ck_empleados_nombre  CHECK (btrim(nombre) <> '' AND btrim(apellido) <> '')
);
COMMENT ON COLUMN kiosco.empleados.usuario IS
    'Nombre del rol de PostgreSQL con el que se conecta; vincula current_user con el empleado';

CREATE TABLE kiosco.medios_pago (
    id_medio_pago   SMALLINT GENERATED ALWAYS AS IDENTITY,
    nombre          VARCHAR(40) NOT NULL,
    permite_cuotas  BOOLEAN NOT NULL DEFAULT FALSE,
    activo          BOOLEAN NOT NULL DEFAULT TRUE,
    CONSTRAINT pk_medios_pago        PRIMARY KEY (id_medio_pago),
    CONSTRAINT uq_medios_pago_nombre UNIQUE (nombre),
    CONSTRAINT ck_medios_pago_nombre CHECK (btrim(nombre) <> '')
);

CREATE TABLE kiosco.productos (
    id_producto     INT GENERATED ALWAYS AS IDENTITY,
    codigo          VARCHAR(20)  NOT NULL,
    nombre          VARCHAR(120) NOT NULL,
    id_categoria    INT          NOT NULL,
    unidad          kiosco.unidad_medida NOT NULL DEFAULT 'unidad',
    precio_costo    kiosco.dinero NOT NULL,
    precio_venta    kiosco.dinero NOT NULL,
    stock_actual    NUMERIC(12,3) NOT NULL DEFAULT 0,
    stock_minimo    NUMERIC(12,3) NOT NULL DEFAULT 0,
    activo          BOOLEAN       NOT NULL DEFAULT TRUE,
    creado_en       TIMESTAMPTZ   NOT NULL DEFAULT now(),
    actualizado_en  TIMESTAMPTZ   NOT NULL DEFAULT now(),
    CONSTRAINT pk_productos              PRIMARY KEY (id_producto),
    CONSTRAINT uq_productos_codigo       UNIQUE (codigo),
    CONSTRAINT fk_productos_categoria    FOREIGN KEY (id_categoria)
                                         REFERENCES kiosco.categorias (id_categoria),
    CONSTRAINT ck_productos_codigo       CHECK (btrim(codigo) <> ''),
    CONSTRAINT ck_productos_nombre       CHECK (btrim(nombre) <> ''),
    -- dinero ya impide negativos; además un precio de venta 0 es un error de carga.
    CONSTRAINT ck_productos_precio_venta CHECK (precio_venta > 0),
    -- Última barrera contra el stock negativo (los triggers dan el mensaje claro).
    CONSTRAINT ck_productos_stock        CHECK (stock_actual >= 0),
    CONSTRAINT ck_productos_stock_minimo CHECK (stock_minimo >= 0)
    -- A propósito NO hay CHECK (precio_venta >= precio_costo): liquidar por
    -- debajo del costo es una decisión comercial válida. Se detecta en un reporte.
);
COMMENT ON COLUMN kiosco.productos.stock_actual IS
    'Caché de SUM(movimientos_stock.cantidad). Solo lo modifican triggers.';
COMMENT ON COLUMN kiosco.productos.precio_costo IS
    'Último costo de compra; lo actualiza el trigger de compras.';

-- ---------------------------------------------------------------------
-- Compras a proveedores
-- ---------------------------------------------------------------------

CREATE TABLE kiosco.compras (
    id_compra        INT GENERATED ALWAYS AS IDENTITY,
    id_proveedor     INT NOT NULL,
    id_empleado      INT NOT NULL,                 -- quién recibió la mercadería
    nro_comprobante  VARCHAR(30) NOT NULL,
    fecha_hora       TIMESTAMPTZ NOT NULL DEFAULT now(),
    CONSTRAINT pk_compras              PRIMARY KEY (id_compra),
    CONSTRAINT fk_compras_proveedor    FOREIGN KEY (id_proveedor)
                                       REFERENCES kiosco.proveedores (id_proveedor),
    CONSTRAINT fk_compras_empleado     FOREIGN KEY (id_empleado)
                                       REFERENCES kiosco.empleados (id_empleado),
    -- Evita cargar dos veces la misma factura (duplicaría el stock).
    CONSTRAINT uq_compras_comprobante  UNIQUE (id_proveedor, nro_comprobante)
);

CREATE TABLE kiosco.detalle_compras (
    id_compra       INT NOT NULL,
    id_producto     INT NOT NULL,
    cantidad        kiosco.cantidad NOT NULL,
    costo_unitario  kiosco.dinero   NOT NULL,
    CONSTRAINT pk_detalle_compras          PRIMARY KEY (id_compra, id_producto),
    CONSTRAINT fk_detalle_compras_compra   FOREIGN KEY (id_compra)
                                           REFERENCES kiosco.compras (id_compra),
    CONSTRAINT fk_detalle_compras_producto FOREIGN KEY (id_producto)
                                           REFERENCES kiosco.productos (id_producto)
);

-- ---------------------------------------------------------------------
-- Ventas
-- ---------------------------------------------------------------------

CREATE TABLE kiosco.ventas (
    id_venta          BIGINT GENERATED ALWAYS AS IDENTITY,
    fecha_hora        TIMESTAMPTZ NOT NULL DEFAULT now(),
    id_cliente        INT,                          -- NULL = consumidor final
    id_empleado       INT NOT NULL,                 -- vendedor
    estado            kiosco.estado_venta NOT NULL DEFAULT 'confirmada',
    anulada_en        TIMESTAMPTZ,
    anulada_por       INT,
    motivo_anulacion  TEXT,
    CONSTRAINT pk_ventas            PRIMARY KEY (id_venta),
    CONSTRAINT fk_ventas_cliente    FOREIGN KEY (id_cliente)
                                    REFERENCES kiosco.clientes (id_cliente),
    CONSTRAINT fk_ventas_empleado   FOREIGN KEY (id_empleado)
                                    REFERENCES kiosco.empleados (id_empleado),
    CONSTRAINT fk_ventas_anulada_por FOREIGN KEY (anulada_por)
                                    REFERENCES kiosco.empleados (id_empleado),
    -- Confirmada => sin datos de anulación. Anulada => los tres completos.
    -- OJO lógica de 3 valores: un CHECK solo rechaza si da FALSE; si da NULL,
    -- ACEPTA. btrim(NULL) <> '' es NULL, por eso el COALESCE (lo detectó
    -- tests/test_restricciones.sql en la primera corrida).
    CONSTRAINT ck_ventas_anulacion CHECK (
        (estado = 'confirmada' AND anulada_en IS NULL AND anulada_por IS NULL
                               AND motivo_anulacion IS NULL)
     OR (estado = 'anulada'    AND anulada_en IS NOT NULL AND anulada_por IS NOT NULL
                               AND COALESCE(btrim(motivo_anulacion), '') <> '')
    ),
    CONSTRAINT ck_ventas_fecha_anulacion CHECK (anulada_en >= fecha_hora)
);
COMMENT ON TABLE kiosco.ventas IS
    'Cabecera del ticket. El total NO se guarda: se deriva del detalle (ver docs/01).';

CREATE TABLE kiosco.detalle_ventas (
    id_venta         BIGINT NOT NULL,
    id_producto      INT    NOT NULL,
    cantidad         kiosco.cantidad NOT NULL,
    precio_unitario  kiosco.dinero   NOT NULL,      -- precio al momento de la venta
    costo_unitario   kiosco.dinero   NOT NULL,      -- costo al momento de la venta
    descuento        kiosco.dinero   NOT NULL DEFAULT 0,
    CONSTRAINT pk_detalle_ventas          PRIMARY KEY (id_venta, id_producto),
    CONSTRAINT fk_detalle_ventas_venta    FOREIGN KEY (id_venta)
                                          REFERENCES kiosco.ventas (id_venta),
    CONSTRAINT fk_detalle_ventas_producto FOREIGN KEY (id_producto)
                                          REFERENCES kiosco.productos (id_producto),
    CONSTRAINT ck_detalle_ventas_descuento CHECK (descuento <= cantidad * precio_unitario)
);
COMMENT ON COLUMN kiosco.detalle_ventas.precio_unitario IS
    'Snapshot del precio: no es redundancia, es el precio pactado en ESA venta.';

CREATE TABLE kiosco.pagos (
    id_pago        BIGINT   GENERATED ALWAYS AS IDENTITY,
    id_venta       BIGINT   NOT NULL,
    id_medio_pago  SMALLINT NOT NULL,
    monto          kiosco.dinero NOT NULL,
    cuotas         SMALLINT NOT NULL DEFAULT 1,
    referencia     VARCHAR(40),                     -- nro de operación del posnet/transferencia
    CONSTRAINT pk_pagos         PRIMARY KEY (id_pago),
    CONSTRAINT fk_pagos_venta   FOREIGN KEY (id_venta)
                                REFERENCES kiosco.ventas (id_venta),
    CONSTRAINT fk_pagos_medio   FOREIGN KEY (id_medio_pago)
                                REFERENCES kiosco.medios_pago (id_medio_pago),
    CONSTRAINT ck_pagos_monto   CHECK (monto > 0),
    CONSTRAINT ck_pagos_cuotas  CHECK (cuotas BETWEEN 1 AND 24)
);

-- ---------------------------------------------------------------------
-- Historial de stock
-- ---------------------------------------------------------------------

CREATE TABLE kiosco.movimientos_stock (
    id_movimiento  BIGINT GENERATED ALWAYS AS IDENTITY,
    id_producto    INT NOT NULL,
    fecha_hora     TIMESTAMPTZ NOT NULL DEFAULT now(),
    tipo           kiosco.tipo_movimiento NOT NULL,
    cantidad       NUMERIC(12,3) NOT NULL,          -- con signo: + entra, - sale
    id_venta       BIGINT,
    id_compra      INT,
    id_empleado    INT NOT NULL,
    motivo         TEXT,
    CONSTRAINT pk_movimientos_stock     PRIMARY KEY (id_movimiento),
    CONSTRAINT fk_movimientos_producto  FOREIGN KEY (id_producto)
                                        REFERENCES kiosco.productos (id_producto),
    CONSTRAINT fk_movimientos_venta     FOREIGN KEY (id_venta)
                                        REFERENCES kiosco.ventas (id_venta),
    CONSTRAINT fk_movimientos_compra    FOREIGN KEY (id_compra)
                                        REFERENCES kiosco.compras (id_compra),
    CONSTRAINT fk_movimientos_empleado  FOREIGN KEY (id_empleado)
                                        REFERENCES kiosco.empleados (id_empleado),
    CONSTRAINT ck_movimientos_cantidad  CHECK (cantidad <> 0),
    -- El signo tiene que corresponder al tipo: una merma nunca suma stock.
    CONSTRAINT ck_movimientos_signo CHECK (
        (tipo IN ('compra', 'anulacion_venta') AND cantidad > 0)
     OR (tipo IN ('venta', 'merma')            AND cantidad < 0)
     OR  tipo = 'ajuste'
    ),
    -- "Si y solo si": la igualdad entre dos booleanos.
    CONSTRAINT ck_movimientos_ref_venta  CHECK ((tipo IN ('venta', 'anulacion_venta')) = (id_venta IS NOT NULL)),
    CONSTRAINT ck_movimientos_ref_compra CHECK ((tipo = 'compra') = (id_compra IS NOT NULL)),
    -- COALESCE por el mismo motivo que en ventas: FALSE OR NULL = NULL = "aceptado".
    CONSTRAINT ck_movimientos_motivo     CHECK (tipo NOT IN ('ajuste', 'merma')
                                                OR COALESCE(btrim(motivo), '') <> '')
);
COMMENT ON TABLE kiosco.movimientos_stock IS
    'Fuente de verdad del stock: stock de un producto = SUM(cantidad).';

-- ---------------------------------------------------------------------
-- Auditoría (sin FKs a propósito: debe sobrevivir a lo que audita)
-- ---------------------------------------------------------------------

CREATE TABLE kiosco.auditoria (
    id_auditoria    BIGINT GENERATED ALWAYS AS IDENTITY,
    tabla           VARCHAR(63) NOT NULL,
    id_registro     TEXT        NOT NULL,          -- PK de la fila auditada (los UPDATE guardan solo lo que cambió)
    operacion       VARCHAR(6)  NOT NULL,
    datos_antes     JSONB,
    datos_despues   JSONB,
    usuario_db      VARCHAR(63) NOT NULL DEFAULT session_user,
    fecha_hora      TIMESTAMPTZ NOT NULL DEFAULT clock_timestamp(),
    id_transaccion  BIGINT      NOT NULL DEFAULT txid_current(),
    CONSTRAINT pk_auditoria           PRIMARY KEY (id_auditoria),
    CONSTRAINT ck_auditoria_operacion CHECK (operacion IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT ck_auditoria_datos CHECK (
        (operacion = 'INSERT' AND datos_antes IS NULL     AND datos_despues IS NOT NULL)
     OR (operacion = 'UPDATE' AND datos_antes IS NOT NULL AND datos_despues IS NOT NULL)
     OR (operacion = 'DELETE' AND datos_antes IS NOT NULL AND datos_despues IS NULL)
    )
);
COMMENT ON COLUMN kiosco.auditoria.fecha_hora IS
    'clock_timestamp() y no now(): now() es la hora de INICIO de la transacción.';
