-- =====================================================================
-- SEGURIDAD | Auditoría de operaciones (tabla, función y triggers)
-- Registra automáticamente cualquier INSERT, UPDATE o DELETE realizado
-- sobre las tablas principales de ventas: pago y tique.
--
-- Nota importante:
--   No confundir esta tabla (auditoria_operaciones) con la tabla previa
--   de la semana 6 (auditoria_venta_tique), la cual se conserva intacta.
--
-- Orden recomendado de ejecución:
--   1. roles_usuarios.sql
--   2. auditoria.sql
--   3. privilegios.sql
--   (Este script también asegura sus propios permisos si se ejecuta después
--    de privilegios.sql.)
-- =====================================================================

-- 1. Limpieza previa para permitir re-ejecución sin errores -----------
DROP TRIGGER  IF EXISTS trg_auditar_pago  ON pago;
DROP TRIGGER  IF EXISTS trg_auditar_tique ON tique;
DROP FUNCTION IF EXISTS tf_auditar_operacion();
DROP TABLE    IF EXISTS auditoria_operaciones;


-- 2. Tabla de auditoría de operaciones --------------------------------
CREATE TABLE auditoria_operaciones (
    idauditoria      BIGINT       GENERATED ALWAYS AS IDENTITY,
    tabla_afectada   VARCHAR(50)  NOT NULL,
    operacion        VARCHAR(10)  NOT NULL,
    id_registro      BIGINT       NOT NULL,
    fecha_operacion  TIMESTAMP    NOT NULL DEFAULT CURRENT_TIMESTAMP,
    usuario_bd       VARCHAR(255) NOT NULL DEFAULT SESSION_USER,
    datos_anteriores JSONB,
    datos_nuevos     JSONB,
    CONSTRAINT pk_auditoria_operaciones PRIMARY KEY (idauditoria),
    CONSTRAINT ck_auditoria_operacion   CHECK (operacion IN ('INSERT', 'UPDATE', 'DELETE')),
    CONSTRAINT ck_auditoria_tabla       CHECK (tabla_afectada IN ('pago', 'tique'))
);


-- 3. Función de trigger con SECURITY DEFINER --------------------------
-- Se define con SECURITY DEFINER para que se ejecute con los permisos de
-- su propietario (postgres). Así, usuarios operativos como usr_ventas
-- pueden disparar el registro de auditoría al operar en pago y tique
-- SIN tener permisos directos (INSERT/UPDATE/DELETE/SELECT) sobre la
-- tabla auditoria_operaciones, evitando que alteren el historial.
-- Se usa SESSION_USER (en lugar de CURRENT_USER) porque dentro de una
-- función SECURITY DEFINER, CURRENT_USER devuelve el dueño de la función,
-- mientras que SESSION_USER conserva el usuario conectado (ej. usr_ventas).
CREATE OR REPLACE FUNCTION tf_auditar_operacion()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
    v_datos_anteriores JSONB;
    v_datos_nuevos     JSONB;
    v_id_registro      BIGINT;
BEGIN
    IF TG_OP = 'INSERT' THEN
        v_datos_anteriores := NULL;
        v_datos_nuevos     := to_jsonb(NEW);
        v_id_registro      := CASE TG_TABLE_NAME
            WHEN 'pago'  THEN (v_datos_nuevos ->> 'idpago')::BIGINT
            WHEN 'tique' THEN (v_datos_nuevos ->> 'idtique')::BIGINT
        END;
    ELSIF TG_OP = 'UPDATE' THEN
        v_datos_anteriores := to_jsonb(OLD);
        v_datos_nuevos     := to_jsonb(NEW);
        v_id_registro      := CASE TG_TABLE_NAME
            WHEN 'pago'  THEN (v_datos_nuevos ->> 'idpago')::BIGINT
            WHEN 'tique' THEN (v_datos_nuevos ->> 'idtique')::BIGINT
        END;
    ELSIF TG_OP = 'DELETE' THEN
        v_datos_anteriores := to_jsonb(OLD);
        v_datos_nuevos     := NULL;
        v_id_registro      := CASE TG_TABLE_NAME
            WHEN 'pago'  THEN (v_datos_anteriores ->> 'idpago')::BIGINT
            WHEN 'tique' THEN (v_datos_anteriores ->> 'idtique')::BIGINT
        END;
    END IF;

    INSERT INTO auditoria_operaciones (
        tabla_afectada,
        operacion,
        id_registro,
        fecha_operacion,
        usuario_bd,
        datos_anteriores,
        datos_nuevos
    ) VALUES (
        TG_TABLE_NAME,
        TG_OP,
        v_id_registro,
        CURRENT_TIMESTAMP,
        SESSION_USER,
        v_datos_anteriores,
        v_datos_nuevos
    );

    IF TG_OP = 'DELETE' THEN
        RETURN OLD;
    ELSE
        RETURN NEW;
    END IF;
END;
$$;


-- 4. Disparadores (triggers) sobre pago y tique -----------------------
CREATE TRIGGER trg_auditar_pago
    AFTER INSERT OR UPDATE OR DELETE ON pago
    FOR EACH ROW
    EXECUTE FUNCTION tf_auditar_operacion();

CREATE TRIGGER trg_auditar_tique
    AFTER INSERT OR UPDATE OR DELETE ON tique
    FOR EACH ROW
    EXECUTE FUNCTION tf_auditar_operacion();


-- 5. Protección de permisos sobre auditoria_operaciones ---------------
-- Nadie tiene acceso público; únicamente rol_administrador puede leerla
-- y administrarla (incluso si este archivo se ejecuta después de privilegios.sql).
REVOKE ALL ON auditoria_operaciones FROM PUBLIC;

DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'rol_administrador') THEN
        GRANT ALL ON auditoria_operaciones TO rol_administrador;
    END IF;
END $$;
