-- =====================================================================
-- PRUEBAS DE SEGURIDAD, PRIVILEGIOS Y AUDITORÍA (Integrante 3)
-- Base de datos: ticketexpress | Motor: PostgreSQL 18
-- =====================================================================

-- ---------------------------------------------------------------------
-- BLOQUE 1: Validación de usr_ventas (rol_operador_ventas)
-- Evidencia: capturas/07_ventas_permisos_y_bloqueos.png
-- ---------------------------------------------------------------------
SET SESSION AUTHORIZATION usr_ventas;

-- 1A. Lecturas operativas permitidas
SELECT idevento, nombre FROM evento ORDER BY idevento LIMIT 3;
SELECT idusuario, nombre, apellido, correo, estado FROM usuario ORDER BY idusuario LIMIT 3;

-- 1B. Operaciones bloqueadas por privilegios y SECURITY DEFINER
SELECT clave FROM usuario LIMIT 1;
DELETE FROM pago WHERE idpago = 1;
SELECT * FROM auditoria_operaciones LIMIT 1;

-- 1C. Operación permitida que dispara el trigger trg_auditar_pago
BEGIN;
UPDATE pago SET estado = estado WHERE idpago = 1;
COMMIT;

RESET SESSION AUTHORIZATION;


-- ---------------------------------------------------------------------
-- BLOQUE 2: Validación de usr_analista (rol_analista)
-- Evidencia: capturas/08_analista_solo_lectura.png
-- ---------------------------------------------------------------------
SET SESSION AUTHORIZATION usr_analista;

-- 2A. Consulta analítica permitida
SELECT idpago, montototal, estado FROM pago ORDER BY idpago LIMIT 3;

-- 2B. Operaciones restringidas (deben fallar por permiso denegado)
SELECT * FROM usuario LIMIT 1;
INSERT INTO categoria (categoria) VALUES ('Prueba Analista');

RESET SESSION AUTHORIZATION;


-- ---------------------------------------------------------------------
-- BLOQUE 3: Validación de usr_admin (rol_administrador) y Auditoría
-- Evidencia: capturas/09_admin_y_auditoria.png
-- ---------------------------------------------------------------------
SET SESSION AUTHORIZATION usr_admin;

-- 3A. Acceso administrativo completo (incluye columna clave)
SELECT idusuario, usuario, clave FROM usuario ORDER BY idusuario LIMIT 2;

-- 3B. Bitácora de auditoría con desglose de estados JSONB
SELECT idauditoria,
       tabla_afectada,
       operacion,
       id_registro,
       to_char(fecha_operacion, 'YYYY-MM-DD HH24:MI:SS') AS fecha_hora,
       usuario_bd,
       datos_anteriores ->> 'estado' AS estado_anterior,
       datos_nuevos     ->> 'estado' AS estado_nuevo
  FROM auditoria_operaciones
 ORDER BY idauditoria DESC
 LIMIT 10;

RESET SESSION AUTHORIZATION;