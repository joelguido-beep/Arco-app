-- =====================================================================
-- 38 · Reunión del Consejo v2 (11 dic 2026)
--  · Temas: tipo Tarea / Decisión / Nota y lo que salió de cada tema (no se borra al volver)
--  · Reunión: informe financiero (archivo + cifras) e «incluir el informe de 3 meses en el correo»
--  · Bucket privado «consejo» para el informe financiero
--  · consejo_alertas_igho(): IGHO sin asistencia e interesados sin seguimiento
--  · consejo_informe(desde, hasta): datos del informe de 3 meses
-- =====================================================================

-- ---------- Temas ----------
alter table consejo_agenda drop constraint if exists consejo_agenda_categoria_check;
alter table consejo_agenda add constraint consejo_agenda_categoria_check check (categoria in ('tema', 'tarea', 'decision', 'reporte', 'nota'));
alter table consejo_agenda
  add column if not exists res_tipo text check (res_tipo in ('tarea', 'decision', 'nota')),
  add column if not exists resultado text,
  add column if not exists res_quien text,
  add column if not exists res_vence date,
  add column if not exists res_hora time,
  add column if not exists res_ref_id bigint;

-- ---------- Reunión ----------
alter table consejo_reuniones
  add column if not exists finanzas_archivo text,
  add column if not exists finanzas_nombre text,
  add column if not exists finanzas_mes text,
  add column if not exists finanzas_ingresos numeric,
  add column if not exists finanzas_egresos numeric,
  add column if not exists finanzas_nota text,
  add column if not exists informe_en_correo boolean not null default false;

-- ---------- Archivos del Consejo ----------
insert into storage.buckets (id, name, public, file_size_limit) values ('consejo', 'consejo', false, 26214400)
on conflict (id) do nothing;
drop policy if exists "consejo archivos ver" on storage.objects;
drop policy if exists "consejo archivos subir" on storage.objects;
drop policy if exists "consejo archivos cambiar" on storage.objects;
drop policy if exists "consejo archivos borrar" on storage.objects;
create policy "consejo archivos ver" on storage.objects for select using (bucket_id = 'consejo' and public.es_anciano_o_admin());
create policy "consejo archivos subir" on storage.objects for insert with check (bucket_id = 'consejo' and public.es_anciano_o_admin());
create policy "consejo archivos cambiar" on storage.objects for update using (bucket_id = 'consejo' and public.es_anciano_o_admin());
create policy "consejo archivos borrar" on storage.objects for delete using (bucket_id = 'consejo' and public.es_anciano_o_admin());

-- ---------- Alertas de IGHO ----------
-- sin_asistencia: IGHO activos sin asistencia registrada en los últimos 9 días
-- interesados: personas interesadas hace 7+ días que no han ido a ese IGHO ni fueron agregadas
create or replace function public.consejo_alertas_igho()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not public.es_anciano_o_admin() then raise exception 'Solo el Consejo'; end if;
  with g as (
    select i.id, i.nombre,
           (select btrim(p.nombres || ' ' || coalesce(p.apellidos, '')) from personas p where p.id = i.lider_persona_id) as lider,
           (select string_agg(distinct public.nombre_usuario(c.user_id), ', ') from cobertura_consejo c where c.igho_id = i.id) as cobertura,
           (select max(ri.fecha) from reuniones_igho ri where ri.igho_id = i.id) as ultima
      from igho i where coalesce(i.activo, true)
  ), sin as (
    select * from g where ultima is null or ultima < current_date - 9
  ), inter as (
    select ii.id, ii.igho_id, g.nombre as igho, g.lider, g.cobertura,
           coalesce(btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), ii.nombre) as persona,
           ii.creado_en::date as desde, ii.contactado_en
      from igho_interesados ii
      join g on g.id = ii.igho_id
      left join personas p on p.id = ii.persona_id
     where ii.creado_en < now() - interval '7 days'
       and (p.id is null or p.igho_id is distinct from ii.igho_id)
       and not exists (select 1 from asistencia_igho a join reuniones_igho ri on ri.id = a.reunion_id
                        where a.persona_id = ii.persona_id and ri.igho_id = ii.igho_id and ri.fecha >= ii.creado_en::date)
  )
  select jsonb_build_object(
    'sin_asistencia', coalesce((select jsonb_agg(jsonb_build_object('igho', nombre, 'lider', lider, 'cobertura', cobertura, 'ultima', ultima,
                        'semanas', case when ultima is null then null else (current_date - ultima) / 7 end) order by ultima nulls first, nombre) from sin), '[]'::jsonb),
    'interesados', coalesce((select jsonb_agg(jsonb_build_object('igho', igho, 'lider', lider, 'cobertura', cobertura, 'persona', persona, 'desde', desde,
                        'dias', current_date - desde, 'contactado', contactado_en is not null) order by desde) from inter), '[]'::jsonb)
  ) into r;
  return r;
end $$;
grant execute on function public.consejo_alertas_igho() to authenticated, service_role;

-- ---------- Informe de 3 meses ----------
create or replace function public.consejo_informe(p_desde date, p_hasta date)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb; v_miembros int; v_entraron int; v_salieron int; v_prom numeric;
begin
  if coalesce(auth.role(), '') <> 'service_role' and not public.es_anciano_o_admin() then raise exception 'Solo el Consejo'; end if;

  select count(*) into v_miembros from personas p join igho i on i.id = p.igho_id where coalesce(p.activo, true) and coalesce(i.activo, true);
  -- Altas y bajas de IGHO desde el inicio del periodo (los cambios entre IGHO no cuentan)
  select count(*) filter (where desde_igho is null and hacia_igho is not null),
         count(*) filter (where desde_igho is not null and hacia_igho is null)
    into v_entraron, v_salieron from persona_igho_historial where fecha >= p_desde;
  select avg(total) into v_prom from asistencia_domingo where fecha between p_desde and p_hasta and total > 0;

  select jsonb_build_object(
    'desde', p_desde, 'hasta', p_hasta,
    'domingos', coalesce((select jsonb_agg(jsonb_build_object('fecha', fecha, 'total', total, 'nuevos', nuevos) order by fecha)
                            from asistencia_domingo where fecha between p_desde and p_hasta and total > 0), '[]'::jsonb),
    'promedio_domingo', round(coalesce(v_prom, 0)),
    'igho_meses', coalesce((select jsonb_agg(x order by x->>'mes') from (
        select jsonb_build_object('mes', to_char(ri.fecha, 'YYYY-MM'), 'reuniones', count(distinct ri.id), 'ighos', count(distinct ri.igho_id),
               'asistentes', count(a.persona_id)) as x
          from reuniones_igho ri left join asistencia_igho a on a.reunion_id = ri.id
         where ri.fecha between p_desde and p_hasta group by to_char(ri.fecha, 'YYYY-MM')) s), '[]'::jsonb),
    'igho', jsonb_build_object(
        'activos', (select count(*) from igho where coalesce(activo, true)),
        'nuevos', (select count(*) from igho where coalesce(activo, true) and fecha_inicio between p_desde and p_hasta),
        'miembros', v_miembros, 'miembros_inicio', v_miembros - coalesce(v_entraron, 0) + coalesce(v_salieron, 0),
        'entraron', coalesce(v_entraron, 0), 'salieron', coalesce(v_salieron, 0)),
    'clases', coalesce((select jsonb_agg(x order by x->>'inicio') from (
        select jsonb_build_object('nombre', o.nombre, 'inicio', o.fecha_inicio,
               'inscritos', (select count(*) from fc_inscripciones fi where fi.oferta_id = o.id and coalesce(fi.estado, '') <> 'retirado'),
               'terminaron', (select count(*) from fc_inscripciones fi where fi.oferta_id = o.id and fi.estado = 'completo')) as x
          from fc_ofertas o where o.fecha_inicio between p_desde and p_hasta and coalesce(o.tipo, 'clase') <> 'evento'
        union all
        select jsonb_build_object('nombre', 'Clase de bienvenida', 'inicio', c.fecha1,
               'inscritos', (select count(*) from bv_inscritos b where b.clase_id = c.id),
               'terminaron', (select count(*) from (select persona_id from bv_asistencia ba where ba.clase_id = c.id group by persona_id having count(distinct sesion) >= 2) t))
          from bv_clases c where c.fecha1 between p_desde and p_hasta) s), '[]'::jsonb),
    'bautizos', jsonb_build_object(
        'periodo', (select count(*) from personas where fecha_bautismo between p_desde and p_hasta),
        'por_mes', coalesce((select jsonb_object_agg(m, n) from (select to_char(fecha_bautismo, 'YYYY-MM') m, count(*) n from personas
                               where fecha_bautismo between p_desde and p_hasta group by 1) s), '{}'::jsonb),
        'nuevos', (select count(*) from nuevos where primera_visita between p_desde and p_hasta),
        'nuevos_bautizados', (select count(*) from nuevos n join personas p on p.id = n.persona_id
                               where n.primera_visita between p_desde and p_hasta and p.fecha_bautismo between p_desde and p_hasta),
        'igho_bautizados', (select count(*) from personas p join igho i on i.id = p.igho_id where coalesce(p.activo, true) and coalesce(i.activo, true) and p.bautizado),
        'igho_miembros', v_miembros),
    'servicio', jsonb_build_object(
        'base', round(coalesce(v_prom, 0)),
        'kidz', (select count(distinct pm.persona_id) from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id where m.codigo = 'kidz'),
        'anfitriones', (select count(distinct pm.persona_id) from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id where m.codigo = 'anfitriones'),
        'worship', (select count(distinct pm.persona_id) from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id where m.codigo = 'worship'),
        'bienvenida', (select count(distinct pm.persona_id) from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id where m.codigo = 'bienvenida'),
        'lideres_igho', (select count(distinct x) from (select p.id x from personas p where coalesce(p.activo, true) and p.igho_rol = 'lider'
                                                       union select i.lider_persona_id from igho i where coalesce(i.activo, true) and i.lider_persona_id is not null) s),
        'apoyos_igho', (select count(*) from personas p where coalesce(p.activo, true) and p.igho_rol = 'apoyo'),
        'total', (select count(distinct x) from (
            select pm.persona_id x from persona_ministerios pm join ministerios m on m.id = pm.ministerio_id where m.codigo in ('kidz', 'anfitriones', 'worship', 'bienvenida')
            union select p.id from personas p where coalesce(p.activo, true) and p.igho_rol in ('lider', 'apoyo')
            union select i.lider_persona_id from igho i where coalesce(i.activo, true) and i.lider_persona_id is not null) s))
  ) into r;
  return r;
end $$;
grant execute on function public.consejo_informe(date, date) to authenticated, service_role;

-- ---------- Consejo semanal y ampliado (aplicado 11 dic por el conector) ----------
-- semanales: invitados por defecto cada semana; mensuales: se suman el tercer miércoles (Consejo ampliado).
-- Se cambian en la app: Reunión del Consejo → Esta semana → «Cambiar quién es semanal o ampliado».
alter table consejo_config add column if not exists semanales uuid[], add column if not exists mensuales uuid[];
