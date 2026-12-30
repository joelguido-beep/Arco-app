-- 44 · Censo: «Cobertura · visito varios IGHO» (igho_id vacío + igho_rol 'cobertura').
-- Solo dato: no da acceso. Aplicar después de 42 y 43.
alter table personas drop constraint if exists personas_igho_rol_check;
alter table personas add constraint personas_igho_rol_check check (igho_rol in ('lider', 'apoyo', 'anfitrion', 'asistente', 'cobertura'));

CREATE OR REPLACE FUNCTION public.censo_avance()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare c record; r jsonb;
begin
  if not public.es_anciano_o_admin() then raise exception 'Sin permiso'; end if;
  select id, anio, abierta into c from censo_campanas order by id desc limit 1;
  if not found then return null; end if;

  with gente as (
    select x.m ->> 'persona_id' as pid,
           coalesce(nullif(case when coalesce(x.m ->> 'igho_id', '') <> '' then x.m ->> 'igho_id'
                when x.m ->> 'vive_conmigo' = 'true' then nullif(cr.datos -> 'yo' ->> 'igho_id', 'cobertura') end, ''), 'ninguno') as k, cr.estado
      from censo_respuestas cr
      cross join lateral (select cr.datos -> 'yo' as m union all select jsonb_array_elements(coalesce(cr.datos -> 'familia', '[]'))) x
     where cr.campana_id = c.id and cr.estado <> 'descartada'
  ), ya as (
    select distinct pid from gente where pid is not null
  ), pers as (
    select coalesce(p.igho_id::text, case when p.igho_rol = 'cobertura' then 'cobertura' else 'ninguno' end) as k,
           btrim(p.nombres || ' ' || coalesce(p.apellidos, '')) as nombre, p.telefono, (ya.pid is not null) as listo
      from personas p left join ya on ya.pid = p.id::text where p.activo
  ), grupos as (
    select g.id, g.id::text as k, g.nombre, g.lider_persona_id, 0 as orden from igho g where g.activo
    union all select null, 'cobertura', 'Coberturas', null, 1
    union all select null, 'ninguno', 'Sin IGHO', null, 2
  )
  select jsonb_build_object('anio', c.anio, 'abierta', c.abierta,
    'grupos', jsonb_agg(jsonb_build_object(
      'id', g.id, 'k', g.k, 'nombre', g.nombre,
      'lider', (select btrim(x.nombres || ' ' || coalesce(x.apellidos, '')) from personas x where x.id = g.lider_persona_id),
      'cobertura', coalesce((select jsonb_agg(distinct public.nombre_usuario(cc.user_id)) from cobertura_consejo cc where cc.igho_id = g.id), '[]'),
      'mio', exists (select 1 from cobertura_consejo cc where cc.igho_id = g.id and cc.user_id = auth.uid()),
      'total', (select count(*) from pers where pers.k = g.k),
      'listos', (select count(*) from pers where pers.k = g.k and listo),
      'nuevos', (select count(*) from gente where pid is null and estado = 'pendiente' and gente.k = g.k),
      'faltan', coalesce((select jsonb_agg(jsonb_build_object('nombre', nombre, 'telefono', telefono) order by nombre)
                            from pers where pers.k = g.k and not listo), '[]')
    ) order by g.orden, g.nombre)) into r
  from grupos g;
  return r;
end $function$
;

CREATE OR REPLACE FUNCTION public.censo_datos_persona(p uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
  select jsonb_strip_nulls(jsonb_build_object(
    'persona_id', x.id, 'nombres', x.nombres, 'apellidos', x.apellidos, 'telefono', x.telefono,
    'fecha_nacimiento', x.fecha_nacimiento, 'sexo', x.sexo, 'estado_civil', x.estado_civil,
    'bautizado', case when x.bautizado then 'si' when x.bautizado = false then 'no' end,
    'iglesia_domingo', x.iglesia_domingo, 'iglesia_domingo_otra', x.iglesia_domingo_otra,
    'igho_id', case when x.igho_id is null and x.igho_rol = 'cobertura' then 'cobertura' else x.igho_id::text end,
    'igho_rol', nullif(x.igho_rol, 'cobertura'),
    'ministerios', (select jsonb_agg(jsonb_build_object('id', pm.ministerio_id, 'rol', pm.rol, 'detalle', pm.detalle) order by pm.ministerio_id)
                      from persona_ministerios pm join ministerios mi on mi.id = pm.ministerio_id
                     where pm.persona_id = x.id and mi.codigo <> 'apoyo_igho')))
  from personas x where x.id = p;
$function$
;

CREATE OR REPLACE FUNCTION public.censo_guardar_persona(m jsonb, p_igho uuid)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v uuid := case when coalesce(m ->> 'persona_id', '') ~ '^[0-9a-f-]{36}$' then (m ->> 'persona_id')::uuid end;
  tel text := nullif(regexp_replace(coalesce(m ->> 'telefono', ''), '\D', '', 'g'), '');
  fn date := nullif(m ->> 'fecha_nacimiento', '')::date;
  bau boolean := case m ->> 'bautizado' when 'si' then true when 'no' then false end;
  -- «Ninguno» y «Cobertura» no van en un IGHO
  sin_igho boolean := coalesce(m ->> 'igho_id', '') in ('ninguno', 'cobertura');
  cob text := case when m ->> 'igho_id' = 'cobertura' then 'cobertura' end;
  ig uuid := case when coalesce(m ->> 'igho_id', '') ~ '^[0-9a-f-]{36}$' then (m ->> 'igho_id')::uuid else p_igho end;
  ir text := case when m ->> 'igho_rol' in ('lider', 'apoyo', 'anfitrion', 'asistente') then m ->> 'igho_rol' end;
  dom iglesia_domingo_t := case when m ->> 'iglesia_domingo' in ('rios', 'sur', 'lagos', 'center', 'ninguna', 'otra') then (m ->> 'iglesia_domingo')::iglesia_domingo_t end;
  dom_otra text := case when m ->> 'iglesia_domingo' = 'otra' then nullif(left(btrim(m ->> 'iglesia_domingo_otra'), 80), '') end;
begin
  if tel is not null and left(tel, 3) = '593' and length(tel) = 12 then tel := '0' || substr(tel, 4); end if;
  if v is not null and exists (select 1 from personas where id = v) then
    update personas set
      nombres = coalesce(nullif(btrim(m ->> 'nombres'), ''), nombres),
      apellidos = coalesce(nullif(btrim(m ->> 'apellidos'), ''), apellidos),
      telefono = coalesce(tel, telefono),
      fecha_nacimiento = coalesce(fn, fecha_nacimiento),
      anio_nacimiento_aprox = coalesce(extract(year from fn)::smallint, anio_nacimiento_aprox),
      sexo = coalesce(nullif(m ->> 'sexo', '')::sexo_t, sexo),
      estado_civil = coalesce(nullif(m ->> 'estado_civil', '')::estado_civil_t, estado_civil),
      bautizado = coalesce(bau, bautizado),
      iglesia_domingo = coalesce(dom, iglesia_domingo),
      iglesia_domingo_otra = case when dom is null then iglesia_domingo_otra else dom_otra end,
      igho_id = case when sin_igho then null else coalesce(ig, igho_id) end,
      igho_rol = case when sin_igho then cob
                      when coalesce(ig, igho_id) is null then igho_rol
                      else coalesce(ir, nullif(igho_rol, 'cobertura')) end,
      actualizado_en = now()
    where id = v;
  else
    insert into personas (nombres, apellidos, telefono, fecha_nacimiento, anio_nacimiento_aprox, sexo, estado_civil, bautizado, iglesia_domingo, iglesia_domingo_otra, igho_id, igho_rol)
    values (btrim(m ->> 'nombres'), nullif(btrim(m ->> 'apellidos'), ''), tel, fn, extract(year from fn)::smallint,
            nullif(m ->> 'sexo', '')::sexo_t, nullif(m ->> 'estado_civil', '')::estado_civil_t, bau, dom, dom_otra,
            case when sin_igho then null else ig end,
            case when sin_igho then cob when ig is null then null else ir end)
    returning id into v;
  end if;
  -- Clases de Formación Cristiana que ya tomó
  insert into persona_cursos (persona_id, curso_id)
    select v, c::smallint from jsonb_array_elements_text(coalesce(m -> 'cursos', '[]')) c
    where c ~ '^\d+$' and exists (select 1 from cursos where id = c::smallint)
  on conflict do nothing;
  -- Ministerios donde sirve, con su rol
  insert into persona_ministerios (persona_id, ministerio_id, rol, detalle)
    select distinct on (mi.id) v, mi.id, case when s ->> 'rol' = 'lider' then 'lider' else 'servidor' end, nullif(left(btrim(s ->> 'detalle'), 80), '')
    from jsonb_array_elements(coalesce(m -> 'ministerios', '[]')) s join ministerios mi on mi.id::text = s ->> 'id'
    where mi.codigo <> 'apoyo_igho'
  on conflict (persona_id, ministerio_id) do update set rol = excluded.rol, detalle = excluded.detalle;
  -- Los que ya tenía y desmarcó
  delete from persona_ministerios pm
    where pm.persona_id = v and pm.ministerio_id::text in (select jsonb_array_elements_text(coalesce(m -> 'ministerios_quita', '[]')))
      and pm.ministerio_id::text not in (select s ->> 'id' from jsonb_array_elements(coalesce(m -> 'ministerios', '[]')) s where s ->> 'id' is not null);
  return v;
end $function$
;
