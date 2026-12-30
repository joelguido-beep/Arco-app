-- 43 · Censo: a qué iglesia asiste el domingo (personas.iglesia_domingo / iglesia_domingo_otra).
-- Aplicar después de 41.

create or replace function public.censo_datos_persona(p uuid) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_strip_nulls(jsonb_build_object(
    'persona_id', x.id, 'nombres', x.nombres, 'apellidos', x.apellidos, 'telefono', x.telefono,
    'fecha_nacimiento', x.fecha_nacimiento, 'sexo', x.sexo, 'estado_civil', x.estado_civil,
    'bautizado', case when x.bautizado then 'si' when x.bautizado = false then 'no' end,
    'iglesia_domingo', x.iglesia_domingo, 'iglesia_domingo_otra', x.iglesia_domingo_otra,
    'igho_id', x.igho_id, 'igho_rol', x.igho_rol,
    'ministerios', (select jsonb_agg(jsonb_build_object('id', pm.ministerio_id, 'rol', pm.rol, 'detalle', pm.detalle) order by pm.ministerio_id)
                      from persona_ministerios pm join ministerios mi on mi.id = pm.ministerio_id
                     where pm.persona_id = x.id and mi.codigo <> 'apoyo_igho')))
  from personas x where x.id = p;
$$;

create or replace function public.censo_guardar_persona(m jsonb, p_igho uuid) returns uuid
language plpgsql security definer set search_path = public as $$
declare
  v uuid := case when coalesce(m ->> 'persona_id', '') ~ '^[0-9a-f-]{36}$' then (m ->> 'persona_id')::uuid end;
  tel text := nullif(regexp_replace(coalesce(m ->> 'telefono', ''), '\D', '', 'g'), '');
  fn date := nullif(m ->> 'fecha_nacimiento', '')::date;
  bau boolean := case m ->> 'bautizado' when 'si' then true when 'no' then false end;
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
      igho_id = case when m ->> 'igho_id' = 'ninguno' then null else coalesce(ig, igho_id) end,
      igho_rol = case when m ->> 'igho_id' = 'ninguno' then null else coalesce(ir, igho_rol) end,
      actualizado_en = now()
    where id = v;
  else
    insert into personas (nombres, apellidos, telefono, fecha_nacimiento, anio_nacimiento_aprox, sexo, estado_civil, bautizado, iglesia_domingo, iglesia_domingo_otra, igho_id, igho_rol)
    values (btrim(m ->> 'nombres'), nullif(btrim(m ->> 'apellidos'), ''), tel, fn, extract(year from fn)::smallint,
            nullif(m ->> 'sexo', '')::sexo_t, nullif(m ->> 'estado_civil', '')::estado_civil_t, bau, dom, dom_otra,
            case when m ->> 'igho_id' = 'ninguno' then null else ig end,
            case when m ->> 'igho_id' = 'ninguno' or ig is null then null else ir end)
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
end $$;
