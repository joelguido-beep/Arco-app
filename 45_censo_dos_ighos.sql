-- 45 · Censo: «Soy parte de dos IGHO» (asiste a uno, sirve en otro).
-- igho_id = el IGHO al que asiste; igho_sirve_id = el otro, donde sirve. Solo dato: no da acceso.
-- Consejo sin IGHO: el formulario ya viene en «Cobertura». Aplicar después de 44.
alter table personas add column if not exists igho_sirve_id uuid references igho(id) on delete set null;
alter table personas add column if not exists igho_sirve_rol text;
alter table personas drop constraint if exists personas_igho_sirve_rol_check;
alter table personas add constraint personas_igho_sirve_rol_check check (igho_sirve_rol in ('lider', 'apoyo'));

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
    'igho_id', case when x.igho_id is null and (x.igho_rol = 'cobertura' or (x.igho_rol is null and exists (
        select 1 from perfiles pf join usuarios_roles ur on ur.user_id = pf.user_id where pf.persona_id = x.id and ur.rol = 'anciano'))) then 'cobertura' else x.igho_id::text end,
    'igho_rol', nullif(x.igho_rol, 'cobertura'),
    'igho_sirve_id', coalesce(x.igho_sirve_id, (select g.id from igho g where g.lider_persona_id = x.id and g.activo and x.igho_id is not null and g.id <> x.igho_id order by g.nombre limit 1)),
    'igho_sirve_rol', coalesce(x.igho_sirve_rol, case when x.igho_sirve_id is null and exists (select 1 from igho g where g.lider_persona_id = x.id and g.activo and x.igho_id is not null and g.id <> x.igho_id) then 'lider' end),
    'ministerios', (select jsonb_agg(jsonb_build_object('id', pm.ministerio_id, 'rol', pm.rol, 'detalle', pm.detalle) order by pm.ministerio_id)
                      from persona_ministerios pm join ministerios mi on mi.id = pm.ministerio_id
                     where pm.persona_id = x.id and mi.codigo <> 'apoyo_igho')))
  from personas x where x.id = p;
$function$
;

CREATE OR REPLACE FUNCTION public.censo_datos()
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare r jsonb;
begin
  if not public.es_anciano_o_admin() then raise exception 'Sin permiso'; end if;

  select jsonb_build_object(
    'personas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'nombres', p.nombres, 'apellidos', p.apellidos, 'sexo', p.sexo,
        'fecha_nacimiento', p.fecha_nacimiento, 'anio', p.anio_nacimiento_aprox,
        'estado_civil', p.estado_civil, 'bautizado', p.bautizado, 'fecha_bautismo', p.fecha_bautismo,
        'telefono', p.telefono, 'email', p.email, 'igho_id', p.igho_id, 'igho_rol', p.igho_rol, 'igho_sirve_id', p.igho_sirve_id, 'igho_sirve_rol', p.igho_sirve_rol,
        'iglesia_domingo', p.iglesia_domingo,
        'cursos', coalesce((select jsonb_agg(c.codigo order by c.orden) from persona_cursos pc join cursos c on c.id = pc.curso_id where pc.persona_id = p.id), '[]'::jsonb),
        'ministerios', coalesce((select jsonb_agg(distinct jsonb_build_object('m', z.codigo, 'rol', z.rol)) from (
                                   select m.codigo, ur.rol::text as rol
                                     from perfiles pf join usuarios_roles ur on ur.user_id = pf.user_id join ministerios m on m.id = ur.ministerio_id
                                    where pf.persona_id = p.id
                                   union
                                   select m.codigo, case pm.rol when 'lider' then 'lider_ministerio' else 'servidor' end
                                     from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id
                                    where pm.persona_id = p.id and pm.rol is not null) z), '[]'::jsonb),
        'tiempo', (select ce.tiempo_en_arco from censos ce where ce.persona_id = p.id order by ce.anio desc limit 1),
        'tiene_cuenta', exists (select 1 from perfiles pf where pf.persona_id = p.id)
      ) order by p.nombres, p.apellidos)
      from personas p where coalesce(p.activo, true)), '[]'::jsonb),
    'igho', coalesce((
      select jsonb_agg(jsonb_build_object('id', g.id, 'nombre', g.nombre, 'lider_id', g.lider_persona_id,
        'lider', (select trim(x.nombres || ' ' || coalesce(x.apellidos, '')) from personas x where x.id = g.lider_persona_id)) order by g.nombre)
      from igho g where coalesce(g.activo, true)), '[]'::jsonb),
    'ministerios', coalesce((
      select jsonb_agg(jsonb_build_object('codigo', m.codigo, 'nombre', m.nombre,
        'lideres', coalesce((select jsonb_agg(distinct public.nombre_usuario(ur.user_id)) from usuarios_roles ur
                              where ur.ministerio_id = m.id and ur.rol = 'lider_ministerio'), '[]'::jsonb)) order by m.nombre)
      from ministerios m), '[]'::jsonb),
    'cobertura', coalesce((
      select jsonb_agg(jsonb_build_object('user_id', c.user_id, 'nombre', public.nombre_usuario(c.user_id),
        'igho_id', c.igho_id, 'ministerio', m.codigo))
      from cobertura_consejo c left join ministerios m on m.id = c.ministerio_id), '[]'::jsonb),
    'cursos', coalesce((select jsonb_agg(jsonb_build_object('codigo', codigo, 'nombre', nombre) order by orden) from cursos), '[]'::jsonb)
  ) into r;
  return r;
end $function$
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
  -- Está en dos IGHO: asiste a uno (igho_id) y sirve en otro
  if m ? 'dos_ighos' then
    update personas p set igho_sirve_id = g.id, igho_sirve_rol = case when g.id is null then null when m ->> 'igho_sirve_rol' = 'lider' then 'lider' else 'apoyo' end
      from (select (select i.id from igho i where m ->> 'dos_ighos' = 'true' and not sin_igho and i.id::text = m ->> 'igho_sirve_id') as id) g
     where p.id = v and (g.id is null or g.id is distinct from p.igho_id);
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
