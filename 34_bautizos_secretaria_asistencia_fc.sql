-- =====================================================================
-- 34 · Bautizos (Anfitriones), listas para Secretaría y asistencia
--      semanal de las clases de Formación Cristiana
-- Ejecutar después de 33_canciones_bpm_notas.sql. Se puede volver a ejecutar.
-- =====================================================================

-- ---------------------------------------------------------------------
-- 1. BAUTIZOS
-- Un anuncio con «Inscripciones en el Stand: Sí · bautizos» crea una
-- actividad de tipo 'bautizo'. El día de los bautizos, Anfitriones abre
-- «Bautizados», toca a cada persona que se bautizó (queda bautizada en
-- su ficha) y puede agregar a quien decidió bautizarse ese mismo día.
-- ---------------------------------------------------------------------
alter table stand_actividades drop constraint if exists stand_actividades_tipo_check;
alter table stand_actividades add constraint stand_actividades_tipo_check check (tipo in ('personas', 'ninos', 'bautizo'));
alter table stand_registros add column if not exists bautizado_en date;
alter table stand_registros add column if not exists bautizado_por_nombre text;
alter table personas add column if not exists fecha_bautismo date;

create or replace function public.puede_bautizos() returns boolean
language sql stable security definer set search_path = public as $$
  select public.es_anciano_o_admin() or public.sirve_en('anfitriones') or public.equipo_stand();
$$;
grant execute on function public.puede_bautizos() to authenticated;

-- Actividades de bautizo: abiertas, o con bautizos en los últimos 14 días, o creadas hace menos de 120 días
drop function if exists public.bautizo_actividades();
create function public.bautizo_actividades()
returns table (id bigint, titulo text, abierta boolean, creado_en timestamptz, inscritos int, bautizados int, bautizados_hoy int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_bautizos() then raise exception 'Sin permiso'; end if;
  return query
    select a.id, a.titulo, a.abierta, a.creado_en,
           (select count(*)::int from stand_registros r where r.actividad_id = a.id),
           (select count(*)::int from stand_registros r where r.actividad_id = a.id and r.bautizado_en is not null),
           (select count(*)::int from stand_registros r where r.actividad_id = a.id and r.bautizado_en = current_date)
    from stand_actividades a
    where a.tipo = 'bautizo'
      and (a.abierta or a.creado_en > now() - interval '120 days'
           or exists (select 1 from stand_registros r where r.actividad_id = a.id and r.bautizado_en >= current_date - 14))
    order by a.creado_en desc;
end $$;
grant execute on function public.bautizo_actividades() to authenticated;

drop function if exists public.bautizo_lista(bigint);
create function public.bautizo_lista(p_act bigint)
returns table (id bigint, persona_id uuid, nombre text, telefono text, igho text, ya_bautizado boolean, bautizado_en date, origen text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_bautizos() then raise exception 'Sin permiso'; end if;
  return query
    select r.id, r.persona_id, coalesce(btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), r.nombre), coalesce(p.telefono, r.telefono), i.nombre,
           coalesce(p.bautizado, false) and r.bautizado_en is null, r.bautizado_en, r.inscrito_por_nombre
    from stand_registros r
    left join personas p on p.id = r.persona_id
    left join igho i on i.id = p.igho_id
    where r.actividad_id = p_act
    order by 3;
end $$;
grant execute on function public.bautizo_lista(bigint) to authenticated;

-- Marca o desmarca que la persona se bautizó (actualiza su ficha)
create or replace function public.bautizo_marcar(p_reg bigint, p_si boolean)
returns void language plpgsql security definer set search_path = public as $$
declare r stand_registros; v_p uuid; v_tel text; v_n text; v_a text;
begin
  if not public.puede_bautizos() then raise exception 'Sin permiso'; end if;
  select * into r from stand_registros where id = p_reg;
  if r.id is null then raise exception 'No se encontró la inscripción'; end if;
  v_p := r.persona_id;
  if p_si then
    if v_p is null then
      -- Inscrito solo con su nombre: se crea (o se encuentra por celular) en la base
      v_tel := regexp_replace(coalesce(r.telefono, ''), '\D', '', 'g');
      if length(v_tel) = 10 then select id into v_p from personas where telefono = v_tel limit 1; end if;
      if v_p is null then
        v_n := split_part(btrim(r.nombre), ' ', 1);
        v_a := nullif(btrim(substr(btrim(r.nombre), length(v_n) + 1)), '');
        insert into personas (nombres, apellidos, telefono, notas) values (v_n, v_a, nullif(v_tel, ''), 'Bautizado/a (registrado por Anfitriones)') returning id into v_p;
      end if;
    end if;
    update stand_registros set persona_id = v_p, bautizado_en = current_date, bautizado_por_nombre = public.nombre_usuario(auth.uid()) where id = r.id;
    update personas set bautizado = true, fecha_bautismo = current_date, actualizado_en = now() where id = v_p;
  else
    update stand_registros set bautizado_en = null, bautizado_por_nombre = null where id = r.id;
    if v_p is not null and r.bautizado_en is not null then
      update personas set bautizado = false, fecha_bautismo = null, actualizado_en = now() where id = v_p and fecha_bautismo = r.bautizado_en;
    end if;
  end if;
end $$;
grant execute on function public.bautizo_marcar(bigint, boolean) to authenticated;

-- Buscar personas (para agregar a quien decidió bautizarse ese día)
drop function if exists public.bautizo_buscar(text);
create function public.bautizo_buscar(q text)
returns table (id uuid, nombre text, telefono text, igho text, bautizado boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_bautizos() then raise exception 'Sin permiso'; end if;
  return query
    select p.id, btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), p.telefono, i.nombre, coalesce(p.bautizado, false)
    from personas p left join igho i on i.id = p.igho_id
    where p.activo and (public.fam_norm(p.nombres || ' ' || coalesce(p.apellidos, '')) like '%' || public.fam_norm(q) || '%'
      or (regexp_replace(q, '\D', '', 'g') <> '' and p.telefono like '%' || regexp_replace(q, '\D', '', 'g') || '%'))
    order by p.nombres limit 20;
end $$;
grant execute on function public.bautizo_buscar(text) to authenticated;

-- Agrega a alguien que se bautiza hoy (de la base o nuevo) y lo marca bautizado
create or replace function public.bautizo_agregar(p_act bigint, p_persona uuid, p_nombres text default null, p_apellidos text default null, p_telefono text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare v_p uuid := p_persona; v_tel text; v_id bigint; v_nombre text;
begin
  if not public.puede_bautizos() then raise exception 'Sin permiso'; end if;
  if not exists (select 1 from stand_actividades where id = p_act and tipo = 'bautizo') then raise exception 'No se encontró la lista de bautizos'; end if;
  v_tel := regexp_replace(coalesce(p_telefono, ''), '\D', '', 'g');
  if v_tel like '593%' then v_tel := '0' || substr(v_tel, 4); end if;
  if length(v_tel) = 9 and v_tel like '9%' then v_tel := '0' || v_tel; end if;
  if v_p is null then
    if coalesce(btrim(p_nombres), '') = '' then raise exception 'Escribe el nombre'; end if;
    if length(v_tel) = 10 then select id into v_p from personas where telefono = v_tel limit 1; end if;
    if v_p is null then
      insert into personas (nombres, apellidos, telefono, notas) values (btrim(p_nombres), nullif(btrim(p_apellidos), ''), nullif(v_tel, ''), 'Se bautizó (agregado el día de bautizos)')
      returning id into v_p;
    end if;
  end if;
  select btrim(nombres || ' ' || coalesce(apellidos, '')), coalesce(telefono, nullif(v_tel, '')) into v_nombre, v_tel from personas where id = v_p;
  select id into v_id from stand_registros where actividad_id = p_act and persona_id = v_p;
  if v_id is null then
    insert into stand_registros (actividad_id, persona_id, nombre, telefono, inscrito_por_nombre)
    values (p_act, v_p, v_nombre, v_tel, 'Llegó el día') returning id into v_id;
  end if;
  perform public.bautizo_marcar(v_id, true);
  return v_id;
end $$;
grant execute on function public.bautizo_agregar(bigint, uuid, text, text, text) to authenticated;

-- ---------------------------------------------------------------------
-- 2. SECRETARÍA: listas de nombres
-- ---------------------------------------------------------------------
create or replace function public.puede_secretaria() returns boolean
language sql stable security definer set search_path = public as $$
  select public.es_anciano_o_admin() or public.tiene_rol('secretaria');
$$;
grant execute on function public.puede_secretaria() to authenticated;

-- Eventos con inscripción: actividades del Stand y clases/eventos de Formación
drop function if exists public.sec_eventos();
create function public.sec_eventos()
returns table (origen text, id bigint, nombre text, tipo text, fecha date, abierta boolean, inscritos int)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_secretaria() then raise exception 'Sin permiso'; end if;
  return query
    select 'stand'::text, a.id, a.titulo, a.tipo, a.creado_en::date, a.abierta, (select count(*)::int from stand_registros r where r.actividad_id = a.id)
      from stand_actividades a where a.abierta or a.creado_en > now() - interval '1 year'
    union all
    select 'fc'::text, o.id, o.nombre, o.tipo, coalesce(o.fecha_inicio, o.creado_en::date), o.abierta,
           (select count(*)::int from fc_inscripciones x where x.oferta_id = o.id and x.estado <> 'retirado')
      from fc_ofertas o where o.abierta or coalesce(o.fecha_fin, o.fecha_inicio, o.creado_en::date) > current_date - 365
    order by 6 desc, 5 desc;
end $$;
grant execute on function public.sec_eventos() to authenticated;

drop function if exists public.sec_inscritos(text, bigint);
create function public.sec_inscritos(p_origen text, p_id bigint)
returns table (nombre text, telefono text, igho text, bautizado boolean, estado text, inscrito_en date, detalle text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_secretaria() then raise exception 'Sin permiso'; end if;
  if p_origen = 'stand' then
    return query
      select coalesce(btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), r.nombre), coalesce(p.telefono, r.telefono), i.nombre, p.bautizado,
             case when r.bautizado_en is not null then 'bautizado ' || to_char(r.bautizado_en, 'DD/MM') else null end,
             r.creado_en::date, concat_ws(' · ', case when r.fecha_nacimiento is not null then 'nació ' || to_char(r.fecha_nacimiento, 'DD/MM/YYYY') end, r.responsable, r.notas)
      from stand_registros r left join personas p on p.id = r.persona_id left join igho i on i.id = p.igho_id
      where r.actividad_id = p_id order by 1;
  else
    return query
      select x.nombre, x.telefono, i.nombre, p.bautizado, x.estado, x.creado_en::date, x.notas
      from fc_inscripciones x left join personas p on p.id = x.persona_id left join igho i on i.id = p.igho_id
      where x.oferta_id = p_id order by (x.estado = 'retirado'), 1;
  end if;
end $$;
grant execute on function public.sec_inscritos(text, bigint) to authenticated;

drop function if exists public.sec_bautizados(date, date);
create function public.sec_bautizados(p_desde date, p_hasta date)
returns table (nombre text, telefono text, igho text, fecha date, evento text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_secretaria() then raise exception 'Sin permiso'; end if;
  return query
    select btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), p.telefono, i.nombre, p.fecha_bautismo,
           (select a.titulo from stand_registros r join stand_actividades a on a.id = r.actividad_id where r.persona_id = p.id and r.bautizado_en is not null order by r.bautizado_en desc limit 1)
    from personas p left join igho i on i.id = p.igho_id
    where p.fecha_bautismo between p_desde and p_hasta
    order by p.fecha_bautismo, 1;
end $$;
grant execute on function public.sec_bautizados(date, date) to authenticated;

drop function if exists public.sec_cursos(smallint, date, date);
create function public.sec_cursos(p_curso smallint, p_desde date, p_hasta date)
returns table (nombre text, telefono text, igho text, fecha date, clase text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_secretaria() then raise exception 'Sin permiso'; end if;
  return query
    select btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), p.telefono, i.nombre, pc.fecha,
           (select o.nombre from fc_inscripciones x join fc_ofertas o on o.id = x.oferta_id
             where x.persona_id = p.id and x.estado = 'completo' and o.curso_id = p_curso order by o.fecha_inicio desc nulls last limit 1)
    from persona_cursos pc join personas p on p.id = pc.persona_id left join igho i on i.id = p.igho_id
    where pc.curso_id = p_curso and pc.fecha between p_desde and p_hasta
    order by pc.fecha, 1;
end $$;
grant execute on function public.sec_cursos(smallint, date, date) to authenticated;

-- ---------------------------------------------------------------------
-- 3. FORMACIÓN CRISTIANA: asistencia de cada clase y «Incompleto»
-- ---------------------------------------------------------------------
alter table fc_inscripciones drop constraint if exists fc_inscripciones_estado_check;
alter table fc_inscripciones add constraint fc_inscripciones_estado_check check (estado in ('inscrito', 'completo', 'incompleto', 'retirado'));

create table if not exists fc_asistencia (
  inscripcion_id     bigint not null references fc_inscripciones(id) on delete cascade,
  fecha              date not null,
  marcado_por_nombre text,
  creado_en          timestamptz not null default now(),
  primary key (inscripcion_id, fecha)
);
alter table fc_asistencia enable row level security;
grant select on fc_asistencia to authenticated;
grant all on fc_asistencia to service_role;
drop policy if exists "ven asistencia fc" on fc_asistencia;
create policy "ven asistencia fc" on fc_asistencia for select to authenticated using (public.ve_formacion() or public.es_conyuge_consejo());

create or replace function public.fc_marcar(p_insc bigint, p_fecha date, p_vino boolean)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.edita_formacion() then raise exception 'Solo el líder de Formación Cristiana puede pasar lista'; end if;
  if p_vino then
    insert into fc_asistencia (inscripcion_id, fecha, marcado_por_nombre) values (p_insc, p_fecha, public.nombre_usuario(auth.uid())) on conflict do nothing;
  else
    delete from fc_asistencia where inscripcion_id = p_insc and fecha = p_fecha;
  end if;
end $$;
grant execute on function public.fc_marcar(bigint, date, boolean) to authenticated;

create or replace function public.fc_estado(p_insc bigint, p_estado text)
returns void language plpgsql security definer set search_path = public as $$
declare i fc_inscripciones; c smallint;
begin
  if not public.edita_formacion() then raise exception 'Solo el líder de Formación Cristiana puede hacer esto'; end if;
  if p_estado not in ('inscrito', 'completo', 'incompleto', 'retirado') then raise exception 'Estado desconocido'; end if;
  update fc_inscripciones set estado = p_estado where id = p_insc returning * into i;
  if i.id is null then raise exception 'No se encontró la inscripción'; end if;
  select curso_id into c from fc_ofertas where id = i.oferta_id;
  if c is not null and p_estado = 'completo' and i.persona_id is not null then
    insert into persona_cursos (persona_id, curso_id, fecha) values (i.persona_id, c, current_date) on conflict do nothing;
  end if;
end $$;
grant execute on function public.fc_estado(bigint, text) to authenticated;
