-- =====================================================================
-- 01_catalogos.sql — Proveedores, categorías, medios de pago, empleados.
-- Nombres y CUITs ficticios.
-- =====================================================================

INSERT INTO kiosco.proveedores (razon_social, cuit, telefono, email, direccion) VALUES
('Distribuidora Bebidas del Sur S.A.',   '30-71523844-6', '011-4302-1100', 'pedidos@bebidasdelsur.example.com',  'Av. Mitre 2450, Avellaneda'),
('Golosinera Mayorista S.R.L.',          '30-70988123-4', '011-4911-5566', 'ventas@golosinera.example.com',       'Av. Sáenz 870, CABA'),
('Lácteos La Pradera S.A.',              '30-69874512-0', '02362-44-1020', 'comercial@lapradera.example.com',     'Ruta 7 km 260, Junín'),
('Fiambrería El Ahumadero S.R.L.',       '30-71234098-2', '011-4755-3344', 'pedidos@elahumadero.example.com',     'Ayacucho 1540, San Martín'),
('Mayorista Almacén Central S.A.',       '30-70456321-8', '011-4209-8800', 'compras@almacencentral.example.com',  'Av. Calchaquí 3900, Quilmes'),
('Distribuidora Tabacalera Norte S.R.L.','30-71890456-1', '011-4730-2211', 'ventas@tabnorte.example.com',         'Av. Márquez 1200, San Isidro'),
('Panificadora San Martín',              '20-28456123-7', '011-4713-9090', NULL,                                  'Belgrano 455, Villa Ballester'),
('Frío Express S.R.L.',                  '30-71122334-5', '011-4699-1234', 'logistica@frioexpress.example.com',   'Camino de Cintura 5500, Lomas de Zamora');

INSERT INTO kiosco.categorias (nombre, descripcion) VALUES
('Bebidas',              'Gaseosas, aguas, jugos, isotónicas y energizantes'),
('Bebidas alcohólicas',  'Cervezas, vinos y aperitivos'),
('Golosinas',            'Alfajores, chocolates, caramelos y chicles'),
('Galletitas',           'Dulces, saladas y de arroz'),
('Snacks',               'Papas fritas, palitos, maní y similares'),
('Lácteos',              'Leches, yogures, quesos untables y postres'),
('Fiambres y quesos',    'Productos al corte, se venden por peso'),
('Almacén',              'Secos, enlatados, aceites, yerba y café'),
('Limpieza',             'Limpieza del hogar y papelería'),
('Perfumería',           'Higiene personal'),
('Cigarrillos',          'Cigarrillos y tabaco'),
('Panadería',            'Panificados envasados'),
('Congelados',           'Helados, congelados y hielo'),
('Kiosco varios',        'Pilas, cargadores, librería y encendedores');

-- Parámetros de generación por categoría (NO son parte del modelo).
--   markup      : precio de venta / costo
--   popularidad : cuánto se vende la categoría en relación con las demás
--   pack        : unidad de compra al proveedor (bulto, o kg para el fiambre)
DROP TABLE IF EXISTS tmp_categoria_gen;
CREATE TEMP TABLE tmp_categoria_gen (
    nombre TEXT, proveedor TEXT, markup NUMERIC, popularidad NUMERIC, pack NUMERIC, perecedero BOOLEAN
);
INSERT INTO tmp_categoria_gen VALUES
('Bebidas',             'Distribuidora Bebidas del Sur S.A.',    1.45, 2.5,  6, FALSE),
('Bebidas alcohólicas', 'Distribuidora Bebidas del Sur S.A.',    1.40, 1.2,  6, FALSE),
('Golosinas',           'Golosinera Mayorista S.R.L.',           1.55, 2.5, 12, FALSE),
('Galletitas',          'Golosinera Mayorista S.R.L.',           1.45, 1.2, 12, FALSE),
('Snacks',              'Golosinera Mayorista S.R.L.',           1.50, 1.5, 10, FALSE),
('Lácteos',             'Lácteos La Pradera S.A.',               1.35, 1.5, 12, TRUE),
('Fiambres y quesos',   'Fiambrería El Ahumadero S.R.L.',        1.50, 0.8,  2, TRUE),
('Almacén',             'Mayorista Almacén Central S.A.',        1.35, 0.8, 10, FALSE),
('Limpieza',            'Mayorista Almacén Central S.A.',        1.40, 0.5,  6, FALSE),
('Perfumería',          'Mayorista Almacén Central S.A.',        1.45, 0.4,  6, FALSE),
('Cigarrillos',         'Distribuidora Tabacalera Norte S.R.L.', 1.12, 3.0, 10, FALSE),
('Panadería',           'Panificadora San Martín',               1.60, 1.0,  6, TRUE),
('Congelados',          'Frío Express S.R.L.',                   1.40, 0.7,  6, FALSE),
('Kiosco varios',       'Distribuidora Tabacalera Norte S.R.L.', 1.70, 0.4,  6, FALSE);

-- medios_pago es una tabla (no un ENUM) justamente para poder sumar "QR" con un INSERT.
INSERT INTO kiosco.medios_pago (nombre, permite_cuotas) VALUES
('Efectivo',        FALSE),   -- id 1
('Tarjeta de débito', FALSE), -- id 2
('Tarjeta de crédito', TRUE), -- id 3
('Transferencia',   FALSE);   -- id 4

-- Plantel: dueño, encargada y vendedores por turno.
-- Diego dejó el comercio hace ~5 meses y lo reemplazó Valentina:
-- los reportes por vendedor muestran esa rotación.
INSERT INTO kiosco.empleados (legajo, nombre, apellido, usuario, rol, fecha_ingreso, activo)
SELECT e.legajo, e.nombre, e.apellido, e.usuario, e.rol::kiosco.rol_empleado,
       CASE WHEN e.legajo = 'E007' THEN p.fin - 150 ELSE p.inicio - e.antiguedad END,
       e.activo
FROM tmp_param p
CROSS JOIN (VALUES
    ('E001', 'Ricardo',   'Gómez',     'admin_ricardo',  'administrador', 3000, TRUE),
    ('E002', 'Silvia',    'Romero',    'enc_silvia',     'encargado',     1800, TRUE),
    ('E003', 'Lucía',     'Fernández', 'vend_lucia',     'vendedor',       900, TRUE),
    ('E004', 'Martín',    'López',     'vend_martin',    'vendedor',       600, TRUE),
    ('E005', 'Camila',    'Díaz',      'vend_camila',    'vendedor',       400, TRUE),
    ('E006', 'Diego',     'Sosa',      'vend_diego',     'vendedor',       300, FALSE),
    ('E007', 'Valentina', 'Ruiz',      'vend_valentina', 'vendedor',         0, TRUE)
) AS e(legajo, nombre, apellido, usuario, rol, antiguedad, activo)
ORDER BY e.legajo;
