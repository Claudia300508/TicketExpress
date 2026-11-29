--
-- PostgreSQL database dump
--

\restrict gHt7UKd3XgDm4Df5KU2D33Sl1q6xBdglANx8v5KJtHh5pZ311rvFaNkQFOrozbR

-- Dumped from database version 18.3
-- Dumped by pg_dump version 18.3

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

DROP DATABASE IF EXISTS ticketexpress;
--
-- Name: ticketexpress; Type: DATABASE; Schema: -; Owner: postgres
--

CREATE DATABASE ticketexpress WITH TEMPLATE = template0 ENCODING = 'UTF8' LOCALE_PROVIDER = libc LOCALE = 'C';


ALTER DATABASE ticketexpress OWNER TO postgres;

\unrestrict gHt7UKd3XgDm4Df5KU2D33Sl1q6xBdglANx8v5KJtHh5pZ311rvFaNkQFOrozbR
\connect ticketexpress
\restrict gHt7UKd3XgDm4Df5KU2D33Sl1q6xBdglANx8v5KJtHh5pZ311rvFaNkQFOrozbR

SET statement_timeout = 0;
SET lock_timeout = 0;
SET idle_in_transaction_session_timeout = 0;
SET transaction_timeout = 0;
SET client_encoding = 'UTF8';
SET standard_conforming_strings = on;
SELECT pg_catalog.set_config('search_path', '', false);
SET check_function_bodies = false;
SET xmloption = content;
SET client_min_messages = warning;
SET row_security = off;

--
-- Name: fn_asientos_disponibles(bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_asientos_disponibles(p_idfuncion bigint) RETURNS integer
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_disponibles INT;
BEGIN
    SELECT COUNT(*)
    INTO v_disponibles
    FROM tarifa t
    WHERE t.idfuncion = p_idfuncion
      AND t.estado = 'disponible';
      
    RETURN v_disponibles;
END;
$$;


ALTER FUNCTION public.fn_asientos_disponibles(p_idfuncion bigint) OWNER TO postgres;

--
-- Name: fn_ingresos_evento(bigint); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.fn_ingresos_evento(p_idevento bigint) RETURNS numeric
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_total_ingresos NUMERIC;
BEGIN
    SELECT COALESCE(SUM(ti.preciopagado), 0)
    INTO v_total_ingresos
    FROM pago p
    JOIN tique ti ON p.idpago = ti.idpago
    JOIN tarifa ta ON ti.idprecio = ta.idtarifa
    JOIN funcion f ON ta.idfuncion = f.idfuncion
    WHERE f.idevento = p_idevento
      AND p.estado = 'completado'
      AND ti.estado != 'cancelado';
      
    RETURN v_total_ingresos;
END;
$$;


ALTER FUNCTION public.fn_ingresos_evento(p_idevento bigint) OWNER TO postgres;

--
-- Name: sp_cancelar_compra(bigint); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.sp_cancelar_compra(IN p_idpago bigint)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_estado_pago VARCHAR;
    v_n           INT;
BEGIN
    SELECT estado INTO v_estado_pago FROM pago WHERE idpago = p_idpago FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'El pago % no existe', p_idpago;
    END IF;

    IF v_estado_pago <> 'completado' THEN
        RAISE EXCEPTION 'Solo se pueden cancelar compras completadas (el pago % está %)', p_idpago, v_estado_pago;
    END IF;

    IF EXISTS (SELECT 1 FROM tique WHERE idpago = p_idpago AND estado = 'usado') THEN
        RAISE EXCEPTION 'No se puede cancelar: el pago % tiene tiques ya usados', p_idpago;
    END IF;

    -- Liberar los asientos (las tarifas vuelven a estar disponibles)
    UPDATE tarifa
       SET estado = 'disponible'
     WHERE idtarifa IN (SELECT idprecio FROM tique WHERE idpago = p_idpago AND estado = 'emitido');

    -- Cancelar los tiques (no se borran, para conservar el historial)
    UPDATE tique SET estado = 'cancelado'
     WHERE idpago = p_idpago AND estado = 'emitido';
    GET DIAGNOSTICS v_n = ROW_COUNT;

    IF v_n = 0 THEN
        RAISE EXCEPTION 'El pago % no tiene tiques para cancelar', p_idpago;
    END IF;

    UPDATE pago SET estado = 'reembolsado' WHERE idpago = p_idpago;

    RAISE NOTICE 'Compra % cancelada: % tique(s) cancelado(s) y asientos liberados', p_idpago, v_n;
END;
$$;


ALTER PROCEDURE public.sp_cancelar_compra(IN p_idpago bigint) OWNER TO postgres;

--
-- Name: sp_registrar_compra(bigint, bigint, bigint[], character varying); Type: PROCEDURE; Schema: public; Owner: postgres
--

CREATE PROCEDURE public.sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying)
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_idpago BIGINT;
    v_total  NUMERIC(10,2);
    v_n      INT;
    r        RECORD;
BEGIN

    -- 1. Validaciones de entrada
    IF p_asientos IS NULL OR cardinality(p_asientos) = 0 THEN
        RAISE EXCEPTION 'Debe indicar al menos un asiento';
    END IF;

    IF (SELECT COUNT(DISTINCT a) FROM unnest(p_asientos) AS a) <> cardinality(p_asientos) THEN
        RAISE EXCEPTION 'La lista de asientos tiene valores repetidos';
    END IF;

    IF NOT EXISTS (SELECT 1 FROM usuario WHERE idusuario = p_idusuario AND estado = 'activo') THEN
        RAISE EXCEPTION 'El usuario % no existe o no está activo', p_idusuario;
    END IF;

    IF NOT EXISTS (SELECT 1 FROM funcion WHERE idfuncion = p_idfuncion) THEN
        RAISE EXCEPTION 'La función % no existe', p_idfuncion;
    END IF;

    -- 2. Validar que TODOS los asientos estén disponibles (y bloquearlos para que nadie más los compre al mismo tiempo)
    SELECT COUNT(*), SUM(precio)
      INTO v_n, v_total
      FROM (SELECT precio
              FROM tarifa
             WHERE idfuncion = p_idfuncion
               AND idasiento = ANY (p_asientos)
               AND estado = 'disponible'
               FOR UPDATE) AS t;

    IF v_n <> cardinality(p_asientos) THEN
        RAISE EXCEPTION 'Uno o más asientos no están disponibles para la función %', p_idfuncion;
    END IF;

    -- 3. Registrar el pago
    INSERT INTO pago (fecha, hora, montoTotal, metodoPago, estado, idusuario)
    VALUES (CURRENT_DATE, CURRENT_TIME, v_total, p_metodopago, 'completado', p_idusuario)
    RETURNING idpago INTO v_idpago;

    -- 4. Registrar un tique por asiento y marcar la tarifa como vendida
    FOR r IN SELECT idtarifa, precio
               FROM tarifa
              WHERE idfuncion = p_idfuncion
                AND idasiento = ANY (p_asientos)
              ORDER BY idtarifa
    LOOP
        INSERT INTO tique (codigo, preciopagado, idprecio, idpago, idusuario)
        VALUES (gen_random_uuid()::text, r.precio, r.idtarifa, v_idpago, p_idusuario);

        UPDATE tarifa SET estado = 'vendido' WHERE idtarifa = r.idtarifa;
    END LOOP;

    RAISE NOTICE 'Compra registrada: pago % | % tique(s) | total %', v_idpago, v_n, v_total;
END;
$$;


ALTER PROCEDURE public.sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying) OWNER TO postgres;

--
-- Name: tf_auditar_operacion(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.tf_auditar_operacion() RETURNS trigger
    LANGUAGE plpgsql SECURITY DEFINER
    SET search_path TO 'public'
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


ALTER FUNCTION public.tf_auditar_operacion() OWNER TO postgres;

--
-- Name: trg_fn_auditar_venta_tique(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_fn_auditar_venta_tique() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
BEGIN
    INSERT INTO auditoria_venta_tique (idtique, fecha_venta, idusuario)
    VALUES (NEW.idtique, CURRENT_TIMESTAMP, NEW.idusuario);
    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_fn_auditar_venta_tique() OWNER TO postgres;

--
-- Name: trg_fn_validar_funcion_vigente(); Type: FUNCTION; Schema: public; Owner: postgres
--

CREATE FUNCTION public.trg_fn_validar_funcion_vigente() RETURNS trigger
    LANGUAGE plpgsql
    AS $$
DECLARE
    v_fecha_funcion DATE;
    v_hora_funcion TIME;
    v_estado_funcion VARCHAR(255);
BEGIN
    SELECT f.fecha, f.hora, f.estado
    INTO v_fecha_funcion, v_hora_funcion, v_estado_funcion
    FROM tarifa ta
    JOIN funcion f ON ta.idfuncion = f.idfuncion
    WHERE ta.idtarifa = NEW.idprecio;

    IF (v_fecha_funcion + v_hora_funcion) < CURRENT_TIMESTAMP OR v_estado_funcion IN ('finalizada', 'cancelada') THEN
        RAISE EXCEPTION 'Operación rechazada: No se pueden vender tiques para una función que ya pasó, está finalizada o cancelada.';
    END IF;

    RETURN NEW;
END;
$$;


ALTER FUNCTION public.trg_fn_validar_funcion_vigente() OWNER TO postgres;

SET default_tablespace = '';

SET default_table_access_method = heap;

--
-- Name: asiento; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.asiento (
    idasiento bigint NOT NULL,
    fila character varying(255) NOT NULL,
    numero character varying(255) NOT NULL,
    zona character varying(255) NOT NULL,
    idrecinto bigint NOT NULL
);


ALTER TABLE public.asiento OWNER TO postgres;

--
-- Name: asiento_idasiento_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.asiento ALTER COLUMN idasiento ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.asiento_idasiento_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: auditoria_operaciones; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.auditoria_operaciones (
    idauditoria bigint NOT NULL,
    tabla_afectada character varying(50) NOT NULL,
    operacion character varying(10) NOT NULL,
    id_registro bigint NOT NULL,
    fecha_operacion timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    usuario_bd character varying(255) DEFAULT SESSION_USER NOT NULL,
    datos_anteriores jsonb,
    datos_nuevos jsonb,
    CONSTRAINT ck_auditoria_operacion CHECK (((operacion)::text = ANY ((ARRAY['INSERT'::character varying, 'UPDATE'::character varying, 'DELETE'::character varying])::text[]))),
    CONSTRAINT ck_auditoria_tabla CHECK (((tabla_afectada)::text = ANY ((ARRAY['pago'::character varying, 'tique'::character varying])::text[])))
);


ALTER TABLE public.auditoria_operaciones OWNER TO postgres;

--
-- Name: auditoria_operaciones_idauditoria_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.auditoria_operaciones ALTER COLUMN idauditoria ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.auditoria_operaciones_idauditoria_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: auditoria_venta_tique; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.auditoria_venta_tique (
    idauditoria bigint NOT NULL,
    idtique bigint NOT NULL,
    fecha_venta timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    idusuario bigint NOT NULL,
    usuario_bd character varying(255) DEFAULT CURRENT_USER NOT NULL
);


ALTER TABLE public.auditoria_venta_tique OWNER TO postgres;

--
-- Name: auditoria_venta_tique_idauditoria_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.auditoria_venta_tique ALTER COLUMN idauditoria ADD GENERATED ALWAYS AS IDENTITY (
    SEQUENCE NAME public.auditoria_venta_tique_idauditoria_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: categoria; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.categoria (
    idcategoria bigint NOT NULL,
    categoria character varying(255) NOT NULL,
    CONSTRAINT ck_categoria_nombre CHECK ((length(TRIM(BOTH FROM categoria)) > 0))
);


ALTER TABLE public.categoria OWNER TO postgres;

--
-- Name: categoria_idcategoria_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.categoria ALTER COLUMN idcategoria ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.categoria_idcategoria_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: evento; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.evento (
    idevento bigint NOT NULL,
    nombre character varying(255) NOT NULL,
    descripcion character varying(255),
    idcategoria bigint NOT NULL
);


ALTER TABLE public.evento OWNER TO postgres;

--
-- Name: evento_idevento_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.evento ALTER COLUMN idevento ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.evento_idevento_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: funcion; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.funcion (
    idfuncion bigint NOT NULL,
    fecha date NOT NULL,
    hora time without time zone NOT NULL,
    idevento bigint NOT NULL,
    idrecinto bigint NOT NULL,
    estado character varying(255) DEFAULT 'programada'::character varying NOT NULL,
    CONSTRAINT ck_funcion_estado CHECK (((estado)::text = ANY ((ARRAY['programada'::character varying, 'en_venta'::character varying, 'agotada'::character varying, 'finalizada'::character varying, 'cancelada'::character varying])::text[])))
);


ALTER TABLE public.funcion OWNER TO postgres;

--
-- Name: funcion_idfuncion_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.funcion ALTER COLUMN idfuncion ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.funcion_idfuncion_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: pago; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.pago (
    idpago bigint NOT NULL,
    fecha date DEFAULT CURRENT_DATE NOT NULL,
    hora time without time zone DEFAULT CURRENT_TIME NOT NULL,
    montototal numeric(10,2) NOT NULL,
    metodopago character varying(255) NOT NULL,
    estado character varying(255) DEFAULT 'pendiente'::character varying NOT NULL,
    idusuario bigint NOT NULL,
    CONSTRAINT ck_pago_estado CHECK (((estado)::text = ANY ((ARRAY['pendiente'::character varying, 'completado'::character varying, 'rechazado'::character varying, 'reembolsado'::character varying])::text[]))),
    CONSTRAINT ck_pago_metodo CHECK (((metodopago)::text = ANY ((ARRAY['tarjeta_credito'::character varying, 'tarjeta_debito'::character varying, 'transferencia'::character varying, 'efectivo'::character varying])::text[]))),
    CONSTRAINT ck_pago_monto CHECK ((montototal > (0)::numeric))
);


ALTER TABLE public.pago OWNER TO postgres;

--
-- Name: pago_idpago_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.pago ALTER COLUMN idpago ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.pago_idpago_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: recinto; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.recinto (
    idrecinto bigint NOT NULL,
    nombre character varying(255) NOT NULL,
    direccion character varying(255) NOT NULL,
    ciudad character varying(255) NOT NULL,
    capacidadtotal integer NOT NULL,
    CONSTRAINT ck_recinto_capacidad CHECK ((capacidadtotal > 0))
);


ALTER TABLE public.recinto OWNER TO postgres;

--
-- Name: recinto_idrecinto_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.recinto ALTER COLUMN idrecinto ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.recinto_idrecinto_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: tarifa; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.tarifa (
    idtarifa bigint NOT NULL,
    precio numeric(10,2) NOT NULL,
    estado character varying(255) DEFAULT 'disponible'::character varying NOT NULL,
    idfuncion bigint NOT NULL,
    idasiento bigint NOT NULL,
    CONSTRAINT ck_tarifa_estado CHECK (((estado)::text = ANY ((ARRAY['disponible'::character varying, 'reservado'::character varying, 'vendido'::character varying, 'inactivo'::character varying])::text[]))),
    CONSTRAINT ck_tarifa_precio CHECK ((precio > (0)::numeric))
);


ALTER TABLE public.tarifa OWNER TO postgres;

--
-- Name: tarifa_idtarifa_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.tarifa ALTER COLUMN idtarifa ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.tarifa_idtarifa_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: tique; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.tique (
    idtique bigint NOT NULL,
    codigo character varying(255) NOT NULL,
    preciopagado numeric(10,2) NOT NULL,
    fechaemision timestamp without time zone DEFAULT CURRENT_TIMESTAMP NOT NULL,
    estado character varying(255) DEFAULT 'emitido'::character varying NOT NULL,
    idprecio bigint NOT NULL,
    idpago bigint NOT NULL,
    idusuario bigint NOT NULL,
    CONSTRAINT ck_tique_estado CHECK (((estado)::text = ANY ((ARRAY['emitido'::character varying, 'usado'::character varying, 'cancelado'::character varying, 'vencido'::character varying])::text[]))),
    CONSTRAINT ck_tique_preciopagado CHECK ((preciopagado >= (0)::numeric))
);


ALTER TABLE public.tique OWNER TO postgres;

--
-- Name: tique_idtique_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.tique ALTER COLUMN idtique ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.tique_idtique_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Name: usuario; Type: TABLE; Schema: public; Owner: postgres
--

CREATE TABLE public.usuario (
    idusuario bigint NOT NULL,
    nombre character varying(255) NOT NULL,
    apellido character varying(255) NOT NULL,
    correo character varying(255) NOT NULL,
    telefono character varying(255),
    usuario character varying(255) NOT NULL,
    clave character varying(255) NOT NULL,
    fecharegistro date DEFAULT CURRENT_DATE NOT NULL,
    estado character varying(255) DEFAULT 'activo'::character varying NOT NULL,
    CONSTRAINT ck_usuario_correo CHECK (((correo)::text ~~ '%_@_%._%'::text)),
    CONSTRAINT ck_usuario_estado CHECK (((estado)::text = ANY ((ARRAY['activo'::character varying, 'inactivo'::character varying, 'bloqueado'::character varying])::text[])))
);


ALTER TABLE public.usuario OWNER TO postgres;

--
-- Name: usuario_idusuario_seq; Type: SEQUENCE; Schema: public; Owner: postgres
--

ALTER TABLE public.usuario ALTER COLUMN idusuario ADD GENERATED BY DEFAULT AS IDENTITY (
    SEQUENCE NAME public.usuario_idusuario_seq
    START WITH 1
    INCREMENT BY 1
    NO MINVALUE
    NO MAXVALUE
    CACHE 1
);


--
-- Data for Name: asiento; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.asiento (idasiento, fila, numero, zona, idrecinto) FROM stdin;
1	D	12	General	5
2	D	5	General	3
3	D	6	VIP	5
4	C	16	General	2
5	A	17	VIP	4
6	C	17	VIP	5
7	D	13	General	5
8	C	6	VIP	1
9	C	18	General	3
10	D	6	VIP	1
11	A	7	VIP	5
12	C	10	General	4
13	D	12	General	2
14	A	7	VIP	1
15	B	18	General	2
16	C	8	VIP	1
17	C	7	VIP	5
18	A	16	General	2
19	A	2	General	5
20	A	16	VIP	5
21	D	12	VIP	1
22	C	12	VIP	3
23	C	20	General	4
24	A	7	General	2
25	D	16	General	5
26	A	6	General	1
27	B	7	VIP	3
28	B	9	VIP	2
29	B	12	VIP	4
30	D	11	VIP	5
31	C	14	VIP	2
32	A	3	VIP	4
33	D	7	General	2
34	A	2	General	1
35	D	1	General	5
36	A	14	General	5
37	C	6	General	4
38	B	10	General	3
39	A	14	General	3
40	A	4	VIP	3
41	B	14	VIP	2
42	B	13	VIP	2
43	A	17	VIP	1
44	A	12	General	1
45	B	20	General	1
46	A	16	General	1
47	D	14	General	5
48	B	19	General	3
49	D	2	General	2
50	A	15	General	4
51	B	10	General	4
52	D	11	General	3
53	D	16	VIP	2
54	D	7	General	1
55	A	11	General	2
56	C	16	VIP	3
57	B	5	VIP	3
58	A	15	General	3
59	A	10	General	1
60	A	1	General	4
61	D	19	General	5
62	D	11	General	1
63	B	20	VIP	2
64	D	8	VIP	5
65	A	5	VIP	5
66	A	12	VIP	5
67	A	9	VIP	4
68	A	5	VIP	1
69	B	6	VIP	1
70	A	19	VIP	1
71	A	15	VIP	2
72	D	1	VIP	3
73	A	17	VIP	5
74	B	19	General	4
75	B	11	General	2
76	A	4	General	1
77	A	14	General	4
78	A	1	VIP	1
79	A	4	VIP	2
80	C	14	VIP	1
81	D	8	VIP	3
82	D	15	General	4
83	C	13	General	1
84	D	16	General	1
85	D	10	General	1
86	A	11	VIP	5
87	C	9	General	5
88	C	10	General	5
89	D	18	General	2
90	A	3	VIP	1
91	A	8	VIP	1
92	A	9	VIP	1
93	A	11	VIP	1
94	A	13	VIP	1
95	A	14	VIP	1
96	A	15	VIP	1
97	A	18	VIP	1
98	A	20	VIP	1
99	B	1	VIP	1
100	B	2	VIP	1
\.


--
-- Data for Name: auditoria_operaciones; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.auditoria_operaciones (idauditoria, tabla_afectada, operacion, id_registro, fecha_operacion, usuario_bd, datos_anteriores, datos_nuevos) FROM stdin;
1	pago	INSERT	301	2026-11-29 13:11:26.351094	usr_ventas	\N	{"hora": "13:11:26.351094", "fecha": "2026-11-29", "estado": "completado", "idpago": 301, "idusuario": 5, "metodopago": "tarjeta_credito", "montototal": 98.90}
2	tique	INSERT	501	2026-11-29 13:11:26.351094	usr_ventas	\N	{"codigo": "a8af0a76-4cbd-4860-ae64-6c358406e758", "estado": "emitido", "idpago": 301, "idtique": 501, "idprecio": 572, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 64.50}
3	tique	INSERT	502	2026-11-29 13:11:26.351094	usr_ventas	\N	{"codigo": "3fc87831-b0c4-4256-879c-f58a73cd417e", "estado": "emitido", "idpago": 301, "idtique": 502, "idprecio": 573, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 34.40}
4	tique	UPDATE	501	2026-11-29 13:11:26.367055	usr_ventas	{"codigo": "a8af0a76-4cbd-4860-ae64-6c358406e758", "estado": "emitido", "idpago": 301, "idtique": 501, "idprecio": 572, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 64.50}	{"codigo": "a8af0a76-4cbd-4860-ae64-6c358406e758", "estado": "cancelado", "idpago": 301, "idtique": 501, "idprecio": 572, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 64.50}
5	tique	UPDATE	502	2026-11-29 13:11:26.367055	usr_ventas	{"codigo": "3fc87831-b0c4-4256-879c-f58a73cd417e", "estado": "emitido", "idpago": 301, "idtique": 502, "idprecio": 573, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 34.40}	{"codigo": "3fc87831-b0c4-4256-879c-f58a73cd417e", "estado": "cancelado", "idpago": 301, "idtique": 502, "idprecio": 573, "idusuario": 5, "fechaemision": "2026-11-29T13:11:26.351094", "preciopagado": 34.40}
6	pago	UPDATE	301	2026-11-29 13:11:26.367055	usr_ventas	{"hora": "13:11:26.351094", "fecha": "2026-11-29", "estado": "completado", "idpago": 301, "idusuario": 5, "metodopago": "tarjeta_credito", "montototal": 98.90}	{"hora": "13:11:26.351094", "fecha": "2026-11-29", "estado": "reembolsado", "idpago": 301, "idusuario": 5, "metodopago": "tarjeta_credito", "montototal": 98.90}
\.


--
-- Data for Name: auditoria_venta_tique; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.auditoria_venta_tique (idauditoria, idtique, fecha_venta, idusuario, usuario_bd) FROM stdin;
1	501	2026-11-29 13:11:26.351094	5	usr_ventas
2	502	2026-11-29 13:11:26.351094	5	usr_ventas
\.


--
-- Data for Name: categoria; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.categoria (idcategoria, categoria) FROM stdin;
1	Teatro
2	Deportes
3	Deportes
4	Conciertos
5	Teatro
\.


--
-- Data for Name: evento; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.evento (idevento, nombre, descripcion, idcategoria) FROM stdin;
1	Viva Riva!	In blandit ultrices enim.	5
2	In the Heart of the Sea	Donec ut dolor.	1
3	Police Python 357	In hac habitasse platea dictumst.	5
4	Crocodile Dundee II	Integer ac leo.	2
5	Slaughter Rule, The	Donec vitae nisi.	2
6	Don't Drink the Water	Pellentesque viverra pede ac diam.	5
7	Crazy People	Vivamus tortor.	5
8	Mad Dogs & Englishmen	Nam tristique tortor eu pede.	1
9	Countess Dracula	Nulla ut erat id mauris vulputate elementum.	2
10	Lured	Integer ac leo.	3
11	Sacred Heart	Donec posuere metus vitae ipsum.	3
12	Standing in the Shadows of Motown	Maecenas rhoncus aliquam lacus.	5
13	L'antisémite	Cum sociis natoque penatibus et magnis dis parturient montes, nascetur ridiculus mus.	2
14	Best Men	Nulla ac enim.	1
15	Thin Blue Lie, The	Nullam molestie nibh in lectus.	1
16	Somewhat Gentle Man, A (En ganske snill mann)	Morbi vestibulum, velit id pretium iaculis, diam erat fermentum justo, nec condimentum neque sapien placerat ante.	1
17	Imaginarium of Doctor Parnassus, The	Donec posuere metus vitae ipsum.	1
18	Earrings of Madame de..., The (Madame de...)	Vestibulum ac est lacinia nisi venenatis tristique.	2
19	Four Horsemen of the Apocalypse, The	Quisque porta volutpat erat.	5
20	Todos eran culpables	Nullam sit amet turpis elementum ligula vehicula consequat.	1
\.


--
-- Data for Name: funcion; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.funcion (idfuncion, fecha, hora, idevento, idrecinto, estado) FROM stdin;
1	2026-11-21	11:00:00	1	3	en_venta
2	2026-11-08	12:00:00	2	5	finalizada
3	2026-11-19	16:00:00	1	1	en_venta
4	2026-11-07	13:00:00	9	5	finalizada
5	2026-11-18	13:00:00	9	4	en_venta
6	2026-11-15	19:00:00	5	1	en_venta
7	2026-11-23	16:00:00	6	3	programada
8	2026-11-07	22:00:00	6	1	finalizada
9	2026-11-13	11:00:00	6	3	en_venta
10	2026-11-26	10:00:00	8	5	programada
11	2026-11-13	15:00:00	9	3	en_venta
12	2026-11-19	13:00:00	2	1	en_venta
13	2026-11-25	14:00:00	2	2	programada
14	2026-11-13	14:00:00	8	3	en_venta
15	2026-11-12	15:00:00	4	3	en_venta
16	2026-11-20	20:00:00	3	5	en_venta
17	2026-11-06	17:00:00	7	3	finalizada
18	2026-11-22	15:00:00	1	2	en_venta
19	2026-11-26	15:00:00	7	3	programada
20	2026-11-07	19:00:00	6	2	cancelada
21	2026-11-13	20:00:00	8	2	en_venta
22	2026-11-05	13:00:00	9	5	finalizada
23	2026-11-24	19:00:00	7	5	cancelada
24	2026-11-12	13:00:00	3	5	cancelada
25	2026-11-03	22:00:00	1	1	finalizada
26	2026-11-21	12:00:00	7	5	en_venta
27	2026-11-13	16:00:00	10	4	en_venta
28	2026-11-18	10:00:00	2	5	en_venta
30	2026-11-14	12:00:00	8	1	en_venta
31	2026-11-17	22:00:00	3	5	en_venta
32	2026-11-28	20:00:00	5	5	programada
33	2026-11-05	15:00:00	3	5	finalizada
34	2026-11-20	15:00:00	8	1	en_venta
35	2026-11-12	22:00:00	5	2	agotada
36	2026-11-08	19:00:00	2	1	cancelada
37	2026-11-27	11:00:00	9	2	programada
38	2026-11-22	17:00:00	9	2	programada
39	2026-11-17	19:00:00	7	2	en_venta
40	2026-11-23	14:00:00	7	3	cancelada
41	2026-11-17	17:00:00	2	2	en_venta
42	2026-11-03	15:00:00	1	5	finalizada
43	2026-11-19	17:00:00	1	1	en_venta
44	2026-11-08	11:00:00	1	3	finalizada
45	2026-11-17	13:00:00	5	4	en_venta
46	2026-11-18	12:00:00	10	5	cancelada
47	2026-11-08	22:00:00	8	4	en_venta
48	2026-11-04	11:00:00	7	3	cancelada
49	2026-11-14	17:00:00	1	1	en_venta
50	2026-11-13	21:00:00	6	1	en_venta
29	2026-12-29	20:00:00	6	1	programada
\.


--
-- Data for Name: pago; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.pago (idpago, fecha, hora, montototal, metodopago, estado, idusuario) FROM stdin;
1	2026-10-31	02:34:00	72.00	tarjeta_debito	completado	83
2	2026-11-05	18:45:00	43.20	tarjeta_credito	pendiente	12
3	2026-10-26	09:38:00	56.80	efectivo	completado	82
4	2026-10-06	16:48:00	100.50	efectivo	completado	93
5	2026-11-04	04:56:00	85.50	tarjeta_credito	reembolsado	65
6	2026-10-22	02:41:00	59.00	tarjeta_credito	reembolsado	53
7	2026-09-26	19:41:00	66.60	transferencia	completado	32
8	2026-10-05	10:19:00	218.70	tarjeta_credito	completado	76
9	2026-10-26	12:52:00	100.00	tarjeta_debito	completado	69
10	2026-09-24	14:12:00	43.20	tarjeta_credito	completado	36
11	2026-11-07	11:23:00	115.50	efectivo	completado	97
12	2026-10-15	16:55:00	28.00	transferencia	completado	33
13	2026-11-05	23:41:00	162.00	efectivo	pendiente	89
14	2026-10-28	19:08:00	60.00	efectivo	completado	28
15	2026-09-28	03:40:00	304.50	tarjeta_credito	completado	12
16	2026-11-01	05:11:00	131.20	tarjeta_debito	rechazado	62
17	2026-10-22	03:32:00	22.40	transferencia	completado	16
18	2026-11-01	02:59:00	163.20	tarjeta_debito	pendiente	58
19	2026-10-30	01:19:00	88.50	tarjeta_credito	completado	65
20	2026-11-05	19:43:00	105.00	transferencia	pendiente	41
21	2026-10-23	13:43:00	87.00	transferencia	completado	83
22	2026-11-06	10:07:00	55.20	tarjeta_debito	reembolsado	13
23	2026-10-11	20:24:00	32.40	efectivo	completado	26
24	2026-10-25	22:08:00	120.00	tarjeta_credito	completado	14
25	2026-10-06	11:42:00	66.60	transferencia	completado	2
26	2026-11-05	01:20:00	84.80	transferencia	pendiente	5
27	2026-10-12	06:18:00	102.60	tarjeta_credito	completado	82
28	2026-10-25	04:10:00	82.40	tarjeta_credito	completado	80
29	2026-11-06	19:17:00	190.80	transferencia	completado	93
30	2026-10-09	16:51:00	72.00	tarjeta_credito	completado	47
31	2026-10-27	10:18:00	125.00	efectivo	reembolsado	86
32	2026-10-05	02:14:00	85.20	tarjeta_debito	completado	77
33	2026-11-05	10:38:00	62.40	transferencia	completado	56
34	2026-11-06	05:15:00	80.40	tarjeta_credito	pendiente	63
35	2026-11-05	17:03:00	111.00	transferencia	pendiente	75
36	2026-09-24	12:53:00	74.00	tarjeta_debito	rechazado	76
37	2026-10-16	03:35:00	336.70	efectivo	completado	26
38	2026-10-24	12:22:00	202.50	transferencia	completado	63
39	2026-10-16	16:53:00	127.80	tarjeta_debito	rechazado	97
40	2026-10-26	16:29:00	23.20	efectivo	rechazado	14
41	2026-10-27	07:54:00	163.80	tarjeta_credito	completado	28
42	2026-10-09	11:13:00	66.60	tarjeta_credito	reembolsado	45
43	2026-11-03	06:33:00	186.30	tarjeta_debito	completado	22
44	2026-11-02	10:13:00	48.00	efectivo	pendiente	41
45	2026-10-21	18:11:00	218.30	tarjeta_credito	completado	46
46	2026-10-14	21:09:00	44.40	transferencia	completado	18
47	2026-10-31	21:24:00	162.00	transferencia	completado	92
48	2026-10-25	22:25:00	424.00	tarjeta_debito	completado	61
49	2026-09-27	18:05:00	81.00	transferencia	completado	93
50	2026-10-17	19:30:00	70.20	tarjeta_debito	completado	96
51	2026-11-02	05:09:00	165.00	tarjeta_credito	completado	63
52	2026-10-21	03:30:00	183.60	tarjeta_debito	completado	4
53	2026-11-05	17:00:00	123.60	transferencia	pendiente	98
54	2026-10-11	20:27:00	131.20	transferencia	reembolsado	93
55	2026-11-01	04:25:00	171.60	efectivo	completado	8
56	2026-11-04	16:05:00	206.50	tarjeta_debito	reembolsado	13
57	2026-11-07	15:32:00	159.00	transferencia	pendiente	65
58	2026-10-18	15:13:00	92.80	transferencia	completado	34
59	2026-10-10	06:15:00	27.00	efectivo	rechazado	11
60	2026-10-29	02:53:00	45.00	transferencia	completado	82
61	2026-10-06	07:19:00	156.40	transferencia	completado	43
62	2026-10-21	02:35:00	27.00	tarjeta_debito	completado	11
63	2026-11-01	08:39:00	88.80	transferencia	pendiente	45
64	2026-09-25	03:33:00	94.50	transferencia	completado	49
65	2026-10-25	08:07:00	78.00	efectivo	completado	39
66	2026-09-23	11:44:00	74.40	tarjeta_credito	reembolsado	16
67	2026-10-02	05:49:00	72.00	tarjeta_debito	rechazado	60
68	2026-11-05	03:21:00	291.20	efectivo	pendiente	57
69	2026-10-20	21:59:00	130.80	tarjeta_credito	completado	36
70	2026-10-12	15:27:00	112.50	transferencia	completado	98
71	2026-10-08	02:19:00	91.00	efectivo	completado	92
72	2026-10-21	03:36:00	87.60	tarjeta_credito	reembolsado	74
73	2026-10-28	13:39:00	81.60	efectivo	completado	67
74	2026-10-07	12:47:00	91.00	efectivo	completado	92
75	2026-10-25	19:12:00	29.00	efectivo	reembolsado	91
76	2026-10-02	05:38:00	93.60	tarjeta_debito	rechazado	23
77	2026-10-24	10:07:00	50.40	transferencia	completado	51
78	2026-10-01	16:21:00	23.20	tarjeta_credito	completado	37
79	2026-10-09	18:13:00	267.30	transferencia	reembolsado	47
80	2026-10-29	02:54:00	255.30	transferencia	rechazado	49
81	2026-10-24	18:20:00	164.00	tarjeta_debito	rechazado	95
82	2026-10-10	04:08:00	36.00	tarjeta_credito	completado	34
83	2026-10-28	05:37:00	90.00	efectivo	rechazado	91
84	2026-10-16	15:41:00	67.50	tarjeta_debito	completado	58
85	2026-10-14	20:14:00	156.00	efectivo	reembolsado	76
86	2026-11-05	17:57:00	201.00	tarjeta_debito	pendiente	11
87	2026-11-02	11:20:00	235.00	tarjeta_credito	completado	88
88	2026-10-08	22:11:00	121.50	efectivo	completado	8
89	2026-10-19	08:39:00	97.20	transferencia	completado	16
90	2026-10-18	05:17:00	43.20	tarjeta_debito	completado	73
91	2026-10-14	03:02:00	99.00	tarjeta_credito	completado	98
92	2026-11-06	00:56:00	82.80	tarjeta_debito	completado	16
93	2026-10-31	12:19:00	169.20	transferencia	completado	65
94	2026-10-12	06:26:00	321.90	efectivo	completado	31
95	2026-10-24	06:17:00	394.80	efectivo	completado	20
96	2026-10-14	00:52:00	72.80	tarjeta_credito	completado	28
97	2026-10-25	23:28:00	75.00	tarjeta_debito	completado	30
98	2026-10-09	02:05:00	156.60	transferencia	completado	74
99	2026-10-05	03:32:00	134.00	tarjeta_debito	completado	56
100	2026-10-27	03:56:00	91.00	tarjeta_debito	completado	48
101	2026-10-29	18:01:00	134.00	transferencia	completado	70
102	2026-09-28	20:54:00	37.00	tarjeta_debito	rechazado	94
103	2026-11-04	11:55:00	98.40	transferencia	pendiente	11
104	2026-10-18	03:48:00	81.00	efectivo	completado	42
105	2026-10-06	17:45:00	155.00	tarjeta_debito	completado	87
106	2026-10-13	00:39:00	45.00	tarjeta_credito	completado	97
107	2026-10-16	23:45:00	117.00	efectivo	completado	85
108	2026-10-26	18:39:00	51.00	tarjeta_credito	completado	92
109	2026-10-25	08:31:00	163.20	tarjeta_credito	completado	47
110	2026-10-12	03:04:00	72.90	efectivo	completado	93
111	2026-10-23	05:01:00	129.80	tarjeta_credito	completado	29
112	2026-10-17	03:44:00	145.60	efectivo	completado	67
113	2026-11-04	20:04:00	80.40	transferencia	reembolsado	16
114	2026-11-05	02:34:00	72.80	tarjeta_credito	completado	80
115	2026-10-23	08:33:00	175.00	transferencia	completado	17
116	2026-10-12	22:00:00	73.00	tarjeta_credito	completado	13
117	2026-10-14	18:06:00	217.50	transferencia	completado	4
118	2026-11-03	23:33:00	105.00	tarjeta_debito	reembolsado	74
119	2026-11-06	14:33:00	218.70	efectivo	pendiente	3
120	2026-11-06	17:50:00	254.60	efectivo	pendiente	95
121	2026-11-07	07:24:00	163.80	transferencia	rechazado	51
122	2026-10-26	05:10:00	93.00	efectivo	reembolsado	61
123	2026-10-27	02:22:00	109.50	efectivo	completado	16
124	2026-10-15	11:07:00	68.00	tarjeta_credito	completado	49
125	2026-09-19	16:28:00	136.00	tarjeta_debito	completado	38
126	2026-10-23	08:37:00	99.00	efectivo	completado	1
127	2026-10-13	01:42:00	163.20	tarjeta_debito	completado	13
128	2026-10-13	10:30:00	29.60	transferencia	completado	4
129	2026-10-29	10:42:00	121.50	transferencia	completado	47
130	2026-10-19	13:00:00	162.00	tarjeta_debito	completado	82
131	2026-11-04	09:07:00	224.20	efectivo	pendiente	59
132	2026-10-16	03:41:00	62.00	efectivo	reembolsado	85
133	2026-10-29	23:16:00	78.00	transferencia	completado	90
134	2026-10-08	04:17:00	86.40	transferencia	completado	80
135	2026-11-03	00:38:00	85.20	tarjeta_debito	completado	11
136	2026-11-05	06:19:00	55.50	transferencia	reembolsado	24
137	2026-10-15	03:02:00	22.40	tarjeta_debito	completado	49
138	2026-10-13	17:07:00	44.40	tarjeta_debito	completado	98
139	2026-10-06	06:33:00	121.50	tarjeta_credito	completado	79
140	2026-10-08	16:53:00	87.20	tarjeta_debito	rechazado	26
141	2026-10-25	14:25:00	40.80	tarjeta_debito	completado	62
142	2026-11-02	17:45:00	34.00	efectivo	completado	42
143	2026-11-04	21:42:00	55.50	tarjeta_credito	completado	14
144	2026-09-22	11:19:00	31.20	tarjeta_debito	completado	27
145	2026-10-10	17:43:00	212.00	efectivo	completado	31
146	2026-10-06	13:22:00	82.80	efectivo	reembolsado	89
147	2026-10-17	21:45:00	87.60	transferencia	completado	39
148	2026-10-17	16:43:00	109.20	tarjeta_credito	rechazado	75
149	2026-10-22	22:00:00	208.80	transferencia	completado	56
150	2026-10-06	09:30:00	123.00	tarjeta_credito	completado	12
151	2026-10-17	13:58:00	105.00	efectivo	completado	99
152	2026-10-19	09:51:00	70.80	transferencia	completado	92
153	2026-10-15	21:04:00	200.20	transferencia	completado	23
154	2026-11-03	19:17:00	81.00	efectivo	pendiente	1
155	2026-10-13	05:37:00	192.00	tarjeta_debito	completado	95
156	2026-10-25	16:31:00	45.00	transferencia	rechazado	46
157	2026-10-28	10:52:00	49.60	tarjeta_debito	completado	89
158	2026-10-09	18:15:00	55.50	tarjeta_credito	completado	12
159	2026-10-03	17:11:00	159.00	tarjeta_credito	completado	90
160	2026-10-23	06:43:00	60.00	tarjeta_debito	completado	32
161	2026-10-20	15:18:00	72.00	tarjeta_debito	rechazado	63
162	2026-10-26	03:55:00	103.00	tarjeta_debito	completado	16
163	2026-10-14	18:37:00	82.80	tarjeta_debito	completado	79
164	2026-11-03	04:57:00	103.50	transferencia	completado	49
165	2026-10-08	14:17:00	300.80	tarjeta_debito	rechazado	99
166	2026-09-30	09:43:00	62.40	efectivo	completado	17
167	2026-11-01	14:19:00	218.70	tarjeta_credito	completado	72
168	2026-10-17	10:28:00	110.40	tarjeta_credito	rechazado	1
169	2026-10-29	19:15:00	136.80	efectivo	completado	70
170	2026-11-03	22:01:00	67.50	transferencia	completado	2
171	2026-11-02	04:31:00	62.40	efectivo	pendiente	19
172	2026-10-18	06:23:00	34.80	transferencia	completado	68
173	2026-10-19	10:46:00	227.50	transferencia	completado	76
174	2026-09-27	15:53:00	67.50	transferencia	reembolsado	21
175	2026-10-21	20:45:00	163.50	tarjeta_credito	completado	43
176	2026-10-19	00:59:00	190.80	transferencia	completado	83
177	2026-11-06	13:37:00	124.80	efectivo	reembolsado	9
178	2026-10-19	12:08:00	40.00	efectivo	completado	21
179	2026-10-27	16:35:00	134.00	efectivo	completado	94
180	2026-10-06	10:07:00	347.80	tarjeta_credito	completado	36
181	2026-10-26	02:25:00	31.20	efectivo	completado	4
182	2026-10-10	13:40:00	51.00	tarjeta_credito	completado	41
183	2026-10-27	19:49:00	37.00	tarjeta_debito	completado	34
184	2026-10-15	10:46:00	186.00	transferencia	completado	92
185	2026-10-26	06:28:00	100.00	efectivo	completado	92
186	2026-10-16	11:18:00	265.20	transferencia	completado	7
187	2026-10-05	12:51:00	56.80	efectivo	reembolsado	55
188	2026-10-28	20:07:00	62.40	transferencia	completado	30
189	2026-11-07	14:53:00	125.00	transferencia	pendiente	25
190	2026-10-21	03:42:00	31.20	tarjeta_debito	rechazado	52
191	2026-11-01	11:24:00	160.00	tarjeta_credito	completado	13
192	2026-10-18	22:43:00	157.50	transferencia	completado	72
193	2026-10-31	05:15:00	49.60	efectivo	completado	11
194	2026-10-10	01:08:00	362.70	tarjeta_credito	completado	28
195	2026-11-07	19:49:00	96.00	tarjeta_credito	completado	57
196	2026-10-22	22:06:00	66.70	efectivo	completado	74
197	2026-11-01	01:10:00	86.40	transferencia	completado	38
198	2026-10-08	07:18:00	105.00	efectivo	completado	71
199	2026-10-10	18:40:00	190.40	efectivo	completado	30
200	2026-10-31	20:24:00	39.00	tarjeta_credito	completado	5
201	2026-10-21	00:33:00	36.00	transferencia	completado	8
202	2026-09-28	02:30:00	32.40	transferencia	rechazado	8
203	2026-11-02	04:48:00	218.70	tarjeta_debito	completado	69
204	2026-10-18	07:40:00	129.80	transferencia	reembolsado	15
205	2026-10-20	10:13:00	103.60	tarjeta_debito	completado	5
206	2026-10-10	18:12:00	191.40	tarjeta_debito	completado	67
207	2026-10-08	01:29:00	100.00	tarjeta_credito	completado	100
208	2026-11-04	03:45:00	218.70	transferencia	completado	29
209	2026-10-28	04:49:00	75.60	transferencia	completado	52
210	2026-10-03	23:26:00	62.40	tarjeta_debito	completado	63
211	2026-10-08	09:25:00	59.00	tarjeta_credito	rechazado	78
212	2026-10-22	09:35:00	349.80	transferencia	completado	34
213	2026-10-25	21:11:00	318.00	tarjeta_credito	rechazado	41
214	2026-11-04	10:46:00	99.90	efectivo	completado	4
215	2026-11-01	08:56:00	90.00	transferencia	pendiente	91
216	2026-10-22	13:31:00	150.00	efectivo	completado	68
217	2026-11-06	05:02:00	118.00	efectivo	pendiente	80
218	2026-09-30	20:14:00	54.00	transferencia	completado	91
219	2026-09-23	13:09:00	62.00	tarjeta_credito	completado	74
220	2026-10-06	12:22:00	214.40	efectivo	completado	38
221	2026-10-27	08:36:00	149.60	transferencia	completado	99
222	2026-10-08	07:49:00	55.50	efectivo	completado	30
223	2026-11-03	04:33:00	36.00	tarjeta_credito	completado	45
224	2026-10-21	04:47:00	53.60	tarjeta_debito	completado	61
225	2026-10-22	18:38:00	122.40	transferencia	reembolsado	85
226	2026-10-22	19:14:00	154.50	transferencia	completado	7
227	2026-10-31	09:00:00	141.00	transferencia	completado	24
228	2026-09-29	04:36:00	111.60	tarjeta_credito	completado	8
229	2026-10-25	18:41:00	121.50	tarjeta_credito	reembolsado	35
230	2026-11-06	16:10:00	98.40	tarjeta_debito	completado	87
231	2026-10-16	13:52:00	54.00	efectivo	completado	13
232	2026-11-04	06:24:00	93.60	transferencia	pendiente	58
233	2026-11-01	09:03:00	108.00	tarjeta_debito	completado	34
234	2026-10-10	12:12:00	135.00	tarjeta_credito	completado	77
235	2026-10-19	13:31:00	59.20	efectivo	completado	94
236	2026-09-28	21:34:00	74.40	tarjeta_credito	rechazado	63
237	2026-10-03	07:15:00	62.40	tarjeta_debito	completado	55
238	2026-10-06	04:55:00	201.00	tarjeta_debito	rechazado	5
239	2026-10-12	15:32:00	366.60	tarjeta_credito	completado	86
240	2026-10-28	22:28:00	139.50	efectivo	completado	96
241	2026-10-23	23:39:00	106.50	tarjeta_credito	completado	83
242	2026-10-20	07:26:00	90.00	tarjeta_debito	completado	26
243	2026-10-01	00:05:00	70.00	tarjeta_credito	completado	64
244	2026-10-27	04:34:00	106.50	transferencia	completado	80
245	2026-10-20	11:43:00	93.00	efectivo	rechazado	100
246	2026-10-27	13:16:00	44.40	efectivo	completado	97
247	2026-10-08	00:32:00	123.00	efectivo	completado	21
248	2026-10-31	16:18:00	299.70	transferencia	rechazado	76
249	2026-09-28	04:43:00	49.60	tarjeta_credito	rechazado	88
250	2026-10-17	19:15:00	138.00	tarjeta_credito	completado	52
251	2026-09-28	23:23:00	174.00	tarjeta_debito	completado	18
252	2026-10-13	05:10:00	67.50	transferencia	completado	22
253	2026-09-30	11:58:00	27.20	transferencia	completado	7
254	2026-10-16	02:18:00	117.00	transferencia	completado	50
255	2026-10-25	07:45:00	74.00	tarjeta_credito	completado	6
256	2026-11-02	16:54:00	74.00	tarjeta_debito	completado	3
257	2026-10-23	12:33:00	102.00	transferencia	completado	85
258	2026-11-04	00:48:00	45.00	efectivo	pendiente	87
259	2026-10-01	22:08:00	353.40	transferencia	rechazado	27
260	2026-11-04	06:12:00	117.60	transferencia	completado	5
261	2026-11-05	17:56:00	54.00	tarjeta_credito	completado	78
262	2026-10-24	14:46:00	69.60	tarjeta_debito	completado	1
263	2026-10-04	16:01:00	50.00	efectivo	completado	89
264	2026-10-11	23:40:00	64.40	transferencia	rechazado	86
265	2026-10-25	09:23:00	100.00	efectivo	reembolsado	72
266	2026-10-20	00:16:00	28.80	efectivo	completado	22
267	2026-10-26	17:56:00	147.60	tarjeta_debito	completado	72
268	2026-10-04	13:44:00	106.50	tarjeta_debito	completado	85
269	2026-10-01	02:40:00	186.30	efectivo	completado	46
270	2026-10-31	13:43:00	51.00	tarjeta_credito	completado	82
271	2026-10-25	02:00:00	78.30	transferencia	completado	50
272	2026-10-20	04:57:00	85.20	tarjeta_credito	reembolsado	87
273	2026-10-21	22:30:00	159.30	efectivo	completado	11
274	2026-10-21	18:57:00	82.80	transferencia	completado	19
275	2026-10-24	23:44:00	94.50	tarjeta_credito	completado	33
276	2026-10-14	13:59:00	243.80	tarjeta_credito	completado	67
277	2026-10-04	06:25:00	31.20	efectivo	reembolsado	45
278	2026-10-17	14:32:00	59.20	tarjeta_debito	reembolsado	1
279	2026-10-28	05:41:00	103.60	tarjeta_debito	completado	78
280	2026-09-22	07:35:00	238.00	efectivo	reembolsado	89
281	2026-11-03	08:52:00	125.40	transferencia	completado	38
282	2026-11-07	11:04:00	362.70	tarjeta_credito	completado	57
283	2026-09-28	19:01:00	111.60	tarjeta_credito	reembolsado	67
284	2026-10-07	00:51:00	54.00	transferencia	completado	77
285	2026-10-21	12:03:00	65.60	efectivo	completado	71
286	2026-10-22	13:33:00	50.00	transferencia	completado	77
287	2026-09-30	13:40:00	72.00	efectivo	rechazado	55
288	2026-10-29	13:02:00	75.00	tarjeta_debito	completado	94
289	2026-10-05	04:22:00	207.70	transferencia	completado	94
290	2026-10-20	01:59:00	73.00	tarjeta_credito	completado	68
291	2026-10-05	08:22:00	62.40	efectivo	completado	53
292	2026-10-22	23:18:00	94.50	tarjeta_debito	completado	96
293	2026-10-21	20:22:00	105.30	efectivo	completado	83
294	2026-10-25	04:50:00	56.80	transferencia	completado	72
295	2026-10-11	21:16:00	40.00	transferencia	completado	49
296	2026-10-26	14:12:00	60.00	transferencia	completado	2
297	2026-09-29	10:05:00	154.50	transferencia	completado	57
298	2026-10-31	04:54:00	59.20	transferencia	completado	58
299	2026-10-22	22:57:00	207.20	tarjeta_debito	completado	43
300	2026-11-04	21:28:00	95.70	tarjeta_credito	pendiente	100
301	2026-11-29	13:11:26.351094	98.90	tarjeta_credito	reembolsado	5
\.


--
-- Data for Name: recinto; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.recinto (idrecinto, nombre, direccion, ciudad, capacidadtotal) FROM stdin;
1	Complejo Deportivo Presidente Virola	Final 49 Av. Sur	San Salvador	8000
2	Estadio Cuscatlán	Final 49 Av. Sur	San Salvador	650
3	Estadio Cuscatlán	Colonia San Benito	San Salvador	53000
4	Teatro Presidente	Calle Delgado	San Salvador	8000
5	Complejo Deportivo Presidente Virola	Colonia San Benito	San Salvador	650
\.


--
-- Data for Name: tarifa; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.tarifa (idtarifa, precio, estado, idfuncion, idasiento) FROM stdin;
1	75.00	vendido	1	2
2	60.00	vendido	1	9
3	75.00	vendido	1	22
4	40.00	vendido	1	27
5	50.00	disponible	1	38
6	50.00	disponible	1	39
7	40.00	reservado	1	40
8	75.00	vendido	1	48
9	40.00	disponible	1	52
10	75.00	disponible	1	56
11	50.00	reservado	1	57
12	75.00	vendido	1	58
13	60.00	disponible	1	72
14	50.00	disponible	1	81
15	29.60	vendido	2	1
16	29.60	inactivo	2	3
17	29.60	vendido	2	6
18	55.50	inactivo	2	7
19	55.50	vendido	2	11
20	37.00	vendido	2	17
21	37.00	vendido	2	19
22	37.00	inactivo	2	20
23	55.50	vendido	2	25
24	44.40	vendido	2	30
25	37.00	inactivo	2	35
26	37.00	inactivo	2	36
27	44.40	vendido	2	47
28	29.60	vendido	2	61
29	44.40	vendido	2	64
30	29.60	vendido	2	65
31	55.50	vendido	2	66
32	29.60	vendido	2	73
33	37.00	inactivo	2	86
34	37.00	vendido	2	87
35	44.40	vendido	2	88
36	100.50	vendido	3	8
37	53.60	disponible	3	10
38	53.60	vendido	3	14
39	100.50	reservado	3	16
40	53.60	disponible	3	21
41	100.50	disponible	3	26
42	80.40	vendido	3	34
43	100.50	reservado	3	43
44	80.40	disponible	3	44
45	80.40	disponible	3	45
46	100.50	disponible	3	46
47	53.60	reservado	3	54
48	100.50	disponible	3	59
49	53.60	disponible	3	62
50	100.50	vendido	3	68
51	80.40	disponible	3	69
52	80.40	vendido	3	70
53	67.00	disponible	3	76
54	80.40	disponible	3	78
55	53.60	vendido	3	80
56	80.40	reservado	3	83
57	100.50	reservado	3	84
58	100.50	reservado	3	85
59	53.60	vendido	3	90
60	53.60	vendido	3	91
61	53.60	vendido	3	92
62	53.60	disponible	3	93
63	53.60	vendido	3	94
64	80.40	vendido	3	95
65	80.40	vendido	3	96
66	80.40	disponible	3	97
67	53.60	vendido	3	98
68	80.40	vendido	3	99
69	53.60	disponible	3	100
70	75.00	inactivo	4	1
71	40.00	vendido	4	3
72	75.00	inactivo	4	6
73	60.00	inactivo	4	7
74	40.00	vendido	4	11
75	50.00	inactivo	4	17
76	60.00	vendido	4	19
77	60.00	vendido	4	20
78	50.00	vendido	4	25
79	50.00	inactivo	4	30
80	50.00	inactivo	4	35
81	40.00	inactivo	4	36
82	75.00	vendido	4	47
83	60.00	vendido	4	61
84	75.00	inactivo	4	64
85	60.00	inactivo	4	65
86	60.00	inactivo	4	66
87	60.00	vendido	4	73
88	60.00	vendido	4	86
89	40.00	inactivo	4	87
90	40.00	inactivo	4	88
91	69.00	vendido	5	5
92	82.80	disponible	5	12
93	103.50	disponible	5	23
94	82.80	vendido	5	29
95	55.20	disponible	5	32
96	55.20	disponible	5	37
97	69.00	disponible	5	50
98	82.80	vendido	5	51
99	103.50	vendido	5	60
100	55.20	disponible	5	67
101	69.00	vendido	5	74
102	82.80	vendido	5	77
103	82.80	disponible	5	82
104	50.00	disponible	6	8
105	50.00	disponible	6	10
106	40.00	disponible	6	14
107	60.00	vendido	6	16
108	75.00	reservado	6	21
109	40.00	disponible	6	26
110	60.00	vendido	6	34
111	50.00	disponible	6	43
112	40.00	disponible	6	44
113	60.00	disponible	6	45
114	60.00	vendido	6	46
115	60.00	disponible	6	54
116	50.00	disponible	6	59
117	40.00	disponible	6	62
118	75.00	disponible	6	68
119	60.00	vendido	6	69
120	40.00	vendido	6	70
121	40.00	disponible	6	76
122	60.00	disponible	6	78
123	75.00	vendido	6	80
124	50.00	vendido	6	83
125	40.00	vendido	6	84
126	75.00	vendido	6	85
127	50.00	vendido	6	90
128	50.00	vendido	6	91
129	50.00	vendido	6	92
130	40.00	disponible	6	93
131	50.00	disponible	6	94
132	40.00	vendido	6	95
133	60.00	disponible	6	96
134	75.00	disponible	6	97
135	50.00	reservado	6	98
136	40.00	vendido	6	99
137	60.00	vendido	6	100
138	127.50	disponible	7	2
139	102.00	disponible	7	9
140	102.00	disponible	7	22
141	85.00	disponible	7	27
142	68.00	disponible	7	38
143	68.00	disponible	7	39
144	127.50	disponible	7	40
145	68.00	disponible	7	48
146	85.00	disponible	7	52
147	102.00	disponible	7	56
148	68.00	disponible	7	57
149	68.00	disponible	7	58
150	85.00	disponible	7	72
151	68.00	disponible	7	81
152	27.00	vendido	8	8
153	21.60	vendido	8	10
154	27.00	vendido	8	14
155	27.00	vendido	8	16
156	40.50	inactivo	8	21
157	32.40	vendido	8	26
158	27.00	inactivo	8	34
159	40.50	vendido	8	43
160	32.40	inactivo	8	44
161	32.40	vendido	8	45
162	40.50	inactivo	8	46
163	21.60	inactivo	8	54
164	27.00	vendido	8	59
165	27.00	vendido	8	62
166	27.00	vendido	8	68
167	32.40	inactivo	8	69
168	40.50	vendido	8	70
169	40.50	vendido	8	76
170	32.40	vendido	8	78
171	21.60	inactivo	8	80
172	40.50	vendido	8	83
173	21.60	vendido	8	84
174	21.60	vendido	8	85
175	40.50	vendido	8	90
176	32.40	vendido	8	91
177	32.40	inactivo	8	92
178	21.60	vendido	8	93
179	40.50	inactivo	8	94
180	27.00	inactivo	8	95
181	40.50	inactivo	8	96
182	40.50	inactivo	8	97
183	40.50	inactivo	8	98
184	40.50	vendido	8	99
185	27.00	inactivo	8	100
186	111.60	vendido	9	2
187	111.60	vendido	9	9
188	139.50	disponible	9	22
189	111.60	vendido	9	27
190	111.60	vendido	9	38
191	111.60	vendido	9	39
192	74.40	vendido	9	40
193	74.40	disponible	9	48
194	139.50	disponible	9	52
195	139.50	vendido	9	56
196	111.60	vendido	9	57
197	93.00	disponible	9	58
198	139.50	vendido	9	72
199	93.00	disponible	9	81
200	117.00	disponible	10	1
201	93.60	disponible	10	3
202	78.00	disponible	10	6
203	117.00	disponible	10	7
204	117.00	disponible	10	11
205	62.40	disponible	10	17
206	62.40	disponible	10	19
207	93.60	disponible	10	20
208	62.40	disponible	10	25
209	93.60	disponible	10	30
210	62.40	disponible	10	35
211	93.60	disponible	10	36
212	117.00	disponible	10	47
213	62.40	disponible	10	61
214	93.60	disponible	10	64
215	93.60	disponible	10	65
216	93.60	disponible	10	66
217	62.40	disponible	10	73
218	78.00	disponible	10	86
219	62.40	disponible	10	87
220	93.60	disponible	10	88
221	27.20	disponible	11	2
222	27.20	vendido	11	9
223	34.00	vendido	11	22
224	40.80	disponible	11	27
225	51.00	vendido	11	38
226	40.80	vendido	11	39
227	34.00	disponible	11	40
228	27.20	disponible	11	48
229	34.00	disponible	11	52
230	40.80	disponible	11	56
231	40.80	disponible	11	57
232	40.80	disponible	11	58
233	51.00	vendido	11	72
234	51.00	vendido	11	81
235	85.50	disponible	12	8
236	45.60	disponible	12	10
237	57.00	vendido	12	14
238	85.50	disponible	12	16
239	57.00	disponible	12	21
240	45.60	disponible	12	26
241	57.00	disponible	12	34
242	57.00	disponible	12	43
243	57.00	disponible	12	44
244	85.50	disponible	12	45
245	85.50	disponible	12	46
246	57.00	disponible	12	54
247	57.00	disponible	12	59
248	68.40	disponible	12	62
249	68.40	disponible	12	68
250	45.60	disponible	12	69
251	68.40	disponible	12	70
252	85.50	disponible	12	76
253	85.50	disponible	12	78
254	57.00	disponible	12	80
255	57.00	disponible	12	83
256	45.60	disponible	12	84
257	68.40	vendido	12	85
258	85.50	disponible	12	90
259	68.40	disponible	12	91
260	85.50	disponible	12	92
261	68.40	disponible	12	93
262	45.60	disponible	12	94
263	68.40	disponible	12	95
264	68.40	disponible	12	96
265	85.50	disponible	12	97
266	45.60	disponible	12	98
267	68.40	disponible	12	99
268	45.60	disponible	12	100
269	94.50	disponible	13	4
270	50.40	disponible	13	13
271	63.00	disponible	13	15
272	75.60	disponible	13	18
273	94.50	disponible	13	24
274	75.60	disponible	13	28
275	63.00	disponible	13	31
276	50.40	disponible	13	33
277	50.40	disponible	13	41
278	63.00	disponible	13	42
279	63.00	disponible	13	49
280	75.60	disponible	13	53
281	50.40	disponible	13	55
282	50.40	disponible	13	63
283	63.00	disponible	13	71
284	50.40	disponible	13	75
285	50.40	disponible	13	79
286	94.50	disponible	13	89
287	62.40	reservado	14	2
288	62.40	disponible	14	9
289	62.40	vendido	14	22
290	62.40	vendido	14	27
291	62.40	vendido	14	38
292	93.60	reservado	14	39
293	93.60	disponible	14	40
294	62.40	vendido	14	48
295	62.40	vendido	14	52
296	78.00	vendido	14	56
297	117.00	vendido	14	57
298	78.00	vendido	14	58
299	93.60	vendido	14	72
300	93.60	disponible	14	81
301	34.80	vendido	15	2
302	29.00	vendido	15	9
303	29.00	disponible	15	22
304	29.00	vendido	15	27
305	43.50	vendido	15	38
306	23.20	reservado	15	39
307	29.00	reservado	15	40
308	43.50	vendido	15	48
309	23.20	vendido	15	52
310	34.80	vendido	15	56
311	34.80	vendido	15	57
312	43.50	reservado	15	58
313	23.20	disponible	15	72
314	23.20	vendido	15	81
315	91.00	disponible	16	1
316	72.80	vendido	16	3
317	91.00	vendido	16	6
318	91.00	vendido	16	7
319	91.00	vendido	16	11
320	91.00	vendido	16	17
321	109.20	vendido	16	19
322	72.80	vendido	16	20
323	72.80	vendido	16	25
324	109.20	reservado	16	30
325	91.00	vendido	16	35
326	72.80	vendido	16	36
327	136.50	vendido	16	47
328	91.00	vendido	16	61
329	91.00	vendido	16	64
330	72.80	reservado	16	65
331	109.20	reservado	16	66
332	109.20	vendido	16	73
333	72.80	disponible	16	86
334	72.80	vendido	16	87
335	136.50	vendido	16	88
336	39.00	inactivo	17	2
337	39.00	inactivo	17	9
338	39.00	inactivo	17	22
339	31.20	inactivo	17	27
340	31.20	inactivo	17	38
341	39.00	inactivo	17	39
342	31.20	vendido	17	40
343	31.20	inactivo	17	48
344	31.20	vendido	17	52
345	39.00	inactivo	17	56
346	46.80	inactivo	17	57
347	46.80	inactivo	17	58
348	58.50	inactivo	17	72
349	39.00	inactivo	17	81
350	28.80	vendido	18	4
351	43.20	vendido	18	13
352	36.00	disponible	18	15
353	43.20	reservado	18	18
354	43.20	vendido	18	24
355	43.20	vendido	18	28
356	54.00	vendido	18	31
357	54.00	disponible	18	33
358	54.00	vendido	18	41
359	28.80	vendido	18	42
360	54.00	vendido	18	49
361	36.00	vendido	18	53
362	54.00	vendido	18	55
363	43.20	vendido	18	63
364	36.00	vendido	18	71
365	28.80	vendido	18	75
366	36.00	vendido	18	79
367	28.80	vendido	18	89
368	154.50	disponible	19	2
369	123.60	disponible	19	9
370	123.60	disponible	19	22
371	123.60	disponible	19	27
372	123.60	disponible	19	38
373	154.50	disponible	19	39
374	154.50	disponible	19	40
375	123.60	disponible	19	48
376	123.60	disponible	19	52
377	123.60	disponible	19	56
378	154.50	disponible	19	57
379	154.50	disponible	19	58
380	82.40	disponible	19	72
381	123.60	disponible	19	81
382	95.00	inactivo	20	4
383	114.00	inactivo	20	13
384	95.00	inactivo	20	15
385	114.00	inactivo	20	18
386	95.00	inactivo	20	24
387	95.00	inactivo	20	28
388	95.00	inactivo	20	31
389	142.50	inactivo	20	33
390	95.00	inactivo	20	41
391	95.00	inactivo	20	42
392	95.00	inactivo	20	49
393	76.00	inactivo	20	53
394	114.00	inactivo	20	55
395	95.00	inactivo	20	63
396	114.00	inactivo	20	71
397	114.00	inactivo	20	75
398	95.00	inactivo	20	79
399	114.00	inactivo	20	89
400	52.50	reservado	21	4
401	42.00	vendido	21	13
402	28.00	disponible	21	15
403	52.50	vendido	21	18
404	35.00	disponible	21	24
405	42.00	vendido	21	28
406	52.50	reservado	21	31
407	28.00	vendido	21	33
408	35.00	vendido	21	41
409	42.00	vendido	21	42
410	28.00	vendido	21	49
411	35.00	vendido	21	53
412	52.50	vendido	21	55
413	28.00	vendido	21	63
414	28.00	vendido	21	71
415	35.00	vendido	21	75
416	42.00	vendido	21	79
417	42.00	disponible	21	89
418	74.40	inactivo	22	1
419	74.40	inactivo	22	3
420	74.40	inactivo	22	6
421	49.60	inactivo	22	7
422	62.00	inactivo	22	11
423	93.00	inactivo	22	17
424	49.60	inactivo	22	19
425	74.40	inactivo	22	20
426	62.00	vendido	22	25
427	49.60	vendido	22	30
428	62.00	vendido	22	35
429	74.40	inactivo	22	36
430	74.40	inactivo	22	47
431	93.00	vendido	22	61
432	62.00	inactivo	22	64
433	74.40	inactivo	22	65
434	49.60	inactivo	22	66
435	62.00	inactivo	22	73
436	74.40	inactivo	22	86
437	49.60	vendido	22	87
438	62.00	inactivo	22	88
439	60.00	inactivo	23	1
440	75.00	inactivo	23	3
441	75.00	inactivo	23	6
442	90.00	inactivo	23	7
443	90.00	inactivo	23	11
444	75.00	inactivo	23	17
445	75.00	inactivo	23	19
446	75.00	inactivo	23	20
447	60.00	inactivo	23	25
448	90.00	inactivo	23	30
449	112.50	inactivo	23	35
450	112.50	inactivo	23	36
451	112.50	inactivo	23	47
452	75.00	inactivo	23	61
453	90.00	inactivo	23	64
454	75.00	inactivo	23	65
455	112.50	inactivo	23	66
456	60.00	inactivo	23	73
457	90.00	inactivo	23	86
458	75.00	inactivo	23	87
459	75.00	inactivo	23	88
460	88.00	inactivo	24	1
461	88.00	inactivo	24	3
462	88.00	inactivo	24	6
463	70.40	inactivo	24	7
464	88.00	inactivo	24	11
465	132.00	inactivo	24	17
466	105.60	inactivo	24	19
467	88.00	inactivo	24	20
468	70.40	inactivo	24	25
469	105.60	inactivo	24	30
470	70.40	inactivo	24	35
471	88.00	inactivo	24	36
472	88.00	inactivo	24	47
473	70.40	inactivo	24	61
474	132.00	inactivo	24	64
475	88.00	inactivo	24	65
476	105.60	inactivo	24	66
477	88.00	inactivo	24	73
478	70.40	inactivo	24	86
479	88.00	inactivo	24	87
480	105.60	inactivo	24	88
481	102.00	vendido	25	8
482	54.40	inactivo	25	10
483	54.40	vendido	25	14
484	81.60	vendido	25	16
485	102.00	inactivo	25	21
486	81.60	inactivo	25	26
487	68.00	vendido	25	34
488	102.00	inactivo	25	43
489	54.40	inactivo	25	44
490	81.60	vendido	25	45
491	81.60	inactivo	25	46
492	81.60	vendido	25	54
493	54.40	vendido	25	59
494	102.00	vendido	25	62
495	81.60	vendido	25	68
496	102.00	vendido	25	69
497	54.40	vendido	25	70
498	81.60	vendido	25	76
499	54.40	inactivo	25	78
500	81.60	vendido	25	80
501	54.40	inactivo	25	83
502	68.00	vendido	25	84
503	81.60	vendido	25	85
504	68.00	inactivo	25	90
505	81.60	inactivo	25	91
506	81.60	vendido	25	92
507	81.60	vendido	25	93
508	81.60	vendido	25	94
509	102.00	vendido	25	95
510	102.00	inactivo	25	96
511	54.40	vendido	25	97
512	81.60	vendido	25	98
513	68.00	inactivo	25	99
514	81.60	inactivo	25	100
515	47.20	reservado	26	1
516	47.20	disponible	26	3
517	88.50	vendido	26	6
518	88.50	vendido	26	7
519	59.00	disponible	26	11
520	70.80	disponible	26	17
521	70.80	reservado	26	19
522	88.50	reservado	26	20
523	70.80	vendido	26	25
524	70.80	vendido	26	30
525	59.00	disponible	26	35
526	70.80	vendido	26	36
527	59.00	vendido	26	47
528	70.80	disponible	26	61
529	47.20	reservado	26	64
530	88.50	reservado	26	65
531	70.80	vendido	26	66
532	59.00	disponible	26	73
533	88.50	disponible	26	86
534	88.50	vendido	26	87
535	59.00	vendido	26	88
536	154.50	vendido	27	5
537	103.00	disponible	27	12
538	82.40	disponible	27	23
539	103.00	disponible	27	29
540	82.40	disponible	27	32
541	82.40	disponible	27	37
542	82.40	vendido	27	50
543	154.50	disponible	27	51
544	154.50	disponible	27	60
545	123.60	reservado	27	67
546	103.00	vendido	27	74
547	154.50	disponible	27	77
548	154.50	vendido	27	82
549	87.20	disponible	28	1
550	163.50	disponible	28	3
551	163.50	disponible	28	6
552	109.00	disponible	28	7
553	130.80	disponible	28	11
554	87.20	disponible	28	17
555	130.80	disponible	28	19
556	130.80	disponible	28	20
557	163.50	disponible	28	25
558	109.00	disponible	28	30
559	130.80	disponible	28	35
560	87.20	disponible	28	36
561	163.50	vendido	28	47
562	130.80	vendido	28	61
563	109.00	disponible	28	64
564	109.00	disponible	28	65
565	109.00	disponible	28	66
566	163.50	disponible	28	73
567	87.20	disponible	28	86
568	130.80	disponible	28	87
569	130.80	disponible	28	88
570	43.00	disponible	29	8
571	64.50	disponible	29	10
574	43.00	disponible	29	21
575	34.40	disponible	29	26
576	64.50	disponible	29	34
577	43.00	disponible	29	43
578	43.00	disponible	29	44
579	64.50	disponible	29	45
580	64.50	disponible	29	46
581	34.40	disponible	29	54
582	51.60	disponible	29	59
583	51.60	disponible	29	62
584	43.00	disponible	29	68
585	43.00	disponible	29	69
586	51.60	disponible	29	70
587	43.00	disponible	29	76
588	43.00	disponible	29	78
589	51.60	disponible	29	80
590	43.00	disponible	29	83
591	64.50	disponible	29	84
592	64.50	disponible	29	85
593	64.50	disponible	29	90
594	51.60	disponible	29	91
595	43.00	disponible	29	92
596	51.60	disponible	29	93
597	43.00	disponible	29	94
598	51.60	disponible	29	95
599	43.00	disponible	29	96
600	34.40	disponible	29	97
601	51.60	disponible	29	98
602	34.40	disponible	29	99
603	64.50	disponible	29	100
604	159.00	disponible	30	8
605	106.00	vendido	30	10
606	159.00	disponible	30	14
607	159.00	disponible	30	16
608	159.00	vendido	30	21
609	127.20	vendido	30	26
610	106.00	disponible	30	34
611	84.80	vendido	30	43
612	84.80	disponible	30	44
613	84.80	disponible	30	45
614	84.80	vendido	30	46
615	159.00	disponible	30	54
616	106.00	disponible	30	59
617	159.00	disponible	30	62
618	159.00	disponible	30	68
619	106.00	vendido	30	69
620	159.00	vendido	30	70
621	159.00	reservado	30	76
622	84.80	reservado	30	78
623	106.00	vendido	30	80
624	159.00	vendido	30	83
625	159.00	vendido	30	84
626	159.00	vendido	30	85
627	127.20	disponible	30	90
628	127.20	disponible	30	91
629	106.00	vendido	30	92
630	127.20	disponible	30	93
631	106.00	disponible	30	94
632	84.80	vendido	30	95
633	84.80	vendido	30	96
634	84.80	vendido	30	97
635	106.00	disponible	30	98
636	159.00	disponible	30	99
637	127.20	disponible	30	100
638	121.50	vendido	31	1
639	97.20	disponible	31	3
640	64.80	vendido	31	6
641	121.50	vendido	31	7
642	64.80	disponible	31	11
643	121.50	vendido	31	17
644	97.20	vendido	31	19
645	121.50	reservado	31	20
646	121.50	disponible	31	25
647	97.20	reservado	31	30
648	64.80	vendido	31	35
649	81.00	disponible	31	36
650	121.50	vendido	31	47
651	121.50	vendido	31	61
652	121.50	disponible	31	64
653	81.00	vendido	31	65
654	97.20	vendido	31	66
655	81.00	reservado	31	73
656	97.20	vendido	31	86
657	81.00	vendido	31	87
658	81.00	disponible	31	88
659	69.00	disponible	32	1
660	69.00	disponible	32	3
661	103.50	disponible	32	6
662	69.00	disponible	32	7
663	55.20	disponible	32	11
664	55.20	disponible	32	17
665	103.50	disponible	32	19
666	55.20	disponible	32	20
667	103.50	disponible	32	25
668	69.00	disponible	32	30
669	82.80	disponible	32	35
670	82.80	disponible	32	36
671	82.80	disponible	32	47
672	103.50	disponible	32	61
673	55.20	disponible	32	64
674	103.50	disponible	32	65
675	103.50	disponible	32	66
676	103.50	disponible	32	73
677	82.80	disponible	32	86
678	82.80	disponible	32	87
679	103.50	disponible	32	88
680	112.80	vendido	33	1
681	112.80	inactivo	33	3
682	94.00	vendido	33	6
683	75.20	inactivo	33	7
684	141.00	vendido	33	11
685	94.00	vendido	33	17
686	141.00	vendido	33	19
687	94.00	vendido	33	20
688	141.00	vendido	33	25
689	75.20	vendido	33	30
690	75.20	inactivo	33	35
691	112.80	vendido	33	36
692	112.80	inactivo	33	47
693	141.00	vendido	33	61
694	112.80	inactivo	33	64
695	112.80	vendido	33	65
696	141.00	inactivo	33	66
697	112.80	vendido	33	73
698	141.00	vendido	33	86
699	141.00	vendido	33	87
700	94.00	inactivo	33	88
701	74.00	disponible	34	8
702	74.00	disponible	34	10
703	74.00	disponible	34	14
704	74.00	disponible	34	16
705	59.20	vendido	34	21
706	88.80	disponible	34	26
707	59.20	disponible	34	34
708	88.80	disponible	34	43
709	111.00	disponible	34	44
710	59.20	vendido	34	45
711	88.80	disponible	34	46
712	88.80	reservado	34	54
713	88.80	disponible	34	59
714	111.00	disponible	34	62
715	74.00	disponible	34	68
716	88.80	disponible	34	69
717	74.00	vendido	34	70
718	88.80	disponible	34	76
719	111.00	disponible	34	78
720	111.00	disponible	34	80
721	74.00	disponible	34	83
722	59.20	vendido	34	84
723	111.00	disponible	34	85
724	88.80	disponible	34	90
725	74.00	vendido	34	91
726	74.00	vendido	34	92
727	59.20	disponible	34	93
728	88.80	disponible	34	94
729	111.00	reservado	34	95
730	74.00	vendido	34	96
731	88.80	disponible	34	97
732	59.20	disponible	34	98
733	111.00	disponible	34	99
734	59.20	disponible	34	100
735	104.40	vendido	35	4
736	69.60	vendido	35	13
737	130.50	vendido	35	15
738	87.00	vendido	35	18
739	69.60	vendido	35	24
740	87.00	vendido	35	28
741	104.40	vendido	35	31
742	87.00	vendido	35	33
743	130.50	vendido	35	41
744	130.50	vendido	35	42
745	104.40	vendido	35	49
746	104.40	vendido	35	53
747	87.00	vendido	35	55
748	87.00	vendido	35	63
749	87.00	vendido	35	71
750	87.00	vendido	35	75
751	87.00	vendido	35	79
752	87.00	vendido	35	89
753	68.80	inactivo	36	8
754	129.00	inactivo	36	10
755	86.00	inactivo	36	14
756	129.00	inactivo	36	16
757	86.00	inactivo	36	21
758	103.20	inactivo	36	26
759	103.20	inactivo	36	34
760	86.00	inactivo	36	43
761	68.80	inactivo	36	44
762	103.20	inactivo	36	45
763	86.00	inactivo	36	46
764	86.00	inactivo	36	54
765	86.00	inactivo	36	59
766	129.00	inactivo	36	62
767	129.00	inactivo	36	68
768	68.80	inactivo	36	69
769	68.80	inactivo	36	70
770	86.00	inactivo	36	76
771	129.00	inactivo	36	78
772	86.00	inactivo	36	80
773	86.00	inactivo	36	83
774	103.20	inactivo	36	84
775	86.00	inactivo	36	85
776	103.20	inactivo	36	90
777	103.20	inactivo	36	91
778	68.80	inactivo	36	92
779	129.00	inactivo	36	93
780	129.00	inactivo	36	94
781	68.80	inactivo	36	95
782	129.00	inactivo	36	96
783	86.00	inactivo	36	97
784	86.00	inactivo	36	98
785	86.00	inactivo	36	99
786	68.80	inactivo	36	100
787	112.80	disponible	37	4
788	75.20	disponible	37	13
789	112.80	disponible	37	15
790	94.00	disponible	37	18
791	75.20	disponible	37	24
792	75.20	disponible	37	28
793	75.20	disponible	37	31
794	141.00	disponible	37	33
795	112.80	disponible	37	41
796	75.20	disponible	37	42
797	141.00	disponible	37	49
798	141.00	disponible	37	53
799	112.80	disponible	37	55
800	94.00	disponible	37	63
801	141.00	disponible	37	71
802	112.80	disponible	37	75
803	112.80	disponible	37	79
804	141.00	disponible	37	89
805	163.50	disponible	38	4
806	163.50	disponible	38	13
807	130.80	disponible	38	15
808	109.00	disponible	38	18
809	109.00	disponible	38	24
810	87.20	disponible	38	28
811	109.00	disponible	38	31
812	109.00	disponible	38	33
813	109.00	disponible	38	41
814	87.20	disponible	38	42
815	109.00	disponible	38	49
816	163.50	disponible	38	53
817	163.50	disponible	38	55
818	163.50	disponible	38	63
819	87.20	disponible	38	71
820	87.20	disponible	38	75
821	109.00	disponible	38	79
822	87.20	disponible	38	89
823	58.40	disponible	39	4
824	109.50	disponible	39	13
825	87.60	disponible	39	15
826	109.50	disponible	39	18
827	73.00	disponible	39	24
828	73.00	vendido	39	28
829	87.60	vendido	39	31
830	109.50	vendido	39	33
831	87.60	disponible	39	41
832	58.40	disponible	39	42
833	109.50	disponible	39	49
834	73.00	disponible	39	53
835	87.60	disponible	39	55
836	58.40	disponible	39	63
837	87.60	disponible	39	71
838	58.40	disponible	39	75
839	73.00	vendido	39	79
840	58.40	disponible	39	89
841	121.50	inactivo	40	2
842	81.00	inactivo	40	9
843	64.80	inactivo	40	22
844	97.20	inactivo	40	27
845	81.00	inactivo	40	38
846	81.00	inactivo	40	39
847	97.20	inactivo	40	40
848	64.80	inactivo	40	48
849	121.50	inactivo	40	52
850	64.80	inactivo	40	56
851	121.50	inactivo	40	57
852	64.80	inactivo	40	58
853	121.50	inactivo	40	72
854	64.80	inactivo	40	81
855	106.50	vendido	41	4
856	56.80	vendido	41	13
857	71.00	disponible	41	15
858	106.50	vendido	41	18
859	106.50	disponible	41	24
860	71.00	disponible	41	28
861	106.50	vendido	41	31
862	106.50	disponible	41	33
863	85.20	vendido	41	41
864	106.50	disponible	41	42
865	56.80	vendido	41	49
866	56.80	disponible	41	53
867	71.00	disponible	41	55
868	85.20	vendido	41	63
869	56.80	disponible	41	71
870	56.80	disponible	41	75
871	85.20	disponible	41	79
872	56.80	disponible	41	89
873	45.00	vendido	42	1
874	36.00	vendido	42	3
875	36.00	inactivo	42	6
876	36.00	vendido	42	7
877	67.50	inactivo	42	11
878	45.00	vendido	42	17
879	36.00	vendido	42	19
880	54.00	vendido	42	20
881	67.50	vendido	42	25
882	36.00	vendido	42	30
883	67.50	vendido	42	35
884	54.00	inactivo	42	36
885	67.50	vendido	42	47
886	36.00	vendido	42	61
887	36.00	vendido	42	64
888	54.00	inactivo	42	65
889	67.50	vendido	42	66
890	67.50	vendido	42	73
891	45.00	vendido	42	86
892	54.00	vendido	42	87
893	54.00	vendido	42	88
894	42.00	disponible	43	8
895	42.00	disponible	43	10
896	22.40	disponible	43	14
897	33.60	disponible	43	16
898	28.00	vendido	43	21
899	42.00	vendido	43	26
900	42.00	disponible	43	34
901	33.60	disponible	43	43
902	28.00	disponible	43	44
903	33.60	disponible	43	45
904	42.00	vendido	43	46
905	42.00	disponible	43	54
906	42.00	disponible	43	59
907	42.00	vendido	43	62
908	28.00	vendido	43	68
909	33.60	disponible	43	69
910	22.40	vendido	43	70
911	22.40	vendido	43	76
912	28.00	disponible	43	78
913	42.00	disponible	43	80
914	22.40	vendido	43	83
915	33.60	disponible	43	84
916	33.60	vendido	43	85
917	33.60	vendido	43	90
918	33.60	disponible	43	91
919	28.00	vendido	43	92
920	22.40	disponible	43	93
921	28.00	disponible	43	94
922	42.00	disponible	43	95
923	22.40	disponible	43	96
924	42.00	disponible	43	97
925	42.00	vendido	43	98
926	33.60	disponible	43	99
927	33.60	vendido	43	100
928	39.00	vendido	44	2
929	31.20	vendido	44	9
930	39.00	vendido	44	22
931	46.80	inactivo	44	27
932	31.20	vendido	44	38
933	58.50	inactivo	44	39
934	46.80	vendido	44	40
935	31.20	vendido	44	48
936	46.80	vendido	44	52
937	31.20	inactivo	44	56
938	58.50	vendido	44	57
939	31.20	vendido	44	58
940	31.20	inactivo	44	72
941	46.80	inactivo	44	81
942	123.00	vendido	45	5
943	65.60	disponible	45	12
944	123.00	vendido	45	23
945	98.40	vendido	45	29
946	65.60	disponible	45	32
947	82.00	disponible	45	37
948	82.00	vendido	45	50
949	65.60	disponible	45	51
950	65.60	disponible	45	60
951	65.60	vendido	45	67
952	65.60	vendido	45	74
953	98.40	reservado	45	77
954	82.00	disponible	45	82
955	72.00	inactivo	46	1
956	72.00	inactivo	46	3
957	72.00	inactivo	46	6
958	72.00	inactivo	46	7
959	57.60	inactivo	46	11
960	86.40	inactivo	46	17
961	108.00	inactivo	46	19
962	86.40	inactivo	46	20
963	72.00	inactivo	46	25
964	86.40	inactivo	46	30
965	72.00	inactivo	46	35
966	57.60	inactivo	46	36
967	86.40	inactivo	46	47
968	57.60	inactivo	46	61
969	57.60	inactivo	46	64
970	108.00	inactivo	46	65
971	86.40	inactivo	46	66
972	108.00	inactivo	46	73
973	108.00	inactivo	46	86
974	108.00	inactivo	46	87
975	57.60	inactivo	46	88
976	45.00	vendido	47	5
977	45.00	reservado	47	12
978	36.00	vendido	47	23
979	67.50	vendido	47	29
980	67.50	disponible	47	32
981	54.00	vendido	47	37
982	54.00	vendido	47	50
983	45.00	vendido	47	51
984	45.00	disponible	47	60
985	45.00	vendido	47	67
986	45.00	vendido	47	74
987	36.00	vendido	47	77
988	54.00	vendido	47	82
989	48.00	inactivo	48	2
990	90.00	inactivo	48	9
991	72.00	inactivo	48	22
992	60.00	inactivo	48	27
993	60.00	inactivo	48	38
994	72.00	inactivo	48	39
995	60.00	inactivo	48	40
996	90.00	inactivo	48	48
997	48.00	inactivo	48	52
998	90.00	inactivo	48	56
999	48.00	inactivo	48	57
1000	90.00	inactivo	48	58
1001	72.00	inactivo	48	72
1002	72.00	inactivo	48	81
1003	57.60	reservado	49	8
1004	48.00	reservado	49	10
1005	48.00	vendido	49	14
1006	72.00	disponible	49	16
1007	38.40	vendido	49	21
1008	72.00	disponible	49	26
1009	72.00	disponible	49	34
1010	38.40	disponible	49	43
1011	48.00	vendido	49	44
1012	48.00	disponible	49	45
1013	72.00	disponible	49	46
1014	38.40	disponible	49	54
1015	57.60	reservado	49	59
1016	72.00	vendido	49	62
1017	48.00	disponible	49	68
1018	57.60	disponible	49	69
1019	38.40	disponible	49	70
1020	48.00	disponible	49	76
1021	48.00	reservado	49	78
1022	72.00	disponible	49	80
1023	38.40	vendido	49	83
1024	48.00	vendido	49	84
1025	72.00	disponible	49	85
1026	57.60	disponible	49	90
1027	72.00	vendido	49	91
1028	72.00	disponible	49	92
1029	72.00	disponible	49	93
1030	38.40	disponible	49	94
1031	72.00	vendido	49	95
1032	48.00	vendido	49	96
1033	72.00	disponible	49	97
1034	48.00	vendido	49	98
1035	38.40	disponible	49	99
1036	57.60	disponible	49	100
1037	121.50	disponible	50	8
1038	121.50	disponible	50	10
1039	64.80	disponible	50	14
1040	81.00	disponible	50	16
1041	97.20	vendido	50	21
1042	121.50	vendido	50	26
1043	121.50	vendido	50	34
1044	97.20	vendido	50	43
1045	64.80	disponible	50	44
1046	97.20	vendido	50	45
1047	81.00	disponible	50	46
1048	97.20	reservado	50	54
1049	64.80	reservado	50	59
1050	64.80	disponible	50	62
1051	97.20	disponible	50	68
1052	121.50	vendido	50	69
1053	97.20	disponible	50	70
1054	64.80	disponible	50	76
1055	97.20	disponible	50	78
1056	81.00	disponible	50	80
1057	64.80	disponible	50	83
1058	121.50	vendido	50	84
1059	121.50	disponible	50	85
1060	64.80	vendido	50	90
1061	121.50	vendido	50	91
1062	81.00	disponible	50	92
1063	121.50	disponible	50	93
1064	121.50	disponible	50	94
1065	81.00	disponible	50	95
1066	64.80	disponible	50	96
1067	121.50	disponible	50	97
1068	64.80	disponible	50	98
1069	121.50	disponible	50	99
1070	64.80	vendido	50	100
572	64.50	disponible	29	14
573	34.40	disponible	29	16
\.


--
-- Data for Name: tique; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.tique (idtique, codigo, preciopagado, fechaemision, estado, idprecio, idpago, idusuario) FROM stdin;
1	d67cf042-f3af-44fe-a02f-556ef6e30536	54.40	2026-09-19 16:31:22	usado	497	125	38
2	29f77268-925c-4456-89ca-3ce4956c18ba	81.60	2026-09-19 16:31:42	usado	490	125	38
3	fe500bea-ac8d-4697-9400-e28e8d3cceed	81.60	2026-09-22 07:36:10	cancelado	505	280	89
4	1e9c2d2f-478d-4a96-9bba-0a6e3fbd4ff0	102.00	2026-09-22 07:38:50	cancelado	510	280	89
5	eb326a9d-eb99-4191-9241-d09d7e8bc0e2	54.40	2026-09-22 07:39:39	cancelado	482	280	89
6	98f35179-9aab-4d72-a4dc-13f877254666	31.20	2026-09-22 11:20:17	usado	342	144	27
7	c4a4cffb-8c25-4f75-b48d-cbfb574e7c95	74.40	2026-09-23 11:48:42	cancelado	420	66	16
8	a8d0216c-b6e2-4ded-b3fb-6243ffd8db77	62.00	2026-09-23 13:11:10	usado	426	219	74
9	8da2f992-8bdc-4460-844d-8058aefb724a	37.00	2026-09-24 12:56:27	cancelado	26	36	76
10	226c181c-283d-485c-89b7-03866f56b46c	37.00	2026-09-24 12:57:10	cancelado	22	36	76
11	7b97b888-6ca8-4639-b8a2-34fe258ea3ec	21.60	2026-09-24 14:13:14	usado	153	10	36
12	ff64b049-dd59-465a-99cb-a786b300b3b2	21.60	2026-09-24 14:14:40	usado	174	10	36
13	e94d4bf6-5685-46c7-9288-b99ec37e6345	27.00	2026-09-25 03:35:08	usado	166	64	49
14	d5a9297f-bb2b-46f8-b689-8a2e28ee63b2	27.00	2026-09-25 03:36:43	usado	154	64	49
15	c9e58a3a-19e0-4f49-9acd-96d4836d90fe	40.50	2026-09-25 03:37:33	usado	168	64	49
16	37dde779-b0d0-44de-a343-d16d40b08908	29.60	2026-09-26 19:43:49	usado	28	7	32
17	53364f39-0900-4cc1-879c-8d497b341d67	37.00	2026-09-26 19:44:50	usado	34	7	32
18	fd711ef1-4a67-4b3b-92a8-6795cb62b669	67.50	2026-09-27 15:56:13	cancelado	980	174	21
19	761d896f-34b4-415c-9d24-69590ad72929	36.00	2026-09-27 18:05:32	emitido	987	49	93
20	74b7112e-8771-4ff5-a216-89c4e1f214d1	45.00	2026-09-27 18:08:10	emitido	983	49	93
21	e6fe880e-c013-4472-96ec-7ce2174dabac	32.40	2026-09-28 02:32:43	cancelado	160	202	8
22	f076b356-92d6-4c9f-b5af-31f443611acd	87.00	2026-09-28 03:40:16	emitido	738	15	12
23	94ef57d1-c708-421e-9696-8c3f20721f1c	130.50	2026-09-28 03:41:38	emitido	743	15	12
24	f8f90cd0-aa4f-4c60-9083-2e1d2f634a23	87.00	2026-09-28 03:43:21	emitido	751	15	12
25	24ef0307-fa98-446d-b03d-b4cd6be19b0b	49.60	2026-09-28 04:43:16	cancelado	424	249	88
26	359a2a61-9415-4773-99ca-767fa8600e92	49.60	2026-09-28 19:01:29	cancelado	434	283	67
27	a8dd8053-a658-4231-b9db-3975cd0a7e8d	62.00	2026-09-28 19:02:29	cancelado	432	283	67
28	ec83c3a7-02e1-4bda-b586-89eb7582b7a4	37.00	2026-09-28 20:55:07	cancelado	25	102	94
29	85c27e23-623b-469c-bfd6-c4caa801c5e2	74.40	2026-09-28 21:36:00	cancelado	418	236	63
30	955656e2-1252-4452-91c9-2d0d807fc217	87.00	2026-09-28 23:27:26	emitido	750	251	18
31	72f490b9-9ed1-419d-ab55-9a360f1f9981	87.00	2026-09-28 23:27:51	emitido	747	251	18
32	50ac3fb2-2ec4-488e-ab84-d6f0731b135a	111.60	2026-09-29 04:39:34	emitido	189	228	8
33	e7589e7e-971b-466c-994e-b1921d799e0c	154.50	2026-09-29 10:08:21	emitido	536	297	57
34	2b506959-cb85-42be-9977-ad8ad228201f	62.40	2026-09-30 09:44:52	emitido	289	166	17
35	14a536f5-9aaa-482f-947f-e7bd964839d0	27.20	2026-09-30 11:58:30	emitido	222	253	7
36	9dcf921c-c499-42ac-91eb-a3d395a940ba	72.00	2026-09-30 13:44:40	cancelado	1028	287	55
37	cc6742cd-6336-4326-8d13-72b17ef1a2e0	54.00	2026-09-30 20:15:32	emitido	981	218	91
38	183b8fe4-2da0-4c8f-b557-749863547c77	28.00	2026-10-01 00:06:59	emitido	414	243	64
39	d049461e-5f4c-4e57-95ab-59e26f2e692f	42.00	2026-10-01 00:07:33	emitido	409	243	64
40	b0f62777-e09f-4261-b57b-d5ccf55afdc8	64.80	2026-10-01 02:40:50	emitido	1060	269	46
41	6bab84cd-9044-4cdc-b832-04a330d59e9d	121.50	2026-10-01 02:44:20	emitido	1058	269	46
42	bca09bcf-f2d7-4a04-a611-2c87346796c4	23.20	2026-10-01 16:23:22	emitido	314	78	37
43	d4710a77-ec18-42f4-b571-f1c380ccf97f	74.40	2026-10-01 22:11:26	cancelado	193	259	27
44	f300fbb9-7643-4167-b242-f4fb04e3e6f5	139.50	2026-10-01 22:11:32	cancelado	194	259	27
45	4edba06b-c4f4-489e-8566-07fed8c2a991	139.50	2026-10-01 22:12:53	cancelado	188	259	27
46	6402b1b0-5edb-44f1-8d4f-7a77dcf69455	93.60	2026-10-02 05:39:04	cancelado	293	76	23
47	4b72b7f6-334a-411b-89d4-273e3090f945	72.00	2026-10-02 05:50:41	cancelado	1025	67	60
48	c05f557d-8aab-41f5-aa04-8de29c15f0fb	62.40	2026-10-03 07:17:45	emitido	291	237	55
49	99502f68-ff36-4b06-af75-b3340e3cc511	159.00	2026-10-03 17:12:39	emitido	626	159	90
50	af99319c-bd3f-49d8-8c1a-3a9200eb67db	31.20	2026-10-03 23:26:49	usado	935	210	63
51	b246b1e0-80f6-493f-a180-82c16b628200	31.20	2026-10-03 23:30:58	usado	932	210	63
52	cb35db9f-7bb6-428b-b4a8-dfcc57153f35	31.20	2026-10-04 06:28:25	cancelado	340	277	45
53	8b726b3e-45ea-4e92-aa19-67c9fe06f2b5	106.50	2026-10-04 13:44:13	emitido	855	268	85
54	c55484aa-04aa-4211-8eba-2cc691b505fe	50.00	2026-10-04 16:04:57	emitido	127	263	89
55	ddf86f38-2262-4e42-ad53-98853ded47ff	85.20	2026-10-05 02:15:46	emitido	863	32	77
56	6643661d-c21b-424c-a195-1d073bcaea49	80.40	2026-10-05 03:34:16	emitido	68	99	56
57	9ecd16b0-0c27-417d-aa5f-163f247e9b0f	53.60	2026-10-05 03:36:17	emitido	55	99	56
58	462ce793-3330-4437-b03d-8a64bbfc7751	53.60	2026-10-05 04:23:04	emitido	60	289	94
59	122b2298-aa5f-424c-9c4a-0da2e1895da4	53.60	2026-10-05 04:24:28	emitido	59	289	94
60	30c73b7a-62f2-48d9-b7c2-7d84720de430	100.50	2026-10-05 04:25:02	emitido	36	289	94
61	d7f04b29-fde3-4792-9e6e-a99882ff0f42	62.40	2026-10-05 08:25:35	emitido	295	291	53
62	9f6fcb13-174a-4cda-bbe2-37945c3d858a	97.20	2026-10-05 10:21:32	emitido	644	8	76
63	2152e75c-33d4-4f8f-8a75-8d077cdd54db	121.50	2026-10-05 10:23:18	emitido	650	8	76
64	561b504a-b512-45e6-87a2-6ab38993a1f9	56.80	2026-10-05 12:55:14	cancelado	870	187	55
65	22f0383b-3972-4ec8-8dd0-56dc6b537769	53.60	2026-10-06 04:56:39	cancelado	37	238	5
66	50be7808-9a9e-45fc-8057-34a2d41c3bc7	80.40	2026-10-06 04:56:40	cancelado	44	238	5
67	75dbb542-7af6-4587-a50c-02404b225760	67.00	2026-10-06 04:59:43	cancelado	53	238	5
68	72d805fb-7820-4989-8324-fe11c0417b1e	121.50	2026-10-06 06:37:00	emitido	1043	139	79
69	262e3f29-feda-466a-bc4e-294bcfab3c9e	102.00	2026-10-06 07:21:29	usado	509	61	43
70	278ca206-024a-419f-b427-32b412be0045	54.40	2026-10-06 07:23:59	usado	493	61	43
71	1362b116-bfd4-4324-b571-608808811c90	123.00	2026-10-06 09:32:55	emitido	944	150	12
72	dc0833ea-6499-41dd-a6ff-d45a50a3991c	94.00	2026-10-06 10:09:49	usado	685	180	36
73	7ee1db8d-5e52-424a-b581-e9c23779bb27	141.00	2026-10-06 10:10:43	usado	698	180	36
74	bf1efcab-d6cc-4f1c-8344-891fcd22814f	112.80	2026-10-06 10:10:55	usado	697	180	36
75	ddd0c20c-1897-41ba-9f6b-c8c573bdf887	37.00	2026-10-06 11:46:04	usado	21	25	2
76	0be01ef3-c4c0-453f-b863-be3f2801a931	29.60	2026-10-06 11:46:58	usado	17	25	2
77	4cb45d3f-9aed-4c4b-8eab-f76180f97c9f	80.40	2026-10-06 12:23:20	emitido	52	220	38
78	96697d2f-0157-4c9e-b6d8-06e8ccdb78c4	53.60	2026-10-06 12:26:05	emitido	61	220	38
79	a3ed8ef5-be8d-4728-860a-e2566bc676c7	80.40	2026-10-06 12:26:34	emitido	65	220	38
80	73952d56-c8ef-4453-a532-d8ff66ae6541	82.80	2026-10-06 13:26:27	cancelado	103	146	89
81	8f219f26-ff91-4e24-89e0-bf6fa5d77fb3	100.50	2026-10-06 16:52:14	emitido	50	4	93
82	4d7ee5a9-25c0-4eb7-9f81-25097be27ed9	93.00	2026-10-06 17:45:14	usado	431	105	87
83	d1e9e42e-1b08-46be-9d81-fa3d60cd54e2	62.00	2026-10-06 17:45:46	usado	428	105	87
84	9e0efe0d-986d-4beb-8023-4dd0b97b5aa8	54.00	2026-10-07 00:53:30	vencido	880	284	77
85	0799750b-91fa-4ccd-ac59-2e50eb87eabb	91.00	2026-10-07 12:49:15	emitido	318	74	92
86	645cdaee-2693-4877-884d-437b1346329d	123.00	2026-10-08 00:33:54	emitido	942	247	21
87	5c878b3c-d26f-4783-8294-6132e3ea18d9	60.00	2026-10-08 01:30:29	emitido	137	207	100
88	8c2f9378-85db-4aaf-b98b-e18772c61f23	40.00	2026-10-08 01:31:32	emitido	132	207	100
89	8c065db9-023f-4966-b3dc-f5db1fd48b68	91.00	2026-10-08 02:23:04	emitido	319	71	92
90	834b9463-e8b8-4d31-83af-c3ac57cb4786	38.40	2026-10-08 04:18:28	emitido	1023	134	80
91	19b00b5c-8014-43cb-ac63-c7eb2764a11c	48.00	2026-10-08 04:20:53	emitido	1005	134	80
92	1eccb027-d4d8-4e57-b440-93db52245a30	28.00	2026-10-08 07:20:10	emitido	413	198	71
93	43d089ac-4cda-4866-ad51-78065aea8121	35.00	2026-10-08 07:21:25	emitido	411	198	71
94	83d3e7e3-9821-4a57-b8cb-f869a995f5ad	42.00	2026-10-08 07:22:59	emitido	416	198	71
95	21aeff55-da44-42d7-b2c5-ce73403bbd9c	55.50	2026-10-08 07:51:32	usado	23	222	30
96	62ddff6d-6db1-4b3f-9b0e-a0a95d892dc3	59.00	2026-10-08 09:27:01	cancelado	519	211	78
97	5e95ba91-855e-4cff-affa-6ba666e75e5f	112.80	2026-10-08 14:18:54	cancelado	692	165	99
98	a6318a0b-4b5c-4f47-bea9-03793b4f1771	75.20	2026-10-08 14:20:18	cancelado	683	165	99
99	5cd26aec-caef-46ba-9cec-f6ba753cc932	112.80	2026-10-08 14:21:53	cancelado	694	165	99
100	4de70728-fc7c-4f4e-83dd-49a9a9eeeb7c	87.20	2026-10-08 16:56:14	cancelado	560	140	26
101	4f59c76d-214d-4ea4-9d99-8577e1bdbd99	121.50	2026-10-08 22:15:13	emitido	643	88	8
102	63b9a05d-fb44-4084-bc77-646ed5a29fbb	87.00	2026-10-09 02:05:47	emitido	749	98	74
103	56646215-cfa4-4218-8394-809eee760614	69.60	2026-10-09 02:08:41	emitido	739	98	74
104	efbc56e0-605c-49a4-89d3-698feb129cbf	37.00	2026-10-09 11:14:05	cancelado	33	42	45
105	0fcefc51-e2f6-4e07-b95b-a63a05c40380	29.60	2026-10-09 11:15:25	cancelado	16	42	45
106	1840037a-d666-436d-a66e-be88e115244e	72.00	2026-10-09 16:52:16	emitido	1031	30	47
107	67b6666f-ef00-4d41-9c8c-b6c1e7fb6206	64.80	2026-10-09 18:13:22	cancelado	642	79	47
108	d1201b4e-b242-4b28-ac11-14d4b91ea6ed	81.00	2026-10-09 18:15:08	cancelado	649	79	47
109	5c2f21df-09e5-4f0b-acfe-96bca5c41aca	55.50	2026-10-09 18:16:19	usado	31	158	12
110	be9fae45-4c57-4a5a-b52d-db60d0c78579	121.50	2026-10-09 18:17:40	cancelado	646	79	47
111	f46b35da-c052-41d8-9c0d-5b19845b4faf	111.60	2026-10-10 01:09:05	emitido	186	194	28
112	17a3da38-6244-408d-b86d-bcb2258aee35	139.50	2026-10-10 01:09:20	emitido	195	194	28
113	91344860-fffa-4cd6-975b-0847adb9fecb	111.60	2026-10-10 01:11:02	emitido	190	194	28
114	dfc6fcdd-f25c-44d3-9364-2f6dec9e0087	36.00	2026-10-10 04:12:27	vencido	886	82	34
115	ece70b53-ffaa-4267-a783-8e832eadc662	27.00	2026-10-10 06:15:17	cancelado	158	59	11
116	2b6c78c3-5ede-488c-8694-b01b7a04ce7c	60.00	2026-10-10 12:13:12	usado	77	234	77
117	cb41d6bf-51a3-4890-a124-9a8d85d2eed2	75.00	2026-10-10 12:15:19	usado	82	234	77
118	504844d1-05b6-43ba-b686-ddac8fd15fdb	51.00	2026-10-10 13:42:26	emitido	225	182	41
119	299f1274-ebdc-4947-a6fd-87a4af7c358f	127.20	2026-10-10 17:45:35	emitido	609	145	31
120	54bc1669-9d91-45f6-aa32-e3f649b223e7	84.80	2026-10-10 17:46:13	emitido	634	145	31
121	8cab4398-64ca-4b8b-86ce-984f98bff775	104.40	2026-10-10 18:12:11	emitido	735	206	67
122	3db7f011-8264-4138-87a7-564c814f25d7	87.00	2026-10-10 18:16:41	emitido	742	206	67
123	f6141138-437a-4c01-9032-58d0ccba2999	81.60	2026-10-10 18:40:33	usado	506	199	30
124	090a38cb-67a8-488c-99bf-fca37ec51de4	54.40	2026-10-10 18:44:20	usado	511	199	30
125	bb4e8293-b6d4-4f7e-ad40-d85db6ca0d78	54.40	2026-10-10 18:44:28	usado	483	199	30
126	22afe862-5220-4076-9b7d-6d3c22f88ea5	32.40	2026-10-11 20:25:29	usado	170	23	26
127	02cddaf9-a4a1-4e57-b1c3-7d446ddf396c	65.60	2026-10-11 20:29:06	cancelado	943	54	93
128	3e5df9da-7195-40c4-9801-4e7edb226607	65.60	2026-10-11 20:31:14	cancelado	949	54	93
129	4fc5588e-68a6-4f59-ae0e-3038a7d6b8d0	40.00	2026-10-11 21:16:37	emitido	4	295	49
130	ecba4ac1-2ce6-4f36-9400-360133a12cbc	42.00	2026-10-11 23:42:20	cancelado	913	264	86
131	19720774-d8ba-4eb9-a9b3-45c5af9dcd89	22.40	2026-10-11 23:44:28	cancelado	923	264	86
132	45e3e8a2-73eb-4be8-aa3a-8da47cb9c6d2	32.40	2026-10-12 03:06:01	usado	161	110	93
133	d28062bc-fc10-4487-8fa8-604d34b31948	40.50	2026-10-12 03:07:39	usado	184	110	93
134	d4dd95dc-f1fd-4815-96e7-cb594e2531d2	40.50	2026-10-12 06:18:32	usado	169	27	82
135	512fe219-510a-41b7-babc-f15aade4ff33	40.50	2026-10-12 06:19:31	usado	172	27	82
136	4239ef27-5ba0-4649-890c-c1728bc34589	21.60	2026-10-12 06:20:16	usado	178	27	82
137	bd27110a-88a2-498c-b206-c63df1102feb	104.40	2026-10-12 06:26:39	emitido	746	94	31
138	1730d362-b600-4f84-aba0-d66ff399a5e9	87.00	2026-10-12 06:29:34	emitido	740	94	31
139	b21aeac6-cde2-499e-b3c4-4e05aa197813	130.50	2026-10-12 06:30:21	emitido	737	94	31
140	0ad20203-dc8c-43b4-a1e8-43bb3a22d2ef	45.00	2026-10-12 15:30:48	vencido	891	70	98
141	76cfa9ec-9934-4117-9c92-979ed77ab89c	67.50	2026-10-12 15:30:55	usado	883	70	98
142	8a4f62cc-fc21-4b3a-84b1-20c61283a224	141.00	2026-10-12 15:34:50	usado	699	239	86
143	1bafe4eb-19bc-4cae-9a1e-c1da763d4cb8	112.80	2026-10-12 15:36:31	usado	691	239	86
144	a5ceefb4-2dc0-4761-974b-9fc038cd7bd4	112.80	2026-10-12 15:36:32	usado	680	239	86
145	cc193b49-5e1f-4297-9504-a46050f65a78	73.00	2026-10-12 22:02:23	emitido	828	116	13
146	fbbec4aa-ff3e-41d5-8673-c5ca7544c448	45.00	2026-10-13 00:43:13	emitido	985	106	97
147	0584a52d-061e-4a41-8607-0a8ade4f2ef6	81.60	2026-10-13 01:43:19	usado	495	127	13
148	d8e326cc-7510-4eed-b913-f0a87d31a6f0	81.60	2026-10-13 01:43:32	usado	512	127	13
149	36bb6f1c-c4e0-4ad3-b748-b60111c66ab1	67.50	2026-10-13 05:13:03	usado	890	252	22
150	dbf2696f-ac64-4944-bf0c-4b082fc42902	72.00	2026-10-13 05:37:33	emitido	1027	155	95
151	c0aa86bd-b224-4f30-a24e-950dec7278ba	48.00	2026-10-13 05:40:12	emitido	1034	155	95
152	50654593-2f07-4b5e-8044-168078ada7fa	72.00	2026-10-13 05:40:14	emitido	1016	155	95
153	a0f38c29-71a8-43f1-96f3-a85317afa805	29.60	2026-10-13 10:32:45	usado	30	128	4
154	180bfa11-ecc4-4c56-9439-529ed9f50693	44.40	2026-10-13 17:10:16	usado	27	138	98
155	02e69241-b95a-49a7-8103-5a9fa68e5ec2	72.80	2026-10-14 00:56:47	emitido	322	96	28
156	51969322-b4aa-405d-99af-b0951704e75f	54.00	2026-10-14 03:02:05	usado	893	91	98
157	704bb1da-3e51-4704-94bc-320bf2f4b65e	45.00	2026-10-14 03:03:45	vencido	873	91	98
158	a874a2d7-05a5-4ce3-aef2-ef17dfbff1c8	159.00	2026-10-14 14:01:27	emitido	624	276	67
159	dfc64567-3db5-4df2-95e3-5d7dfce66bac	84.80	2026-10-14 14:03:28	emitido	611	276	67
160	8e0c0211-ba7c-4910-81c0-0242651e47da	87.00	2026-10-14 18:07:32	emitido	748	117	4
161	0c10367b-d4d2-4c96-8f22-c684ac4d956e	130.50	2026-10-14 18:10:16	emitido	744	117	4
162	c6cd0475-6a3e-478d-bbc4-0d14524fbe51	82.80	2026-10-14 18:38:05	emitido	102	163	79
163	0037a543-5000-4bfa-80d9-28fb652f00e8	62.40	2026-10-14 20:16:34	cancelado	288	85	76
164	edb75449-aca3-405d-a364-787d7b25f281	93.60	2026-10-14 20:18:51	cancelado	300	85	76
165	667c6ddf-2d0d-4991-8b21-46b3fa11935b	44.40	2026-10-14 21:10:10	usado	35	46	18
166	ced32fd0-d9ae-4760-98a9-bcaeb3380a7f	22.40	2026-10-15 03:05:40	emitido	911	137	49
167	89625cbe-d299-4810-90f6-deeb54aacbbd	74.40	2026-10-15 10:47:53	emitido	192	184	92
168	a34725d3-4144-49ba-b81f-8f57fe53addd	111.60	2026-10-15 10:50:28	emitido	191	184	92
169	06ce361b-b78d-4a3f-93c0-e9f58d4845f4	68.00	2026-10-15 11:09:07	usado	487	124	49
170	0244bb30-d12e-4c53-9355-d14b4bac9147	28.00	2026-10-15 16:59:26	emitido	908	12	33
171	e3dde165-45b6-47b2-b7fd-7df9d172a85d	91.00	2026-10-15 21:05:58	emitido	325	153	23
172	8c1bb17e-7468-4392-8d98-107e3b135780	109.20	2026-10-15 21:07:28	emitido	332	153	23
173	db09d7c1-1f61-4225-a145-d929080aa659	117.00	2026-10-16 02:18:33	emitido	297	254	50
174	f92d19a8-f472-4263-b213-8ee8feb6825f	109.20	2026-10-16 03:36:41	emitido	321	37	26
175	a9701b36-8c54-4036-93f8-d7ad33788c23	91.00	2026-10-16 03:38:22	emitido	328	37	26
176	0962dc29-5981-499f-9e06-ab9e535319a7	136.50	2026-10-16 03:38:27	emitido	335	37	26
177	cf363dd5-efdd-45dc-9aee-db0f9188c585	62.00	2026-10-16 03:44:46	cancelado	422	132	85
178	fcd401e7-9f42-4cbc-aec5-dbacbe9f0c3f	81.60	2026-10-16 11:19:17	usado	508	186	7
179	de3eaf4f-ef7b-4b00-b39f-87afc9caff16	102.00	2026-10-16 11:20:48	usado	481	186	7
180	0c1286b1-7a56-47f4-bdb3-08091dea4ae8	81.60	2026-10-16 11:20:59	usado	503	186	7
181	a83a5d0d-1ae2-4df8-bcd6-b904b382e47d	21.60	2026-10-16 13:55:42	usado	173	231	13
182	f3301c6e-b845-4137-b7fc-81a5173a8bf3	32.40	2026-10-16 13:55:55	usado	157	231	13
183	6699d093-efff-4077-abc5-15e5204c4b14	67.50	2026-10-16 15:44:27	usado	881	84	58
184	3bf88193-c850-4b5d-a2ef-f12bfde580be	56.80	2026-10-16 16:53:49	cancelado	872	39	97
185	3f8ce2ec-7158-4979-a653-ddc384c165d3	71.00	2026-10-16 16:55:24	cancelado	867	39	97
186	13e2fd8c-3c92-43d3-8d01-20c03e4882db	36.00	2026-10-16 23:45:14	usado	879	107	85
187	234297c4-a209-4adf-a800-3ea07af7302a	45.00	2026-10-16 23:46:14	usado	878	107	85
188	f30c3fab-0951-436d-b943-224ab59d7396	36.00	2026-10-16 23:48:24	usado	882	107	85
189	3ee99517-8e12-4a1a-8331-7722040a060d	72.80	2026-10-17 03:44:34	emitido	323	112	67
190	8efe89b3-28e0-45fc-86df-ba24dcaa42bd	72.80	2026-10-17 03:45:48	emitido	334	112	67
191	6b6d0e64-efb1-48af-b685-6b959e407963	55.20	2026-10-17 10:28:42	cancelado	100	168	1
192	1aaca647-e017-4bd1-82dd-40055adca942	55.20	2026-10-17 10:31:10	cancelado	96	168	1
193	3123eb6a-7620-4306-8f6c-fece3ebed440	35.00	2026-10-17 13:58:49	emitido	408	151	99
194	1525d713-300a-4edd-b52a-f803a800d303	42.00	2026-10-17 14:02:16	emitido	405	151	99
195	de9031fd-c363-4270-a995-4e03c57c303b	28.00	2026-10-17 14:02:51	emitido	407	151	99
196	07a292b3-4f54-46c9-b515-b2e8d2878881	59.20	2026-10-17 14:34:35	cancelado	727	278	1
197	62d3ca9f-e720-47b7-8428-10b619ba358c	33.60	2026-10-17 16:44:38	cancelado	926	148	75
198	6c22514a-79f4-48f2-a016-e009bd7d05e1	33.60	2026-10-17 16:46:13	cancelado	918	148	75
199	64e5c807-f5ef-4081-a827-440f5d86b976	42.00	2026-10-17 16:46:34	cancelado	922	148	75
200	e991576b-9b0c-4683-ad68-a1468f38e728	69.00	2026-10-17 19:15:55	emitido	91	250	52
201	b4368509-15e4-4b8d-bbba-1d459f749923	69.00	2026-10-17 19:19:29	emitido	101	250	52
202	3afc58b5-9470-4e77-bf54-f645845ee8b1	39.00	2026-10-17 19:32:33	vencido	930	50	96
203	a88d46ed-414b-4f87-bf2f-d0344d8bead2	31.20	2026-10-17 19:34:30	usado	929	50	96
204	a118c84e-f1e6-4178-ae58-ab76f722ac6a	87.60	2026-10-17 21:46:34	emitido	829	147	39
205	90c949ce-019a-4b93-a9f0-10f1f2fc9e75	81.00	2026-10-18 03:52:22	emitido	657	104	42
206	6b56ee2a-407a-4c8b-b99c-c86127e54c77	43.20	2026-10-18 05:21:00	emitido	355	90	73
207	4e95914e-2fac-4ed9-9dd7-21aef691bc1e	34.80	2026-10-18 06:27:57	emitido	310	172	68
208	ee656584-91a2-4c43-bf3e-66592f28d816	70.80	2026-10-18 07:41:04	cancelado	528	204	15
209	0074a450-c8ff-4de8-a187-041301a9e2c1	59.00	2026-10-18 07:41:16	cancelado	525	204	15
210	3e5d9df0-45dd-46a0-852f-6540b311fdc7	29.00	2026-10-18 15:13:14	emitido	302	58	34
211	6e5b01aa-5e3d-4afd-a724-45399b62055e	29.00	2026-10-18 15:16:18	emitido	304	58	34
212	a69ee324-149c-4796-831c-a307dad5144e	34.80	2026-10-18 15:16:59	emitido	311	58	34
213	aa7370e9-ca9c-49ad-ad7a-6b8db2ec2e58	36.00	2026-10-18 22:43:17	usado	874	192	72
214	0f2436cf-5d42-4d9a-96d4-72ec786d9bca	54.00	2026-10-18 22:43:53	usado	892	192	72
215	80e99377-a3b7-4109-a64b-df71498603bf	67.50	2026-10-18 22:47:31	usado	889	192	72
216	4796b318-8e85-4ba6-8079-832c4f099a7a	84.80	2026-10-19 01:00:16	emitido	633	176	83
217	4a2eeffa-c9bc-4d61-a1bb-c47f2a91e072	106.00	2026-10-19 01:01:50	emitido	619	176	83
218	b9beeed4-d308-4db8-b9ca-2df526718471	54.00	2026-10-19 08:39:44	emitido	356	89	16
219	dd8d84dd-0d52-41cf-a66d-38fb7d0e0ea3	43.20	2026-10-19 08:43:28	emitido	351	89	16
220	7ba06ca6-4d00-4acb-a46c-62991fc27d49	70.80	2026-10-19 09:52:14	emitido	526	152	92
221	5d6af01c-186b-481f-8ab3-26cf3566d570	91.00	2026-10-19 10:47:22	emitido	317	173	76
222	a370f681-9814-44e8-a446-a580c4d752dc	136.50	2026-10-19 10:49:45	emitido	327	173	76
223	2468038c-671b-4d63-a738-f5045ec0ac0b	40.00	2026-10-19 12:12:30	usado	74	178	21
224	1ae95dcb-a9e2-42f6-ab23-0f1e8730cfb4	64.80	2026-10-19 13:02:09	emitido	640	130	82
225	f47db457-535a-48ce-9547-d66663e670bd	97.20	2026-10-19 13:02:24	emitido	654	130	82
226	30cdbf5c-248f-44cb-9025-a0d7a23a12b3	59.20	2026-10-19 13:32:02	emitido	710	235	94
227	5b6f1bd0-182b-4038-bdd2-d1f4ea014c3a	28.80	2026-10-20 00:16:45	emitido	350	266	22
228	0a6b0433-2490-46c4-bd57-4d612af3cee7	73.00	2026-10-20 02:03:41	emitido	839	290	68
229	38cdc42b-6f73-4440-abfb-c8066167844f	85.20	2026-10-20 04:58:47	cancelado	871	272	87
230	8ed26a58-6d11-4360-a013-e42336968285	36.00	2026-10-20 07:26:46	emitido	366	242	26
231	4e0e4d17-e215-494c-ae3c-f87fd9590c6a	54.00	2026-10-20 07:29:15	emitido	358	242	26
232	1d4e23ce-ae8a-474b-8d88-bab26972fdaf	42.00	2026-10-20 10:13:00	emitido	925	205	5
233	6e49a76d-1bce-46f9-8826-a320cf58ad68	33.60	2026-10-20 10:14:07	emitido	927	205	5
234	72ecb4e5-0be9-4969-bdad-4b3aea9e3c1b	28.00	2026-10-20 10:15:35	emitido	898	205	5
235	1d04cca3-37fa-4af0-a51e-b602cf45c176	93.00	2026-10-20 11:47:59	cancelado	199	245	100
236	ada39543-e5cf-4645-900f-ed3312292b0c	72.00	2026-10-20 15:18:54	cancelado	1009	161	63
237	1809468f-03dd-4b35-b355-42ae0f0dec34	130.80	2026-10-20 22:02:48	emitido	562	69	36
238	b60eb01d-46ec-46a9-9b43-861d525c58c2	36.00	2026-10-21 00:37:13	emitido	978	201	8
239	cac2cd3b-afed-4dc6-aaca-2b2f9a077e3d	27.00	2026-10-21 02:38:09	usado	164	62	11
240	0b9fc06a-6c62-4599-b73b-01f64217f526	81.60	2026-10-21 03:30:23	vencido	484	52	4
241	edf8e880-2574-4cb8-bee2-38234217a8bd	102.00	2026-10-21 03:33:06	usado	496	52	4
242	5f5b32ef-8c4a-4d52-aef1-d1caee4121cd	87.60	2026-10-21 03:40:16	cancelado	825	72	74
243	b2781cff-abc7-4de9-a9d6-1d1428014060	31.20	2026-10-21 03:44:14	cancelado	937	190	52
244	e7e6793d-1577-424d-8b42-c3681800aace	53.60	2026-10-21 04:48:25	emitido	63	224	61
245	69d1c75a-d46f-4629-834b-2b35a44b4961	65.60	2026-10-21 12:07:13	emitido	952	285	71
246	36018d57-11de-43a5-b1a7-c096bda29e0e	59.00	2026-10-21 18:11:27	emitido	527	45	46
247	6c8e4fe2-a2b1-44a4-b42f-f52ec5ee4301	88.50	2026-10-21 18:11:42	emitido	518	45	46
248	2645291d-66dd-4999-a398-a82315ddad49	70.80	2026-10-21 18:14:09	emitido	524	45	46
249	f5b9946b-dab2-45fc-b9ab-de11b3450381	82.80	2026-10-21 18:58:34	emitido	98	274	19
250	48fb7970-7337-4fb7-970d-248623dc7cef	46.80	2026-10-21 20:23:35	usado	936	293	83
251	f18c1b8a-113d-4bc2-9d0e-2653dbd2698a	58.50	2026-10-21 20:26:45	usado	938	293	83
252	1aae8d49-393c-421b-9227-cadce0060855	163.50	2026-10-21 20:47:39	emitido	561	175	43
253	340a5d94-71b7-47b7-8ec8-bf95d07978b8	70.80	2026-10-21 22:32:59	emitido	531	273	11
254	173cd84f-c953-453f-8684-b5c4543e1699	88.50	2026-10-21 22:33:57	emitido	534	273	11
255	e62efbd4-ca28-402f-bfa1-048436decfb6	59.00	2026-10-22 02:44:22	cancelado	532	6	53
256	19f9a48b-d224-4aca-865f-7bc72958dc72	22.40	2026-10-22 03:33:04	emitido	910	17	16
257	54906c1e-e45e-4ec8-b7f5-8ddf5a10d956	84.80	2026-10-22 09:35:06	emitido	632	212	34
258	a121f491-556b-4e48-adbf-8781119f17fd	159.00	2026-10-22 09:37:45	emitido	625	212	34
259	e1236587-5991-4826-a66e-165924236b88	106.00	2026-10-22 09:39:33	emitido	629	212	34
260	4e55982f-8480-46ba-a502-48eb022bf675	75.00	2026-10-22 13:31:57	emitido	3	216	68
261	4c082ec3-de36-4a05-a367-dd3ddad783b8	75.00	2026-10-22 13:34:05	emitido	8	216	68
262	8d565010-c2be-4108-b34e-7f0eb6776c89	50.00	2026-10-22 13:34:48	usado	78	286	77
263	be2310fd-e34c-48ef-81ee-b48afdf09ce4	54.40	2026-10-22 18:38:00	cancelado	489	225	85
264	0e3bd6ad-fad2-4ea4-8365-1692fc7798b0	68.00	2026-10-22 18:38:59	cancelado	513	225	85
265	57fc4218-fd42-4b77-bf33-fef3c30ed50d	154.50	2026-10-22 19:15:06	emitido	548	226	7
266	98a476cc-ad82-4738-aa68-0ee2572a585b	104.40	2026-10-22 22:00:14	emitido	745	149	56
267	055c27eb-63da-4c5b-b5c8-f1c7d1e5a264	104.40	2026-10-22 22:04:36	emitido	741	149	56
268	8e469811-e2f5-47b9-9c05-7e5fc2055c5e	43.50	2026-10-22 22:06:40	emitido	308	196	74
269	fa978a3d-06b9-4a4c-9c29-7cff1dc0ec99	23.20	2026-10-22 22:10:50	emitido	309	196	74
270	0b78e1e6-deb6-490b-a145-310d6d49d4b8	74.00	2026-10-22 22:57:11	emitido	730	299	43
271	b0bc04e5-5986-4a3a-8473-afb736065411	59.20	2026-10-22 23:00:44	emitido	722	299	43
272	27483f68-a240-43c1-b84b-f8c24d966e0c	74.00	2026-10-22 23:01:16	emitido	725	299	43
273	e18e9e09-1c9b-4d30-a168-73762212a4cc	27.00	2026-10-22 23:18:01	usado	152	292	96
274	52b3fd14-1771-4a4a-8092-ba9ebe72560e	27.00	2026-10-22 23:19:54	usado	165	292	96
275	faaff82a-9152-4647-93f1-b62b231b4f4e	40.50	2026-10-22 23:20:47	vencido	175	292	96
276	8385aa9f-9f43-4156-98ff-a599b6a07457	70.80	2026-10-23 05:01:31	emitido	523	111	29
277	64fe589f-d927-4633-81cd-df75582256a2	59.00	2026-10-23 05:05:08	emitido	535	111	29
278	ff88f8eb-bf02-4b83-8900-bd6f7d312e4c	60.00	2026-10-23 06:44:57	usado	76	160	32
279	47a887df-ec24-418b-8421-4ea28e4ffe10	75.00	2026-10-23 08:33:01	emitido	123	115	17
280	1ef941c3-7779-4306-8c17-54e82f7bd8de	60.00	2026-10-23 08:36:56	emitido	119	115	17
281	a37280d7-f0e9-43ce-aeb6-d20ca052faa7	40.00	2026-10-23 08:37:31	emitido	125	115	17
282	bcd824c9-b7ed-4913-a4ed-87bf0ee70b8b	45.00	2026-10-23 08:38:41	emitido	986	126	1
283	1735883a-4b9e-4275-84eb-6c12de3db0fa	54.00	2026-10-23 08:39:26	emitido	982	126	1
284	291eb74f-910b-4648-b21b-5eff4c8ba4d3	102.00	2026-10-23 12:34:22	usado	494	257	85
285	12e31079-4744-42c0-a139-0af86ca67b37	87.00	2026-10-23 13:43:42	emitido	752	21	83
286	51f03cc4-d1dd-4dfc-9a8f-d5da2797a4ad	106.50	2026-10-23 23:40:10	emitido	861	241	83
287	24507177-6b64-47af-9fb9-c9d52fef2315	141.00	2026-10-24 06:17:10	usado	693	95	20
288	816749bc-5583-467a-8862-21c388eb68a1	112.80	2026-10-24 06:18:33	usado	695	95	20
289	43c34130-74ae-4ee3-be22-82072029e9ae	141.00	2026-10-24 06:19:01	usado	686	95	20
290	db1b9062-a826-4f33-af39-fe9b4e4e7228	22.40	2026-10-24 10:07:45	emitido	914	77	51
291	35b636bd-85e8-4874-b442-b9e5283a07c4	28.00	2026-10-24 10:08:08	emitido	919	77	51
292	4233fff6-40bd-4457-ba3f-9d3524948f1a	81.00	2026-10-24 12:23:17	emitido	653	38	63
293	47daba5f-f798-4adb-a6af-bcfd8edb1101	121.50	2026-10-24 12:26:20	emitido	638	38	63
294	500f4298-12fd-4fdc-ab0e-24c8dd50631d	69.60	2026-10-24 14:47:10	emitido	736	262	1
295	192f6cad-8fb1-46bc-808d-f0101f53c444	82.00	2026-10-24 18:20:49	cancelado	954	81	95
296	514c8d82-cd93-4a8c-8826-1d8c2a51cd93	82.00	2026-10-24 18:24:11	cancelado	947	81	95
297	38a14eed-6fca-46f6-853c-25d575b8df5f	42.00	2026-10-24 23:47:58	emitido	401	275	33
298	19b6defe-2c4b-4978-b329-8f84a8efbe1c	52.50	2026-10-24 23:48:37	emitido	412	275	33
299	5386902b-7381-4e3f-bbd1-ff713a9428d3	43.50	2026-10-25 02:01:09	emitido	305	271	50
300	a0ec4ad5-4064-46ab-8622-710788ad2e4c	34.80	2026-10-25 02:04:17	emitido	301	271	50
301	490ecec2-b95d-4e3a-8e9b-411e06844d0e	82.40	2026-10-25 04:12:37	emitido	542	28	80
302	ff6bc666-44ea-4db6-8dcc-cc439a9619a5	56.80	2026-10-25 04:54:12	emitido	856	294	72
303	58d18942-5e3d-4dc2-a7f2-1aef74e196bc	74.00	2026-10-25 07:45:30	emitido	726	255	6
304	6e102804-9f44-4ac4-9e2e-fb6ea3a5389e	31.20	2026-10-25 08:07:51	usado	939	65	39
305	55bdb831-a1bb-4280-b890-72dc06c0c7be	46.80	2026-10-25 08:08:04	usado	934	65	39
306	120b7ac5-4231-47a8-a604-bbdfc10267fb	81.60	2026-10-25 08:31:47	usado	507	109	47
307	1b31eb53-6fa2-442d-922a-4a6a240cdd48	81.60	2026-10-25 08:34:05	usado	492	109	47
308	8e4a6f4b-15fd-41a7-89f0-3465c6b0ea3e	60.00	2026-10-25 09:23:08	cancelado	85	265	72
309	74128279-9ff5-4b11-8566-0c4a3cf6f02e	40.00	2026-10-25 09:23:51	cancelado	89	265	72
310	fa9b787b-db9d-45d9-a518-e7f909d7f042	40.80	2026-10-25 14:26:57	emitido	226	141	62
311	f0e95b29-9745-449c-a182-ee344ac74c60	45.00	2026-10-25 16:34:23	cancelado	984	156	46
312	764bfa26-4c73-4306-bcba-5300af1c98f8	121.50	2026-10-25 18:42:52	cancelado	1063	229	35
313	aa8f98fc-a73a-400e-b98b-8885bad54be3	29.00	2026-10-25 19:15:45	cancelado	303	75	91
314	1137be05-176e-4ad6-bfe9-7cb0b98eaca8	159.00	2026-10-25 21:14:06	cancelado	636	213	41
315	fdbe091a-bc5b-42ed-a915-9361523613d8	159.00	2026-10-25 21:14:58	cancelado	607	213	41
316	8102378a-076f-42ed-bb74-bcb3b9a6ac03	60.00	2026-10-25 22:08:11	emitido	114	24	14
317	2080e569-c520-4865-a0ca-6898c2c07646	60.00	2026-10-25 22:12:55	emitido	110	24	14
318	73398409-82b5-4e08-9d8b-233ba424de68	159.00	2026-10-25 22:25:25	emitido	620	48	61
319	23aad712-27de-43c9-aa12-82cfd06f1cb6	159.00	2026-10-25 22:26:46	emitido	608	48	61
320	d7943b14-1dfe-47d4-8662-6d71088379f4	106.00	2026-10-25 22:29:00	emitido	623	48	61
321	7f52888b-5e3c-4e3b-828b-9e0507cf616a	75.00	2026-10-25 23:32:02	emitido	12	97	30
322	0aa99963-7b6d-4cf4-9bef-13fb7982e7e4	31.20	2026-10-26 02:27:35	usado	344	181	4
323	00848517-cc2b-4fd2-ad76-7b6786fd107e	103.00	2026-10-26 03:57:44	emitido	546	162	16
324	eb2f7d64-f34a-4e53-9652-4dd8fe4edddc	93.00	2026-10-26 05:12:28	cancelado	197	122	61
325	8f827169-3e70-4d7f-9901-aaa547f99abb	60.00	2026-10-26 06:29:04	emitido	107	185	92
326	d14307f7-2879-4964-aef3-3f8b8c994cae	40.00	2026-10-26 06:29:21	emitido	136	185	92
327	e9797b77-8d31-45b8-9224-dc0d6e3afb13	56.80	2026-10-26 09:41:49	emitido	865	3	82
328	53ea8d20-3ebc-4bf0-a34b-4b1909d06c32	50.00	2026-10-26 12:54:24	emitido	128	9	69
329	1623ba7a-65de-4703-9412-24fb8c3731c0	50.00	2026-10-26 12:56:14	emitido	129	9	69
330	7daa6610-3c23-4c1e-a8af-6013949211c5	60.00	2026-10-26 14:14:19	emitido	2	296	2
331	e504934f-b3ad-4ffc-a4d2-1a64a2304f93	23.20	2026-10-26 16:33:22	cancelado	313	40	14
332	3d09d451-f41f-40a5-bf75-8940be39a5d5	65.60	2026-10-26 17:58:09	emitido	951	267	72
333	92df070a-cb5e-48cf-9ea0-82fa7f5c2368	82.00	2026-10-26 17:59:12	emitido	948	267	72
334	f5cb875d-a6fe-49fd-88cb-279bdb7769af	51.00	2026-10-26 18:40:53	emitido	233	108	92
335	4cbb4f5b-784b-44a6-902e-2f236498d39e	109.50	2026-10-27 02:23:42	emitido	830	123	16
336	b948d437-4c39-4c0e-ba40-9419bb2fe54d	91.00	2026-10-27 03:59:57	emitido	320	100	48
337	2b9d114f-944b-49cd-af13-3181fa155938	106.50	2026-10-27 04:36:16	emitido	858	244	80
338	543f8b52-3526-406c-9ccc-2c2ec9300b88	72.80	2026-10-27 07:54:37	emitido	326	41	28
339	3f961fe1-3b85-457b-83f8-5a0672a0131d	91.00	2026-10-27 07:58:03	emitido	329	41	28
340	7e3c353e-76ea-497c-8ee2-316952b9edbb	68.00	2026-10-27 08:37:20	usado	502	221	99
341	e1fb2660-b337-44d0-851c-808a82b82f3a	81.60	2026-10-27 08:40:50	usado	500	221	99
342	1fe565c7-3429-45d1-953c-6964ce496cf6	50.00	2026-10-27 10:19:56	cancelado	6	31	86
343	c61ea7cc-2f0f-4aee-9f88-87c8ee03d2a4	75.00	2026-10-27 10:20:56	cancelado	10	31	86
344	2d6389f3-3f44-4f70-8d2e-f1e6d71aeff1	44.40	2026-10-27 13:20:14	usado	24	246	97
345	f261d4db-8ef8-4b62-af39-61ad62fadbb2	80.40	2026-10-27 16:35:01	emitido	42	179	94
346	26294116-8ea4-4600-8ac7-acc2047dfc0f	53.60	2026-10-27 16:37:18	emitido	67	179	94
347	40db6b35-66d1-4c57-959f-c3027cfc5344	37.00	2026-10-27 19:53:29	usado	20	183	34
348	9a357040-0c48-4b1b-89ea-785e65a3fb0c	42.00	2026-10-28 04:50:03	emitido	904	209	52
349	55c3a93f-5b76-4b4a-959d-06b3d33e0135	33.60	2026-10-28 04:51:53	emitido	916	209	52
350	0ff16753-2161-4654-a4fe-de79c07d8cd2	36.00	2026-10-28 05:37:18	cancelado	352	83	91
351	98c442a2-9013-4d4e-864c-819dccbeacf8	54.00	2026-10-28 05:40:40	cancelado	357	83	91
352	09f89632-69fe-43c7-8292-fe842370e729	44.40	2026-10-28 05:41:15	usado	29	279	78
353	76a7c6d5-96f2-4135-baa6-063fa4516b11	29.60	2026-10-28 05:43:16	usado	32	279	78
354	e97e7e41-99be-4b59-9021-dbc80822c49e	29.60	2026-10-28 05:45:38	usado	15	279	78
355	663adbd3-d879-4886-9b59-824f8591ddae	49.60	2026-10-28 10:55:16	vencido	437	157	89
356	99cd7fa6-fb53-4a6c-95a0-95469700d2d1	81.60	2026-10-28 13:40:39	usado	498	73	67
357	542fcec3-e2d7-4be5-baf6-f080c7317458	60.00	2026-10-28 19:11:34	usado	88	14	28
358	2d0ef125-6fcd-48be-b4f0-2a57da3ff743	62.40	2026-10-28 20:07:03	emitido	294	188	30
359	2bc14b74-8a2d-474c-9dd8-3ff2259525c7	36.00	2026-10-28 22:28:04	usado	887	240	96
360	6eaa098a-fba8-4f68-8298-000363f4ebfd	36.00	2026-10-28 22:31:13	usado	876	240	96
361	0546d0c8-d20a-44d1-9bf6-f1476e53efbb	67.50	2026-10-28 22:32:22	usado	885	240	96
362	f45e218e-b769-4880-8d1b-948c4b0056e7	69.00	2026-10-29 02:54:53	cancelado	97	80	49
363	e73501aa-7f8f-449d-bff2-1c47adfb18d6	103.50	2026-10-29 02:55:51	cancelado	93	80	49
364	691a1b81-dbf9-49b3-ac77-e07213eb1e8c	82.80	2026-10-29 02:56:00	cancelado	92	80	49
365	2ac77df9-1e41-4f54-bcbc-a12ea915497c	45.00	2026-10-29 02:56:01	emitido	976	60	82
366	c96b288d-d973-4586-9799-d5dd8cdbc767	121.50	2026-10-29 10:46:36	emitido	1061	129	47
367	3d7797e0-3163-48ad-a769-558c0cdcaa4d	75.00	2026-10-29 13:02:04	emitido	1	288	94
368	60647b85-eadf-4023-a74c-b493b9056920	53.60	2026-10-29 18:04:33	emitido	38	101	70
369	f492cac5-9e92-4172-afff-88ed95af70e2	80.40	2026-10-29 18:05:34	emitido	64	101	70
370	3c2bc3d7-dfc8-4eb0-aa34-bd46b9bae0e8	28.80	2026-10-29 19:15:27	emitido	367	169	70
371	c41fbaea-790d-4b3b-8885-f66c660635a5	54.00	2026-10-29 19:15:54	emitido	362	169	70
372	6d28e0cd-f691-4253-ad07-fc3258328c96	54.00	2026-10-29 19:18:47	emitido	360	169	70
373	000a9ded-afa3-4f1a-9c46-afdb0ac3842e	78.00	2026-10-29 23:16:14	emitido	296	133	90
374	7c18f15e-a0b0-4151-a8f7-83e47838deb3	88.50	2026-10-30 01:21:22	emitido	517	19	65
375	8d26add7-02d1-4d08-8a05-b0fc9dcf9239	28.80	2026-10-31 02:36:08	emitido	365	1	83
376	9ea30ba6-0fc4-4bd1-ac7a-e44e76a5b394	43.20	2026-10-31 02:38:01	emitido	354	1	83
377	844204bb-5ec5-4406-9abc-d6396fdef842	59.20	2026-10-31 04:58:00	emitido	705	298	58
378	ab107a36-a3ae-4007-ae6a-9438b411f8d6	49.60	2026-10-31 05:18:17	vencido	427	193	11
379	c819fdf8-ee06-428b-b7cd-e542ec131e88	141.00	2026-10-31 09:01:49	usado	688	227	24
380	5a468da3-e8c4-4523-a51d-dc7168047308	75.20	2026-10-31 12:19:31	usado	689	93	65
381	48fea247-6147-4f07-9c8c-be3a303a5480	94.00	2026-10-31 12:23:43	usado	687	93	65
382	f67a636f-9bb3-45f9-9fd8-5d31ffeb0f66	51.00	2026-10-31 13:47:39	emitido	234	270	82
383	b32749c3-7e44-4ba7-a5c3-9f4a2bf64edb	97.20	2026-10-31 16:19:57	cancelado	639	248	76
384	50cd44f3-7190-4c55-bbc2-f73fa46d6a4a	121.50	2026-10-31 16:21:02	cancelado	652	248	76
385	3c7f2da4-8d13-4f08-ac35-6907cc786432	81.00	2026-10-31 16:21:46	cancelado	658	248	76
386	493325f7-81c0-4909-ba18-a4515b26ffa3	39.00	2026-10-31 20:27:47	usado	928	200	5
387	775cb622-4bf1-4355-bd61-213c6f81b929	97.20	2026-10-31 21:25:18	emitido	1046	47	92
388	388ca896-a02f-49a6-a32e-e1a8a39c54c5	64.80	2026-10-31 21:25:48	emitido	1070	47	92
389	6b9153a6-2723-4dcb-8c71-df90b6d1d893	48.00	2026-11-01 01:10:32	emitido	1024	197	38
390	e661f350-7b88-4bc4-b79c-d64a65c69a32	38.40	2026-11-01 01:13:44	emitido	1007	197	38
391	1d244688-e3b4-4bae-992d-11965f1e173a	48.00	2026-11-01 02:59:44	emitido	1004	18	58
392	a67ceb0e-8873-4030-83ad-a93f09cf146d	57.60	2026-11-01 03:02:23	emitido	1015	18	58
393	3622f252-ddb1-4b7a-a84c-88a55d239ca1	57.60	2026-11-01 03:02:53	emitido	1003	18	58
394	9cbea504-d94a-4095-b2e1-8546466c8f0b	93.60	2026-11-01 04:25:54	emitido	299	55	8
395	a6df752d-0ad7-4446-a22d-bc932a2cff48	78.00	2026-11-01 04:26:16	emitido	298	55	8
396	fb3627c8-356a-4641-a319-bcc94d2e4150	65.60	2026-11-01 05:12:42	cancelado	946	16	62
397	8f3cc013-6b71-4ef7-b2c0-99f4bfaf57f7	65.60	2026-11-01 05:14:36	cancelado	950	16	62
398	9e6a7f7a-6598-4095-8204-a5fe4f8ffd0e	88.80	2026-11-01 08:41:02	emitido	712	63	45
399	86b9df07-1e2b-4dbe-9d03-9f54e4ca5361	50.00	2026-11-01 09:00:22	emitido	11	215	91
400	4e8c7186-76bd-4c79-947a-5504a8b59ecd	40.00	2026-11-01 09:00:30	emitido	7	215	91
401	8501a6d0-a0fa-4426-a6df-fe012578db08	43.20	2026-11-01 09:03:37	emitido	363	233	34
402	37faab97-9b57-409f-b95c-2df31cd9b524	36.00	2026-11-01 09:06:44	emitido	364	233	34
403	7a3021f9-3475-4841-9601-b6000952a7a2	28.80	2026-11-01 09:07:20	emitido	359	233	34
404	fb25a6e5-4b76-4433-950e-aff5793647c3	60.00	2026-11-01 11:24:33	usado	83	191	13
405	1f4b08aa-b1c2-49d9-b03e-9faa75096434	60.00	2026-11-01 11:26:09	usado	87	191	13
406	b113a2b7-b52d-4b61-afd9-2bb930d70596	40.00	2026-11-01 11:27:02	usado	71	191	13
407	75b2b2e6-0309-4422-a001-492670dca503	97.20	2026-11-01 14:21:41	emitido	1041	167	72
408	ba284db3-025b-424d-8142-b930dd709e6d	121.50	2026-11-01 14:21:59	emitido	1052	167	72
409	f6c0a9a7-8fa4-46b5-8178-103faa865d27	62.40	2026-11-02 04:31:24	emitido	287	171	19
410	e72ce000-3cec-4521-a844-ea6a7410288e	121.50	2026-11-02 04:48:50	emitido	1042	203	69
411	10f757d0-2b4e-49d8-b4d4-a3d070e0aa26	97.20	2026-11-02 04:49:20	emitido	1044	203	69
412	09c6fe35-50ed-41a1-9588-b583cba23325	75.00	2026-11-02 05:11:27	emitido	126	51	63
413	17cf5bd4-65fe-4de9-8cee-c32d2b544402	50.00	2026-11-02 05:12:31	emitido	124	51	63
414	8b86066f-7075-4e1a-98d0-3e1b77bf857d	40.00	2026-11-02 05:13:42	emitido	120	51	63
415	a6c4b1d2-7aba-47f1-a02f-7006ff05b832	48.00	2026-11-02 10:14:12	emitido	1021	44	41
416	41736382-7b0c-472e-9a44-874602e32c0c	94.00	2026-11-02 11:20:14	vencido	682	87	88
417	7e5ee470-3a7d-4868-86f9-c5543bea5ea4	141.00	2026-11-02 11:22:27	usado	684	87	88
418	a58753cf-f469-40be-99ed-f63d7b71dd46	74.00	2026-11-02 16:56:06	emitido	717	256	3
419	ed6cbc09-07b3-4a5d-b686-be233fb8b4d3	34.00	2026-11-02 17:49:49	emitido	223	142	42
420	d1aaaff9-ab73-4fed-a2fc-9f77e4c1e99f	85.20	2026-11-03 00:41:19	emitido	868	135	11
421	a79accf3-40da-4c64-bd83-4a29e4902645	36.00	2026-11-03 04:36:54	emitido	361	223	45
422	46430ee1-c3f1-4ddc-8a36-8bf7c78459e2	103.50	2026-11-03 04:58:52	emitido	99	164	49
423	4d9bed64-d998-4d34-a5cf-646f28eb73f1	121.50	2026-11-03 06:34:18	emitido	651	43	22
424	6b28257c-d38b-4124-9b9d-e0a3fbb0585b	64.80	2026-11-03 06:35:16	emitido	648	43	22
425	90288d5e-7d73-4bb9-894e-e143ff1b155c	68.40	2026-11-03 08:55:18	emitido	257	281	38
426	f9738f59-ba4c-464e-975e-c6f6856f78f9	57.00	2026-11-03 08:55:35	emitido	237	281	38
427	3383683b-b928-4300-95ea-0f03836ff374	81.00	2026-11-03 19:17:33	emitido	655	154	1
428	359e16f9-b37f-4465-b6fe-acf1ee550e66	67.50	2026-11-03 22:01:19	emitido	979	170	2
429	6d8c7db4-e009-485d-b6de-d59fecb43279	42.00	2026-11-03 23:35:11	cancelado	417	118	74
430	cb05cab3-90b4-45fb-b2e6-a0eb30aa0501	28.00	2026-11-03 23:36:47	cancelado	402	118	74
431	1c44fc8d-52e5-428a-bf02-d6b10e5fb03e	35.00	2026-11-03 23:37:26	cancelado	404	118	74
432	e8d9af2f-003f-473e-8991-98957953c1f8	45.00	2026-11-04 00:48:48	emitido	977	258	87
433	3d5bbd9b-5a15-4c42-b47f-9fb75a019b4b	97.20	2026-11-04 03:46:27	emitido	656	208	29
434	d6a5c966-08c0-4ad7-b8e0-053bea9bf308	121.50	2026-11-04 03:47:30	emitido	641	208	29
435	77a2ed89-d1d0-497b-88bc-edadf107b5ce	85.50	2026-11-04 04:58:22	cancelado	244	5	65
436	c35fd053-751c-4152-a5d0-dddc5f506929	42.00	2026-11-04 06:12:32	emitido	907	260	5
437	01a6735b-0a0e-4bb9-bec1-8f6798c45ad9	42.00	2026-11-04 06:13:43	emitido	899	260	5
438	a2efeddc-3a40-43cc-9038-7717f9fd40bc	33.60	2026-11-04 06:16:11	emitido	917	260	5
439	dcae42c1-33d0-48bc-8b02-b3ae2ea729eb	93.60	2026-11-04 06:25:16	emitido	292	232	58
440	06134a91-b999-4d54-8483-8a831ff1bfc5	47.20	2026-11-04 09:09:06	emitido	529	131	59
441	e4c508f1-0eb6-4d3c-8915-59cd30c13511	88.50	2026-11-04 09:10:05	emitido	530	131	59
442	ee047992-e669-4c27-8927-c6aced185aeb	88.50	2026-11-04 09:11:51	emitido	522	131	59
443	ef6adae6-0d5d-46d8-99f5-5fa01fe3ad56	32.40	2026-11-04 10:46:01	usado	176	214	4
444	9f3fc1ac-279d-4d5e-b5f6-db0492b7e243	27.00	2026-11-04 10:46:36	usado	155	214	4
445	9daf77db-ac0a-43d4-8691-045e2126a1a6	40.50	2026-11-04 10:46:59	usado	159	214	4
446	90aaac72-6e98-42f2-abc2-56a0563a6f77	98.40	2026-11-04 11:59:25	emitido	953	103	11
447	df7a2eb2-9375-4f70-bc13-dd376a17379e	88.50	2026-11-04 16:06:10	cancelado	533	56	13
448	7a8d29e1-aa89-4cd7-b362-a593b4cbf9e6	70.80	2026-11-04 16:06:17	cancelado	520	56	13
449	79f1c7ba-41cc-46cf-98d7-7b304e8e681e	47.20	2026-11-04 16:09:42	cancelado	516	56	13
450	fd9b5f5d-5762-466e-b1a9-21e177fe1520	80.40	2026-11-04 20:05:53	cancelado	45	113	16
451	71ded287-2462-4c03-a5b8-5f8234daf3fb	43.50	2026-11-04 21:28:21	emitido	312	300	100
452	20a78967-1e67-4436-a45c-b020138eee5c	29.00	2026-11-04 21:29:22	emitido	307	300	100
453	de20df40-cdab-4b30-80ab-7ce6c317294f	23.20	2026-11-04 21:32:28	emitido	306	300	100
454	719b0c5e-e162-400f-80b4-196fc2c17279	55.50	2026-11-04 21:42:04	usado	19	143	14
455	3ecbd531-1abe-4011-bb43-497a048b7a09	84.80	2026-11-05 01:23:56	emitido	622	26	5
456	a38cba19-4171-497d-a41a-971a59a8606b	72.80	2026-11-05 02:35:05	emitido	316	114	80
457	f8f5fb01-5bb9-427f-8af8-d28e50e39f04	109.20	2026-11-05 03:22:19	emitido	324	68	57
458	5be345ce-a2be-4dc7-bf0b-b222422ccd78	72.80	2026-11-05 03:22:49	emitido	330	68	57
459	2657e2bb-13ac-44fc-b0e7-be7cebabc696	109.20	2026-11-05 03:25:58	emitido	331	68	57
460	2b32ac04-f327-440f-b5aa-fbb0829005b6	55.50	2026-11-05 06:20:09	cancelado	18	136	24
461	b971aa4d-c190-4c13-a55c-12b55354d17b	62.40	2026-11-05 10:40:31	emitido	290	33	56
462	5ee4458b-cb3b-4fea-9f73-8bb89f3f7c75	123.60	2026-11-05 17:02:43	emitido	545	53	98
463	7e624861-5ad0-4708-b8a2-3995194d4651	111.00	2026-11-05 17:07:19	emitido	729	35	75
464	774b3565-372a-427a-9675-6cab7b521604	100.50	2026-11-05 17:57:14	emitido	39	86	11
465	b7767397-202b-46d6-aece-28dfd2aec692	100.50	2026-11-05 17:58:04	emitido	43	86	11
466	ddf0b027-477f-4962-9c21-f67eb4a4a64e	54.00	2026-11-05 17:58:31	emitido	988	261	78
467	528f015b-31b1-4ca3-b735-123f04be926e	43.20	2026-11-05 18:45:00	emitido	353	2	12
468	627c54ba-6d6c-484f-b7c3-60c6a9785d60	52.50	2026-11-05 19:43:38	emitido	400	20	41
469	98ff3801-a890-48b4-98f5-b18daf47cf6a	52.50	2026-11-05 19:44:32	emitido	406	20	41
470	e0916ee9-15f9-417c-a65e-86ae495b2f02	64.80	2026-11-05 23:42:29	emitido	1049	13	89
471	ab7bf5a7-c43b-46af-a89b-6de55c4cf539	97.20	2026-11-05 23:45:05	emitido	1048	13	89
472	cc17117e-c58c-42aa-9e8e-7d8dbc9faa93	82.80	2026-11-06 01:00:56	emitido	94	92	16
473	cc017c4a-9873-4a0d-8fde-e685cd03fb85	70.80	2026-11-06 05:03:01	emitido	521	217	80
474	4fb214c7-3aaa-4fb7-bc2a-285876ea3ea0	47.20	2026-11-06 05:04:36	emitido	515	217	80
475	ff941a24-4bb3-4b5b-873c-29e93dc24670	80.40	2026-11-06 05:15:28	emitido	56	34	63
476	65eca9bf-6315-4f01-abd4-b949b8761a94	55.20	2026-11-06 10:07:59	cancelado	95	22	13
477	aa951bed-2071-44b0-9c90-c909cce1cd80	46.80	2026-11-06 13:38:15	cancelado	941	177	9
478	cdf4671d-ff24-41e4-998f-d3c45ab60556	31.20	2026-11-06 13:38:39	cancelado	940	177	9
479	14448b17-ec4d-4661-afa7-4ee17d8b15c0	46.80	2026-11-06 13:41:44	cancelado	931	177	9
480	5fedcdf6-e5a5-47a7-8649-e30de18b9c61	121.50	2026-11-06 14:35:02	emitido	645	119	3
481	2fd7b794-4791-4de6-a309-ecdfa93d2446	97.20	2026-11-06 14:36:50	emitido	647	119	3
482	2fd06404-1463-4dd3-88b2-e478d281c5fb	98.40	2026-11-06 16:13:34	emitido	945	230	87
483	ff6986fe-a15e-40fe-8e6a-9b542d7f93db	100.50	2026-11-06 17:50:12	emitido	58	120	95
484	79647e3b-6680-480c-a757-01bcd014dd4d	53.60	2026-11-06 17:51:43	emitido	47	120	95
485	ce25a59f-a4a2-4e58-aa57-ff5c4b9b37f2	100.50	2026-11-06 17:52:07	emitido	57	120	95
486	42094614-c9e9-4a21-b527-467fa1ca96ce	106.00	2026-11-06 19:18:53	emitido	605	29	93
487	460e92b0-4f06-4cdd-9087-2db8a40f35fb	84.80	2026-11-06 19:20:42	emitido	614	29	93
488	9f578396-09ac-438c-8efd-746cbc76c897	72.80	2026-11-07 07:27:38	cancelado	333	121	51
489	1bae94fe-bcab-4e5e-9d0c-1ef37f53a48f	91.00	2026-11-07 07:28:17	cancelado	315	121	51
490	b80083e3-91ce-456d-a29b-56d5da95d792	111.60	2026-11-07 11:04:53	emitido	196	282	57
491	c31694e4-5525-45d5-943c-69e405dd0b43	139.50	2026-11-07 11:07:14	emitido	198	282	57
492	43d8744b-c284-4edc-a0d8-52f4babca0ea	111.60	2026-11-07 11:08:10	emitido	187	282	57
493	094c5b16-32dd-4d33-9adf-3d46bdd51efa	28.00	2026-11-07 11:24:50	emitido	410	11	97
494	910890a2-1959-41c3-9f67-c15662ba3dbd	35.00	2026-11-07 11:26:52	emitido	415	11	97
495	c88b56f8-0c65-4d09-ae50-06870b1d2264	52.50	2026-11-07 11:27:30	emitido	403	11	97
496	d5393f7d-d93e-4a65-897d-9c5a02ad5e5b	50.00	2026-11-07 14:56:16	emitido	135	189	25
497	c823ad37-0570-4f22-8360-d6444b1ba4d2	75.00	2026-11-07 14:57:15	emitido	108	189	25
498	f76ddb5c-0f33-4e3e-86e1-6111dab71dd1	159.00	2026-11-07 15:32:55	emitido	621	57	65
499	fee32cac-ad24-4a18-9ecc-d9e172b9b98a	48.00	2026-11-07 19:50:33	emitido	1032	195	57
500	b28a59ff-518f-49e5-bebc-694f943264ec	48.00	2026-11-07 19:52:24	emitido	1011	195	57
501	a8af0a76-4cbd-4860-ae64-6c358406e758	64.50	2026-11-29 13:11:26.351094	cancelado	572	301	5
502	3fc87831-b0c4-4256-879c-f58a73cd417e	34.40	2026-11-29 13:11:26.351094	cancelado	573	301	5
\.


--
-- Data for Name: usuario; Type: TABLE DATA; Schema: public; Owner: postgres
--

COPY public.usuario (idusuario, nombre, apellido, correo, telefono, usuario, clave, fecharegistro, estado) FROM stdin;
1	My	Clitherow	mclitherow0@vimeo.com	728-686-5873	mclitherow0	jO1#Zr\\_k	2026-10-09	activo
2	Tobias	Townshend	ttownshend1@google.com.br	246-817-3157	ttownshend1	aA3<.~UskK	2025-12-14	activo
3	Derron	Sergeaunt	dsergeaunt2@twitter.com	513-958-9480	dsergeaunt2	hI3~ALYY}DU	2026-09-25	activo
4	Marketa	Bernhardi	mbernhardi3@china.com.cn	942-349-7992	mbernhardi3	vC2~YHJiX&@pZ.Q"	2026-09-15	activo
5	Tadeas	McAlpine	tmcalpine4@whitehouse.gov	365-474-2322	tmcalpine4	rO2#qP_39swz	2025-12-08	activo
6	Druci	Forgan	dforgan5@adobe.com	317-124-7477	dforgan5	oR7_1RME0c&	2025-12-25	activo
7	Natty	Tremayne	ntremayne6@infoseek.co.jp	287-912-8917	ntremayne6	cG6.Sj4DZe>L	2026-08-30	activo
8	Craig	Elion	celion7@abc.net.au	898-690-9922	celion7	vI5_f)y#M}Y8	2026-02-28	activo
9	Helsa	Matuschek	hmatuschek8@ovh.net	501-466-1192	hmatuschek8	iS2\\uswD=kq	2026-09-22	activo
10	Nichols	Woodson	nwoodson9@upenn.edu	812-715-3875	nwoodson9	iF2>2/zI|\\{Ux`Hp	2026-10-29	activo
11	Amandy	Crippell	acrippella@issuu.com	169-354-8159	acrippella	uV5$gnYA	2026-08-11	activo
12	Ofilia	Bustin	obustinb@hubpages.com	250-185-6494	obustinb	nO5<W..}d3\\n	2026-01-16	activo
13	Ursula	Hatchard	uhatchardc@nytimes.com	882-864-8151	uhatchardc	dR8#2hzT5$4	2026-09-07	activo
14	Nehemiah	Muirhead	nmuirheadd@imdb.com	150-381-2527	nmuirheadd	sZ0>`=>wMhK,J	2026-08-16	activo
15	Eward	Lucian	eluciane@cyberchimps.com	953-539-7153	eluciane	kM6$+w9N0v=)'	2026-04-11	activo
16	Barnabe	Danne	bdannef@printfriendly.com	295-180-1727	bdannef	xY9|.{w\\tBoc!Ox	2025-11-22	activo
17	Fin	Coyett	fcoyettg@spiegel.de	427-740-3220	fcoyettg	oM3!cz=!Esd<`6%<	2026-03-09	activo
18	Dall	Somerscales	dsomerscalesh@icio.us	232-120-7723	dsomerscalesh	jX0)pBOZjP0	2026-07-27	activo
19	Daniel	Offell	doffelli@desdev.cn	797-804-0116	doffelli	nP9~=ZVDNO}id	2026-01-08	activo
20	Lenard	Sawle	lsawlej@admin.ch	938-106-8071	lsawlej	pI4*=YQ&#}~7(Y	2026-05-20	activo
21	Idette	Torrijos	itorrijosk@fda.gov	838-128-8029	itorrijosk	vG7"rQH3y3`h7v	2026-01-09	activo
22	Jeremy	Broomhead	jbroomheadl@last.fm	567-472-3642	jbroomheadl	tS5,Z6.3D1	2026-07-02	activo
23	Shannah	Favill	sfavillm@youtu.be	440-728-5409	sfavillm	zM7===Ma!62qp	2026-01-26	activo
24	Skelly	Hendrik	shendrikn@1688.com	499-869-1597	shendrikn	pM0(amn?\\(	2026-01-05	activo
25	Donni	Rollingson	drollingsono@vk.com	309-760-6481	drollingsono	cH2+>{v1S1ql$!	2026-02-11	activo
26	Donna	Haysham	dhayshamp@bizjournals.com	338-328-2608	dhayshamp	xP1#YhM&r\\*z	2026-06-08	activo
27	Muriel	Cullotey	mculloteyq@studiopress.com	830-139-8773	mculloteyq	gW4|bI)I	2026-01-06	activo
28	Vic	Rentoll	vrentollr@mysql.com	359-727-1909	vrentollr	hF5}5hhWSN	2026-05-17	activo
29	Brittany	Whitticks	bwhittickss@pen.io	386-211-9388	bwhittickss	tK5_w/n@"<	2026-06-21	activo
30	Jefferson	Setterington	jsetteringtont@google.cn	923-350-5960	jsetteringtont	bR3\\$|~llv5	2026-07-26	activo
31	Tristam	Reglar	treglaru@netvibes.com	677-489-8839	treglaru	iC4!kV2+)5	2026-01-30	activo
32	Bendicty	Courvert	bcourvertv@plala.or.jp	661-439-4059	bcourvertv	nG5}#Pa{O<!rw	2026-07-06	activo
33	Nehemiah	Howroyd	nhowroydw@independent.co.uk	203-756-3660	nhowroydw	dA5}%"G=	2026-04-27	activo
34	Nobie	Betts	nbettsx@ftc.gov	102-979-4759	nbettsx	fK7#wS{_3V	2025-11-09	activo
35	Eimile	Wiskar	ewiskary@bloomberg.com	652-874-6822	ewiskary	jX2`ZqcL	2026-01-11	activo
36	Tamma	Offord	toffordz@nyu.edu	256-474-9446	toffordz	kP7@#b18/iO,}2e	2026-01-30	activo
37	Mervin	Vause	mvause10@cbslocal.com	937-136-6872	mvause10	eT0\\`B(B7y|c$@\\B	2025-12-25	activo
38	Ekaterina	Satchel	esatchel11@fema.gov	486-773-1401	esatchel11	yF7#C2I,Cf	2026-02-22	activo
39	Romona	Crighton	rcrighton12@surveymonkey.com	790-508-3008	rcrighton12	iI1/IXf7F4#	2026-03-07	activo
40	Dee dee	Rosberg	drosberg13@auda.org.au	755-226-3630	drosberg13	iS4.A{jw{McAf69	2026-07-23	activo
41	Verge	McPhaden	vmcphaden14@artisteer.com	973-537-1341	vmcphaden14	mG3\\|A\\(W2Kwrhc3	2026-06-08	activo
42	Hans	Canfer	hcanfer15@dailymotion.com	459-802-8516	hcanfer15	dO3|A_rN	2025-11-10	activo
43	Salim	Drakard	sdrakard16@imageshack.us	831-294-3944	sdrakard16	jD9\\E.FJ	2025-11-17	activo
44	Gabbie	Cockett	gcockett17@imageshack.us	769-258-0075	gcockett17	qX4+O9txOj	2026-01-23	activo
45	Corrinne	Milton-White	cmiltonwhite18@taobao.com	176-346-1910	cmiltonwhite18	yK9<"bB<U	2026-06-30	activo
46	Cathi	Eunson	ceunson19@qq.com	252-601-9192	ceunson19	lT2+lA'`te	2025-11-19	activo
47	Forest	Headly	fheadly1a@sfgate.com	263-201-3326	fheadly1a	hA6))Y>ki`O+Mk9	2026-03-09	activo
48	Donnamarie	Markushkin	dmarkushkin1b@t.co	308-547-5096	dmarkushkin1b	aN6,/qwOzB?6zYUC	2026-09-24	activo
49	Michal	Ondrus	mondrus1c@symantec.com	776-692-0077	mondrus1c	eL4&.urT=F40#X	2026-05-07	activo
50	Rurik	Stalman	rstalman1d@businessweek.com	102-746-7751	rstalman1d	nF6)??E4	2026-06-28	activo
51	Kennedy	Brigden	kbrigden1e@yolasite.com	752-912-2746	kbrigden1e	bY4)p@HjA.5B\\P	2025-11-20	activo
52	Wright	Ream	wream1f@unc.edu	122-183-8209	wream1f	jT4&f}J!	2025-12-10	activo
53	Abbye	Renison	arenison1g@php.net	936-706-7576	arenison1g	iK7}Z*)xSe8V	2025-11-10	activo
54	Durand	Discombe	ddiscombe1h@de.vu	295-669-0482	ddiscombe1h	hD8~0`wKvR	2026-03-19	activo
55	Edyth	Elman	eelman1i@dailymotion.com	398-240-6764	eelman1i	aU8')H!33Qe	2026-01-18	activo
56	Joelie	Benedito	jbenedito1j@mozilla.org	217-118-5403	jbenedito1j	pT3=raF$Kodm1+	2026-10-19	activo
57	Vyky	Arenson	varenson1k@t-online.de	711-562-0632	varenson1k	oC7$)u|c{/d##?e	2026-04-22	activo
58	Godfrey	Simcox	gsimcox1l@si.edu	327-261-7172	gsimcox1l	dJ2&_(xt{%54#A	2026-07-07	activo
59	Addy	Vinnicombe	avinnicombe1m@wunderground.com	803-646-4589	avinnicombe1m	qB0#8O09vWJ_	2026-05-07	activo
60	Horatius	Pettet	hpettet1n@bravesites.com	549-816-6759	hpettet1n	vC3<+mab	2026-10-08	activo
61	Tad	Corrington	tcorrington1o@xing.com	927-257-4639	tcorrington1o	cL5}O<u/Z>Z,N)O9	2026-10-16	activo
62	Elga	Suett	esuett1p@icio.us	638-939-9018	esuett1p	pU0`pcr\\5>wbev6(	2026-01-27	activo
63	Sada	Gittens	sgittens1q@mail.ru	275-688-7669	sgittens1q	kW7?vQbBPVJwd	2026-02-17	activo
64	Kelsi	Lothean	klothean1r@jugem.jp	676-987-2039	klothean1r	mX2|IKqb*O"<q	2026-08-09	activo
65	Kyle	Scoggan	kscoggan1s@hugedomains.com	668-126-9792	kscoggan1s	wN0?O<}.1"	2026-07-20	activo
66	Cyb	Sievewright	csievewright1t@shinystat.com	814-409-8608	csievewright1t	fP6=rKcHNIkqG	2026-10-15	activo
67	Ab	Crippill	acrippill1u@apple.com	295-768-9495	acrippill1u	lI2(SRXW5S1	2026-09-11	activo
68	Louisa	Choak	lchoak1v@4shared.com	712-351-6265	lchoak1v	cX1<ABH@!pqO6G3	2026-03-03	activo
69	Jerrylee	Stollberger	jstollberger1w@si.edu	585-679-5044	jstollberger1w	qE4\\bYI6?UDR.Dd>	2026-01-24	activo
70	Ruttger	McNamara	rmcnamara1x@usda.gov	359-854-3334	rmcnamara1x	uP1$?(<V@j4	2026-07-10	activo
71	Stephine	Bunce	sbunce1y@sciencedirect.com	190-852-6322	sbunce1y	xP6{#mN'	2026-01-01	activo
72	Janela	Edinboro	jedinboro1z@rediff.com	138-649-1037	jedinboro1z	sK2%7G&O@wb%Tsz	2026-08-31	activo
73	Adelheid	Hawke	ahawke20@google.ca	990-791-8333	ahawke20	vB0,XcywC(4rM7	2025-12-10	activo
74	Reina	Merigot	rmerigot21@nymag.com	622-801-7509	rmerigot21	aX2.MnaC.YaI{Ss	2026-03-16	activo
75	Tedman	Schober	tschober22@vinaora.com	619-589-4168	tschober22	oD4@LW'f_	2026-02-25	activo
76	Keelby	Schroter	kschroter23@blogger.com	346-995-8273	kschroter23	hC0.41/1sl	2026-02-23	activo
77	Terra	Dallmann	tdallmann24@people.com.cn	695-828-0809	tdallmann24	gP5.q$WtWtxS	2025-11-10	activo
78	Nobie	Purchon	npurchon25@senate.gov	801-690-6777	npurchon25	aC4({+5k_QiB	2025-12-20	activo
79	Artus	Droogan	adroogan26@yellowbook.com	429-440-8040	adroogan26	fO8>Y@Sz	2026-06-05	activo
80	Garreth	Welden	gwelden27@1688.com	408-916-3421	gwelden27	kF1*~U6{k}w{xts	2026-10-14	activo
81	Hugibert	Pitkeathley	hpitkeathley28@addtoany.com	844-268-4575	hpitkeathley28	bA2**gKL)cq,wa,A	2025-12-24	activo
82	Emory	McAree	emcaree29@liveinternet.ru	949-435-7871	emcaree29	mE3%TWxkw|H`UQS	2025-12-19	activo
83	Richmound	Larose	rlarose2a@businesswire.com	875-865-5358	rlarose2a	uS4|"i8tBi	2026-05-17	activo
84	Nicolle	Klaiser	nklaiser2b@cornell.edu	795-544-2298	nklaiser2b	wK4)HN4\\?U!vym\\?	2026-06-15	activo
85	Loutitia	Langfield	llangfield2c@smugmug.com	408-254-0241	llangfield2c	oC4~xb*hAU	2026-01-23	activo
86	Tracey	Vooght	tvooght2d@goodreads.com	773-238-2008	tvooght2d	wR9&Mm\\3S	2026-07-03	activo
87	Anestassia	Kohter	akohter2e@is.gd	959-125-7432	akohter2e	oM7|{`+6{MB	2025-12-20	activo
88	Conant	Macourek	cmacourek2f@yahoo.co.jp	815-120-6816	cmacourek2f	gD1?%2rUxivF@cI	2026-07-14	activo
89	Haley	Van der Velde	hvandervelde2g@biglobe.ne.jp	181-950-7241	hvandervelde2g	cL9|U\\dIJk~W32<	2026-06-09	activo
90	Lurlene	Hellwig	lhellwig2h@narod.ru	943-361-1162	lhellwig2h	lV1%D~\\xtUed4	2026-05-19	activo
91	Giles	Concannon	gconcannon2i@gizmodo.com	941-403-0354	gconcannon2i	tG6`x$|5}	2026-08-30	activo
92	Barbi	Narramor	bnarramor2j@paginegialle.it	144-441-0155	bnarramor2j	qG9=r11(4\\9	2026-08-13	activo
93	Daria	Egarr	degarr2k@mac.com	804-971-1660	degarr2k	hM5_1g=7}D*iZM	2025-12-22	activo
94	Kayla	Duigenan	kduigenan2l@ovh.net	460-799-2999	kduigenan2l	qK1}wBc#K.pM<h)	2026-10-01	activo
95	Merill	Figliovanni	mfigliovanni2m@desdev.cn	451-626-7833	mfigliovanni2m	uP7.q+iEB7	2026-08-30	activo
96	Casar	Dugget	cdugget2n@hugedomains.com	620-401-7992	cdugget2n	sR1_Ojm3D	2026-01-21	activo
97	Tades	Murphy	tmurphy2o@dot.gov	839-481-6175	tmurphy2o	gF7%tx}(	2026-07-09	activo
98	Stanislaus	Fesby	sfesby2p@canalblog.com	880-402-3332	sfesby2p	sY6's2H9'`O%lN7	2026-04-18	activo
99	Ediva	Valentine	evalentine2q@reference.com	614-964-4263	evalentine2q	uZ6!(K9XZw|Y~GN	2026-09-17	activo
100	Andrej	Barts	abarts2r@blogger.com	910-840-7094	abarts2r	hI1)v`g"fh!*TKY	2026-07-12	activo
\.


--
-- Name: asiento_idasiento_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.asiento_idasiento_seq', 100, true);


--
-- Name: auditoria_operaciones_idauditoria_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.auditoria_operaciones_idauditoria_seq', 6, true);


--
-- Name: auditoria_venta_tique_idauditoria_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.auditoria_venta_tique_idauditoria_seq', 2, true);


--
-- Name: categoria_idcategoria_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.categoria_idcategoria_seq', 5, true);


--
-- Name: evento_idevento_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.evento_idevento_seq', 20, true);


--
-- Name: funcion_idfuncion_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.funcion_idfuncion_seq', 50, true);


--
-- Name: pago_idpago_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.pago_idpago_seq', 301, true);


--
-- Name: recinto_idrecinto_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.recinto_idrecinto_seq', 5, true);


--
-- Name: tarifa_idtarifa_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.tarifa_idtarifa_seq', 1070, true);


--
-- Name: tique_idtique_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.tique_idtique_seq', 502, true);


--
-- Name: usuario_idusuario_seq; Type: SEQUENCE SET; Schema: public; Owner: postgres
--

SELECT pg_catalog.setval('public.usuario_idusuario_seq', 100, true);


--
-- Name: asiento pk_asiento; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.asiento
    ADD CONSTRAINT pk_asiento PRIMARY KEY (idasiento);


--
-- Name: auditoria_operaciones pk_auditoria_operaciones; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria_operaciones
    ADD CONSTRAINT pk_auditoria_operaciones PRIMARY KEY (idauditoria);


--
-- Name: auditoria_venta_tique pk_auditoria_venta_tique; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria_venta_tique
    ADD CONSTRAINT pk_auditoria_venta_tique PRIMARY KEY (idauditoria);


--
-- Name: categoria pk_categoria; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.categoria
    ADD CONSTRAINT pk_categoria PRIMARY KEY (idcategoria);


--
-- Name: evento pk_evento; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.evento
    ADD CONSTRAINT pk_evento PRIMARY KEY (idevento);


--
-- Name: funcion pk_funcion; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.funcion
    ADD CONSTRAINT pk_funcion PRIMARY KEY (idfuncion);


--
-- Name: pago pk_pago; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago
    ADD CONSTRAINT pk_pago PRIMARY KEY (idpago);


--
-- Name: recinto pk_recinto; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.recinto
    ADD CONSTRAINT pk_recinto PRIMARY KEY (idrecinto);


--
-- Name: tarifa pk_tarifa; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tarifa
    ADD CONSTRAINT pk_tarifa PRIMARY KEY (idtarifa);


--
-- Name: tique pk_tique; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tique
    ADD CONSTRAINT pk_tique PRIMARY KEY (idtique);


--
-- Name: usuario pk_usuario; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.usuario
    ADD CONSTRAINT pk_usuario PRIMARY KEY (idusuario);


--
-- Name: asiento uq_asiento_ubicacion; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.asiento
    ADD CONSTRAINT uq_asiento_ubicacion UNIQUE (idrecinto, fila, numero);


--
-- Name: funcion uq_funcion_horario; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.funcion
    ADD CONSTRAINT uq_funcion_horario UNIQUE (idrecinto, fecha, hora);


--
-- Name: tarifa uq_tarifa_funcion_asiento; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tarifa
    ADD CONSTRAINT uq_tarifa_funcion_asiento UNIQUE (idfuncion, idasiento);


--
-- Name: tique uq_tique_codigo; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tique
    ADD CONSTRAINT uq_tique_codigo UNIQUE (codigo);


--
-- Name: usuario uq_usuario_correo; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.usuario
    ADD CONSTRAINT uq_usuario_correo UNIQUE (correo);


--
-- Name: usuario uq_usuario_usuario; Type: CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.usuario
    ADD CONSTRAINT uq_usuario_usuario UNIQUE (usuario);


--
-- Name: pago trg_auditar_pago; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditar_pago AFTER INSERT OR DELETE OR UPDATE ON public.pago FOR EACH ROW EXECUTE FUNCTION public.tf_auditar_operacion();


--
-- Name: tique trg_auditar_tique; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditar_tique AFTER INSERT OR DELETE OR UPDATE ON public.tique FOR EACH ROW EXECUTE FUNCTION public.tf_auditar_operacion();


--
-- Name: tique trg_auditar_venta_tique; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_auditar_venta_tique AFTER INSERT ON public.tique FOR EACH ROW EXECUTE FUNCTION public.trg_fn_auditar_venta_tique();


--
-- Name: tique trg_validar_funcion_vigente; Type: TRIGGER; Schema: public; Owner: postgres
--

CREATE TRIGGER trg_validar_funcion_vigente BEFORE INSERT ON public.tique FOR EACH ROW EXECUTE FUNCTION public.trg_fn_validar_funcion_vigente();


--
-- Name: asiento fk_asiento_recinto; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.asiento
    ADD CONSTRAINT fk_asiento_recinto FOREIGN KEY (idrecinto) REFERENCES public.recinto(idrecinto) ON UPDATE CASCADE ON DELETE CASCADE;


--
-- Name: auditoria_venta_tique fk_auditoria_tique; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria_venta_tique
    ADD CONSTRAINT fk_auditoria_tique FOREIGN KEY (idtique) REFERENCES public.tique(idtique) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: auditoria_venta_tique fk_auditoria_usuario; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.auditoria_venta_tique
    ADD CONSTRAINT fk_auditoria_usuario FOREIGN KEY (idusuario) REFERENCES public.usuario(idusuario) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: evento fk_evento_categoria; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.evento
    ADD CONSTRAINT fk_evento_categoria FOREIGN KEY (idcategoria) REFERENCES public.categoria(idcategoria) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: funcion fk_funcion_evento; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.funcion
    ADD CONSTRAINT fk_funcion_evento FOREIGN KEY (idevento) REFERENCES public.evento(idevento) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: funcion fk_funcion_recinto; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.funcion
    ADD CONSTRAINT fk_funcion_recinto FOREIGN KEY (idrecinto) REFERENCES public.recinto(idrecinto) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: pago fk_pago_usuario; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.pago
    ADD CONSTRAINT fk_pago_usuario FOREIGN KEY (idusuario) REFERENCES public.usuario(idusuario) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: tarifa fk_tarifa_asiento; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tarifa
    ADD CONSTRAINT fk_tarifa_asiento FOREIGN KEY (idasiento) REFERENCES public.asiento(idasiento) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: tarifa fk_tarifa_funcion; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tarifa
    ADD CONSTRAINT fk_tarifa_funcion FOREIGN KEY (idfuncion) REFERENCES public.funcion(idfuncion) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: tique fk_tique_pago; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tique
    ADD CONSTRAINT fk_tique_pago FOREIGN KEY (idpago) REFERENCES public.pago(idpago) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: tique fk_tique_tarifa; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tique
    ADD CONSTRAINT fk_tique_tarifa FOREIGN KEY (idprecio) REFERENCES public.tarifa(idtarifa) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: tique fk_tique_usuario; Type: FK CONSTRAINT; Schema: public; Owner: postgres
--

ALTER TABLE ONLY public.tique
    ADD CONSTRAINT fk_tique_usuario FOREIGN KEY (idusuario) REFERENCES public.usuario(idusuario) ON UPDATE CASCADE ON DELETE RESTRICT;


--
-- Name: SCHEMA public; Type: ACL; Schema: -; Owner: pg_database_owner
--

GRANT USAGE ON SCHEMA public TO rol_administrador;
GRANT USAGE ON SCHEMA public TO rol_operador_ventas;
GRANT USAGE ON SCHEMA public TO rol_analista;


--
-- Name: PROCEDURE sp_cancelar_compra(IN p_idpago bigint); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON PROCEDURE public.sp_cancelar_compra(IN p_idpago bigint) FROM PUBLIC;
GRANT ALL ON PROCEDURE public.sp_cancelar_compra(IN p_idpago bigint) TO rol_administrador;
GRANT ALL ON PROCEDURE public.sp_cancelar_compra(IN p_idpago bigint) TO rol_operador_ventas;


--
-- Name: PROCEDURE sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying); Type: ACL; Schema: public; Owner: postgres
--

REVOKE ALL ON PROCEDURE public.sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying) FROM PUBLIC;
GRANT ALL ON PROCEDURE public.sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying) TO rol_administrador;
GRANT ALL ON PROCEDURE public.sp_registrar_compra(IN p_idusuario bigint, IN p_idfuncion bigint, IN p_asientos bigint[], IN p_metodopago character varying) TO rol_operador_ventas;


--
-- Name: TABLE asiento; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.asiento TO rol_administrador;
GRANT SELECT ON TABLE public.asiento TO rol_operador_ventas;
GRANT SELECT ON TABLE public.asiento TO rol_analista;


--
-- Name: TABLE auditoria_operaciones; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.auditoria_operaciones TO rol_administrador;


--
-- Name: TABLE auditoria_venta_tique; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.auditoria_venta_tique TO rol_administrador;
GRANT INSERT ON TABLE public.auditoria_venta_tique TO rol_operador_ventas;


--
-- Name: TABLE categoria; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.categoria TO rol_administrador;
GRANT SELECT ON TABLE public.categoria TO rol_operador_ventas;
GRANT SELECT ON TABLE public.categoria TO rol_analista;


--
-- Name: TABLE evento; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.evento TO rol_administrador;
GRANT SELECT ON TABLE public.evento TO rol_operador_ventas;
GRANT SELECT ON TABLE public.evento TO rol_analista;


--
-- Name: TABLE funcion; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.funcion TO rol_administrador;
GRANT SELECT ON TABLE public.funcion TO rol_operador_ventas;
GRANT SELECT ON TABLE public.funcion TO rol_analista;


--
-- Name: TABLE pago; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.pago TO rol_administrador;
GRANT SELECT,INSERT,UPDATE ON TABLE public.pago TO rol_operador_ventas;
GRANT SELECT ON TABLE public.pago TO rol_analista;


--
-- Name: TABLE recinto; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.recinto TO rol_administrador;
GRANT SELECT ON TABLE public.recinto TO rol_operador_ventas;
GRANT SELECT ON TABLE public.recinto TO rol_analista;


--
-- Name: TABLE tarifa; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.tarifa TO rol_administrador;
GRANT SELECT,UPDATE ON TABLE public.tarifa TO rol_operador_ventas;
GRANT SELECT ON TABLE public.tarifa TO rol_analista;


--
-- Name: TABLE tique; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.tique TO rol_administrador;
GRANT SELECT,INSERT,UPDATE ON TABLE public.tique TO rol_operador_ventas;
GRANT SELECT ON TABLE public.tique TO rol_analista;


--
-- Name: TABLE usuario; Type: ACL; Schema: public; Owner: postgres
--

GRANT ALL ON TABLE public.usuario TO rol_administrador;


--
-- Name: COLUMN usuario.idusuario; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(idusuario) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(idusuario) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.nombre; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(nombre) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(nombre) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.apellido; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(apellido) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(apellido) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.correo; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(correo) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(correo) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.telefono; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(telefono) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(telefono) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.usuario; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(usuario) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(usuario) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.fecharegistro; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(fecharegistro) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(fecharegistro) ON TABLE public.usuario TO rol_analista;


--
-- Name: COLUMN usuario.estado; Type: ACL; Schema: public; Owner: postgres
--

GRANT SELECT(estado) ON TABLE public.usuario TO rol_operador_ventas;
GRANT SELECT(estado) ON TABLE public.usuario TO rol_analista;


--
-- PostgreSQL database dump complete
--

\unrestrict gHt7UKd3XgDm4Df5KU2D33Sl1q6xBdglANx8v5KJtHh5pZ311rvFaNkQFOrozbR

