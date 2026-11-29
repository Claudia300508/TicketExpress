-- =====================================================================
-- DEMOSTRACIÓN DE AUDITORÍA DE OPERACIONES (Integrante 2)
-- Ejecutar conectado a la base "ticketexpress" como superusuario (postgres),
-- después de haber ejecutado:
--   1. preparar_bd.sql y script_final.sql (base y procedimientos)
--   2. roles_usuarios.sql
--   3. auditoria.sql
--   4. privilegios.sql
-- =====================================================================
\encoding UTF8

-- 0. Preparación: asegurar que la función 29 tenga fecha futura --------
UPDATE funcion
   SET fecha = CURRENT_DATE + 30
 WHERE idfuncion = 29
   AND fecha + hora < CURRENT_TIMESTAMP + INTERVAL '1 day';

-- Verificar asientos disponibles en la función 29 antes de empezar
SELECT idasiento, precio, estado
  FROM tarifa
 WHERE idfuncion = 29
   AND estado = 'disponible'
 ORDER BY idasiento
 LIMIT 5;


-- 1. Operar como el usuario de ventas (usr_ventas) ---------------------
-- SET SESSION AUTHORIZATION cambia tanto SESSION_USER como CURRENT_USER,
-- igual que iniciar sesión directamente con: psql -U usr_ventas -d ticketexpress
SET SESSION AUTHORIZATION usr_ventas;
SELECT SESSION_USER AS sesion_actual, CURRENT_USER AS usuario_actual;

-- 1a. Registrar una compra de 2 tiques (genera INSERT en pago 301 e INSERT en tiques 501 y 502)
CALL sp_registrar_compra(5, 29, ARRAY[14, 16], 'tarjeta_credito');

-- 1b. Cancelar esa misma compra (genera UPDATE en tiques 501, 502 y UPDATE en pago 301)
CALL sp_cancelar_compra(301);

-- 1c. Comprobar que usr_ventas NO puede leer ni alterar auditoria_operaciones
--     (demuestra por qué tf_auditar_operacion usa SECURITY DEFINER)
SELECT * FROM auditoria_operaciones;
DELETE FROM auditoria_operaciones;

RESET SESSION AUTHORIZATION;


-- 2. Consultar el historial como administrador (usr_admin) -------------
SET SESSION AUTHORIZATION usr_admin;

-- Resumen claro de todas las operaciones registradas automáticamente
SELECT idauditoria,
       tabla_afectada,
       operacion,
       id_registro,
       to_char(fecha_operacion, 'YYYY-MM-DD HH24:MI:SS') AS fecha_hora,
       usuario_bd,
       datos_anteriores ->> 'estado' AS estado_anterior,
       datos_nuevos     ->> 'estado' AS estado_nuevo
  FROM auditoria_operaciones
 ORDER BY idauditoria;

-- Vista detallada del JSONB del último cambio en pago (reembolso)
SELECT idauditoria,
       tabla_afectada,
       operacion,
       usuario_bd,
       jsonb_pretty(datos_anteriores) AS antes,
       jsonb_pretty(datos_nuevos)     AS despues
  FROM auditoria_operaciones
 WHERE tabla_afectada = 'pago'
 ORDER BY idauditoria DESC
 LIMIT 1;

RESET SESSION AUTHORIZATION;
