-- =====================================================================
-- 02_maestros.sql — 230 productos y 50 clientes.
--
-- Productos: un catálogo base (producto + variantes de tamaño o sabor)
-- que se expande con unnest(). Nombres genéricos, sin marcas.
-- Precios en ARS vigentes HOY; las ventas pasadas usan precios
-- deflactados por inflación (ver 03_ventas.sql).
-- =====================================================================

DROP TABLE IF EXISTS tmp_catalogo;
CREATE TEMP TABLE tmp_catalogo (
    orden      INT GENERATED ALWAYS AS IDENTITY,
    categoria  TEXT,
    base       TEXT,
    variantes  TEXT[],      -- '' = sin variante (productos al peso)
    precios    NUMERIC[]    -- un precio por variante, o uno solo para todas
);

INSERT INTO tmp_catalogo (categoria, base, variantes, precios) VALUES
-- Bebidas (28)
('Bebidas', 'Gaseosa cola',          '{"500 ml","1,5 L","2,25 L"}',                     '{1500,3200,4300}'),
('Bebidas', 'Gaseosa lima-limón',    '{"500 ml","1,5 L","2,25 L"}',                     '{1400,3000,4000}'),
('Bebidas', 'Gaseosa naranja',       '{"500 ml","1,5 L","2,25 L"}',                     '{1400,2900,3900}'),
('Bebidas', 'Agua mineral sin gas',  '{"500 ml","1,5 L","6 L"}',                        '{900,1500,3800}'),
('Bebidas', 'Agua saborizada',       '{"pomelo 500 ml","manzana 500 ml","naranja 1,5 L","pomelo 1,5 L"}', '{1100,1100,2300,2300}'),
('Bebidas', 'Jugo en caja',          '{"naranja 1 L","durazno 1 L","multifruta 1 L","manzana 200 ml","naranja 200 ml"}', '{1600,1600,1600,700,700}'),
('Bebidas', 'Bebida isotónica',      '{"azul 500 ml","naranja 500 ml","lima 500 ml"}',   '{1800}'),
('Bebidas', 'Energizante',           '{"250 ml","473 ml"}',                             '{2200,3300}'),
('Bebidas', 'Agua tónica',           '{"1,5 L"}',                                       '{2600}'),
('Bebidas', 'Soda en sifón',         '{"2 L"}',                                         '{1300}'),
-- Bebidas alcohólicas (13)
('Bebidas alcohólicas', 'Cerveza rubia',        '{"lata 473 ml","botella 1 L","lata 710 ml"}', '{2100,3400,2900}'),
('Bebidas alcohólicas', 'Cerveza negra',        '{"lata 473 ml","botella 1 L"}',               '{2300,3700}'),
('Bebidas alcohólicas', 'Cerveza IPA',          '{"lata 473 ml"}',                             '{2800}'),
('Bebidas alcohólicas', 'Vino tinto Malbec',    '{"750 ml","1,125 L tetra"}',                  '{6500,2900}'),
('Bebidas alcohólicas', 'Vino blanco Torrontés','{"750 ml"}',                                  '{6000}'),
('Bebidas alcohólicas', 'Fernet',               '{"750 ml","450 ml"}',                         '{14500,9800}'),
('Bebidas alcohólicas', 'Aperitivo amargo',     '{"750 ml"}',                                  '{8900}'),
('Bebidas alcohólicas', 'Sidra',                '{"720 ml"}',                                  '{3500}'),
-- Golosinas (33)
('Golosinas', 'Alfajor simple',        '{"chocolate","blanco","dulce de leche"}',          '{900}'),
('Golosinas', 'Alfajor triple',        '{"chocolate","blanco","mousse"}',                  '{1500}'),
('Golosinas', 'Alfajor de maicena',    '{"unidad"}',                                       '{1200}'),
('Golosinas', 'Chocolate con leche',   '{"25 g","100 g","170 g"}',                         '{1100,3500,5800}'),
('Golosinas', 'Chocolate amargo',      '{"100 g"}',                                        '{3900}'),
('Golosinas', 'Chocolate con almendras','{"100 g"}',                                       '{4300}'),
('Golosinas', 'Caramelos masticables', '{"frutales","menta","surtidos bolsa 150 g"}',      '{100,100,1800}'),
('Golosinas', 'Chicles',               '{"menta","tutti frutti","sin azúcar"}',            '{800,800,1000}'),
('Golosinas', 'Pastillas de menta',    '{"rollo","caja"}',                                 '{700,1300}'),
('Golosinas', 'Turrón de maní',        '{"unidad"}',                                       '{500}'),
('Golosinas', 'Gomitas',               '{"ositos 80 g","lombrices 80 g","surtidas 150 g"}', '{1500,1500,2600}'),
('Golosinas', 'Chupetín',              '{"frutal","con chicle"}',                          '{300,450}'),
('Golosinas', 'Bombón',                '{"dulce de leche","licor"}',                       '{700,900}'),
('Golosinas', 'Barra de cereal',       '{"frutilla","chocolate","light"}',                 '{800}'),
('Golosinas', 'Bocadito',              '{"chocolate","dulce de leche"}',                   '{600}'),
-- Galletitas (17)
('Galletitas', 'Galletitas de agua',   '{"clásicas 300 g","sin sal 300 g","tripack"}',     '{1300,1300,2600}'),
('Galletitas', 'Galletitas dulces',    '{"vainilla","chocolate","limón","coco"}',          '{1400}'),
('Galletitas', 'Galletitas rellenas',  '{"chocolate","frutilla","dulce de leche"}',        '{1600}'),
('Galletitas', 'Galletitas de arroz',  '{"clásicas","sabor queso"}',                       '{1700}'),
('Galletitas', 'Bizcochitos de grasa', '{"200 g"}',                                        '{1500}'),
('Galletitas', 'Crackers integrales',  '{"clásicas","con semillas"}',                      '{1900}'),
('Galletitas', 'Obleas rellenas',      '{"chocolate","frutilla"}',                         '{1300}'),
-- Snacks (15)
('Snacks', 'Papas fritas',     '{"clásicas 80 g","clásicas 150 g","pimienta 80 g","jamón 80 g"}', '{1700,2900,1800,1800}'),
('Snacks', 'Palitos salados',  '{"100 g","200 g"}',                                '{1300,2300}'),
('Snacks', 'Maní salado',      '{"100 g","200 g","japonés 100 g"}',                '{1200,2100,1400}'),
('Snacks', 'Chizitos',         '{"80 g"}',                                         '{1400}'),
('Snacks', 'Nachos',           '{"queso 100 g","clásicos 200 g"}',                 '{1900,2900}'),
('Snacks', 'Mix de frutos secos','{"100 g"}',                                      '{3200}'),
('Snacks', 'Pochoclos',        '{"dulces 100 g","salados 100 g"}',                 '{1300}'),
-- Lácteos (16)
('Lácteos', 'Leche entera',      '{"1 L sachet","1 L larga vida"}',                '{1500,1800}'),
('Lácteos', 'Leche descremada',  '{"1 L sachet","1 L larga vida"}',                '{1500,1800}'),
('Lácteos', 'Yogur bebible',     '{"frutilla 1 L","vainilla 1 L","durazno 200 g"}', '{2600,2600,900}'),
('Lácteos', 'Yogur firme',       '{"frutilla","vainilla"}',                        '{900}'),
('Lácteos', 'Postre de chocolate','{"unidad"}',                                    '{1100}'),
('Lácteos', 'Dulce de leche',    '{"250 g","400 g"}',                              '{2100,3200}'),
('Lácteos', 'Manteca',           '{"100 g","200 g"}',                              '{1600,2900}'),
('Lácteos', 'Queso crema',       '{"290 g"}',                                      '{2800}'),
('Lácteos', 'Crema de leche',    '{"200 ml"}',                                     '{2100}'),
-- Fiambres y quesos, por kg (11)
('Fiambres y quesos', 'Jamón cocido',       '{""}', '{16000}'),
('Fiambres y quesos', 'Jamón crudo',        '{""}', '{32000}'),
('Fiambres y quesos', 'Salame milán',       '{""}', '{22000}'),
('Fiambres y quesos', 'Mortadela',          '{""}', '{9500}'),
('Fiambres y quesos', 'Paleta cocida',      '{""}', '{11000}'),
('Fiambres y quesos', 'Bondiola',           '{""}', '{28000}'),
('Fiambres y quesos', 'Salchichón',         '{""}', '{12000}'),
('Fiambres y quesos', 'Queso de máquina',   '{""}', '{14000}'),
('Fiambres y quesos', 'Queso cremoso',      '{""}', '{12500}'),
('Fiambres y quesos', 'Queso pategrás',     '{""}', '{19000}'),
('Fiambres y quesos', 'Queso azul',         '{""}', '{21000}'),
-- Almacén (33)
('Almacén', 'Fideos secos',      '{"spaghetti 500 g","mostachol 500 g","tirabuzón 500 g","moño 500 g"}', '{1400}'),
('Almacén', 'Arroz',             '{"largo fino 1 kg","doble carolina 1 kg","parboil 1 kg"}', '{2000,2200,2400}'),
('Almacén', 'Harina',            '{"000 1 kg","0000 1 kg","leudante 1 kg"}',       '{1100,1200,1500}'),
('Almacén', 'Azúcar',            '{"1 kg"}',                                       '{1300}'),
('Almacén', 'Yerba mate',        '{"con palo 500 g","con palo 1 kg","sin palo 500 g","compuesta 500 g"}', '{2800,5300,3200,3000}'),
('Almacén', 'Café molido',       '{"250 g","500 g"}',                              '{6000,11000}'),
('Almacén', 'Té',                '{"negro x25","manzanilla x25"}',                 '{1100,1200}'),
('Almacén', 'Aceite de girasol', '{"900 ml","1,5 L"}',                             '{2900,4600}'),
('Almacén', 'Puré de tomate',    '{"520 g"}',                                      '{1100}'),
('Almacén', 'Atún al natural',   '{"170 g"}',                                      '{3200}'),
('Almacén', 'Arvejas en lata',   '{"350 g"}',                                      '{1000}'),
('Almacén', 'Mayonesa',          '{"250 g","500 g"}',                              '{1700,2900}'),
('Almacén', 'Sal fina',          '{"500 g"}',                                      '{900}'),
('Almacén', 'Pan rallado',       '{"500 g"}',                                      '{1300}'),
('Almacén', 'Polenta',           '{"500 g"}',                                      '{1100}'),
('Almacén', 'Mermelada',         '{"durazno 390 g","frutilla 390 g"}',             '{2500}'),
('Almacén', 'Sopa instantánea',  '{"pollo","verdura"}',                            '{800}'),
-- Limpieza (16)
('Limpieza', 'Lavandina',            '{"1 L","2 L"}',                   '{1100,1900}'),
('Limpieza', 'Detergente',           '{"300 ml","750 ml"}',             '{1300,2600}'),
('Limpieza', 'Jabón en polvo',       '{"400 g","800 g"}',               '{2500,4600}'),
('Limpieza', 'Suavizante',           '{"900 ml"}',                      '{2400}'),
('Limpieza', 'Limpiador de pisos',   '{"lavanda 900 ml","pino 900 ml"}', '{1800}'),
('Limpieza', 'Esponja',              '{"unidad","pack x3"}',            '{600,1500}'),
('Limpieza', 'Papel higiénico',      '{"4 rollos","12 rollos"}',        '{2800,7400}'),
('Limpieza', 'Rollo de cocina',      '{"x3"}',                          '{2900}'),
('Limpieza', 'Bolsas de residuos',   '{"50x70 x10"}',                   '{1300}'),
('Limpieza', 'Insecticida',          '{"aerosol 360 ml"}',              '{4500}'),
-- Perfumería (13)
('Perfumería', 'Shampoo',              '{"400 ml"}',                                   '{4200}'),
('Perfumería', 'Acondicionador',       '{"400 ml"}',                                   '{4300}'),
('Perfumería', 'Jabón de tocador',     '{"90 g","pack x3"}',                           '{900,2400}'),
('Perfumería', 'Desodorante',          '{"aerosol hombre","aerosol mujer","roll-on"}', '{3600,3600,2900}'),
('Perfumería', 'Pasta dental',         '{"90 g"}',                                     '{2100}'),
('Perfumería', 'Cepillo de dientes',   '{"medio"}',                                    '{1800}'),
('Perfumería', 'Toallitas femeninas',  '{"x8"}',                                       '{1700}'),
('Perfumería', 'Pañuelos descartables','{"x10"}',                                      '{600}'),
('Perfumería', 'Algodón',              '{"70 g"}',                                     '{1200}'),
('Perfumería', 'Preservativos',        '{"x3"}',                                       '{2600}'),
-- Cigarrillos (7)
('Cigarrillos', 'Cigarrillos rubios',     '{"box 20","común 20","box 10"}', '{4100,3900,2200}'),
('Cigarrillos', 'Cigarrillos mentolados', '{"box 20"}',                     '{4200}'),
('Cigarrillos', 'Cigarrillos suaves',     '{"box 20"}',                     '{4000}'),
('Cigarrillos', 'Tabaco para armar',      '{"30 g"}',                       '{4800}'),
('Cigarrillos', 'Papel para armar',       '{"librito"}',                    '{800}'),
-- Panadería (9)
('Panadería', 'Pan lactal',            '{"blanco","integral"}',    '{2600,2900}'),
('Panadería', 'Pan de hamburguesa',    '{"x4"}',                   '{1900}'),
('Panadería', 'Pan de pancho',         '{"x6"}',                   '{1700}'),
('Panadería', 'Bizcochuelo',           '{"vainilla"}',             '{2700}'),
('Panadería', 'Magdalenas',            '{"x6"}',                   '{1900}'),
('Panadería', 'Medialunas envasadas',  '{"x6"}',                   '{2400}'),
('Panadería', 'Tostadas',              '{"clásicas","integrales"}', '{1800}'),
-- Congelados (8)
('Congelados', 'Helado palito',            '{"agua","crema"}',    '{900,1400}'),
('Congelados', 'Helado',                   '{"1/4 kg","1 kg"}',   '{3500,11000}'),
('Congelados', 'Hamburguesas congeladas',  '{"x4"}',              '{4200}'),
('Congelados', 'Empanadas congeladas',     '{"x12"}',             '{9000}'),
('Congelados', 'Papas congeladas',         '{"1 kg"}',            '{4500}'),
('Congelados', 'Hielo',                    '{"bolsa 2 kg"}',      '{1500}'),
-- Kiosco varios (11)
('Kiosco varios', 'Pilas AA',      '{"x2","x4"}',              '{2400,4400}'),
('Kiosco varios', 'Pilas AAA',     '{"x2"}',                   '{2400}'),
('Kiosco varios', 'Encendedor',    '{"unidad"}',               '{1200}'),
('Kiosco varios', 'Cargador USB',  '{"tipo C"}',               '{9000}'),
('Kiosco varios', 'Cable USB',     '{"tipo C","micro USB"}',   '{5500,4500}'),
('Kiosco varios', 'Fósforos',      '{"caja"}',                 '{500}'),
('Kiosco varios', 'Cuaderno',      '{"tapa blanda 48 h"}',     '{2200}'),
('Kiosco varios', 'Birome',        '{"azul","negra"}',         '{600}');

-- Código EAN-13 válido: prefijo 779 (Argentina) + 9 dígitos + dígito verificador.
-- Verificador: suma de los 12 dígitos con pesos 1,3,1,3...; dígito = (10 - suma % 10) % 10.
CREATE OR REPLACE FUNCTION pg_temp.ean13(p_base TEXT) RETURNS TEXT
LANGUAGE sql IMMUTABLE AS $$
    SELECT p_base || ((10 - sum(substr(p_base, i, 1)::INT * CASE WHEN i % 2 = 0 THEN 3 ELSE 1 END) % 10) % 10)::TEXT
    FROM generate_series(1, 12) AS i
$$;

INSERT INTO kiosco.productos
    (codigo, nombre, id_categoria, unidad, precio_costo, precio_venta, stock_minimo, creado_en)
SELECT
    -- Los productos al peso no tienen EAN: usan un código PLU de balanza.
    CASE WHEN x.al_peso THEN 'PLU-' || lpad(x.n::TEXT, 4, '0')
         ELSE pg_temp.ean13('779' || lpad((x.n * 104729)::TEXT, 9, '0')) END,
    x.nombre,
    k.id_categoria,
    CASE WHEN x.al_peso THEN 'kg' ELSE 'unidad' END::kiosco.unidad_medida,
    round(x.precio / g.markup, 2),
    x.precio,
    CASE WHEN x.al_peso THEN random(1, 3) ELSE g.pack * random(1, 2) END,
    p.inicio - 30
FROM (
    SELECT row_number() OVER (ORDER BY c.orden, v.i) AS n,
           c.categoria,
           CASE WHEN v.variante = '' THEN c.base ELSE c.base || ' ' || v.variante END AS nombre,
           c.precios[least(v.i, cardinality(c.precios))] AS precio,
           v.variante = '' AS al_peso,
           c.orden, v.i
    FROM tmp_catalogo c
    CROSS JOIN LATERAL unnest(c.variantes) WITH ORDINALITY AS v(variante, i)
) AS x
JOIN tmp_categoria_gen g ON g.nombre = x.categoria
JOIN kiosco.categorias k ON k.nombre = x.categoria
CROSS JOIN tmp_param p
ORDER BY x.orden, x.i;

-- Parámetros de simulación por producto.
--   peso:      popularidad. random()^4 concentra las ventas en pocos productos
--              (curva de Pareto realista, para el análisis ABC).
--   dormido:   14 productos que dejan de venderse 4 meses antes del fin
--              (para el reporte "sin rotación en 90 días"); 4 se dan de baja.
--   seguridad: stock que se quiere tener siempre. Algunos quedan por debajo
--              del stock mínimo (para la vista "stock bajo").
DROP TABLE IF EXISTS tmp_producto_gen;
CREATE TEMP TABLE tmp_producto_gen AS
SELECT pr.id_producto, pr.unidad, g.pack, g.perecedero, prov.id_proveedor,
       g.popularidad * power(random()::NUMERIC, 4) + 0.0001 AS peso,
       FALSE AS dormido,
       CASE WHEN pr.unidad = 'kg'
            THEN round(pr.stock_minimo * (0.3 + random()::NUMERIC * 2.2), 2)
            ELSE ceil(pr.stock_minimo * (0.3 + random()::NUMERIC * 2.2)) END AS seguridad
FROM kiosco.productos pr
JOIN kiosco.categorias c      USING (id_categoria)
JOIN tmp_categoria_gen g      ON g.nombre = c.nombre
JOIN kiosco.proveedores prov  ON prov.razon_social = g.proveedor
ORDER BY pr.id_producto;

UPDATE tmp_producto_gen SET dormido = TRUE
WHERE id_producto IN (SELECT id_producto FROM tmp_producto_gen ORDER BY random() LIMIT 14);

UPDATE kiosco.productos SET activo = FALSE
WHERE id_producto IN (SELECT id_producto FROM tmp_producto_gen WHERE dormido ORDER BY id_producto LIMIT 4);

-- ---------------------------------------------------------------------
-- Clientes: 50, todos registrados antes del período simulado.
-- Emails en example.com (dominio reservado para ejemplos: nunca llega a nadie).
-- ---------------------------------------------------------------------
INSERT INTO kiosco.clientes (dni, nombre, apellido, email, telefono, fecha_alta)
SELECT (20000000 + i * 490001)::TEXT,
       n.nombre, a.apellido,
       CASE WHEN r_mail < 0.6
            THEN translate(lower(n.nombre || '.' || a.apellido), 'áéíóúñ', 'aeioun') || i || '@example.com' END,
       CASE WHEN r_tel < 0.8
            THEN '11-' || random(4000, 6999) || '-' || lpad(random(0, 9999)::TEXT, 4, '0') END,
       p.inicio - random(0, 1000)
FROM tmp_param p
CROSS JOIN LATERAL (
    SELECT i, random() AS r_mail, random() AS r_tel,
           random(1, 25) AS i_nom, random(1, 25) AS i_ape
    FROM generate_series(1, 50) AS i
) s
CROSS JOIN LATERAL (SELECT (ARRAY['María','Juan','Sofía','Carlos','Valeria','Jorge','Florencia','Pablo',
        'Romina','Gustavo','Agustina','Fernando','Micaela','Sebastián','Natalia','Hernán','Julieta',
        'Federico','Daniela','Matías','Carolina','Leandro','Paula','Nicolás','Gabriela'])[s.i_nom] AS nombre) n
CROSS JOIN LATERAL (SELECT (ARRAY['González','Rodríguez','Gómez','Fernández','López','Díaz','Martínez',
        'Pérez','García','Sánchez','Romero','Sosa','Álvarez','Torres','Ruiz','Ramírez','Flores','Acosta',
        'Benítez','Medina','Herrera','Suárez','Aguirre','Giménez','Gutiérrez'])[s.i_ape] AS apellido) a
ORDER BY s.i;
