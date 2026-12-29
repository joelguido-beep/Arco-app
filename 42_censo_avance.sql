-- =====================================================================
-- 42 · Censo → Avance: cuántas personas de cada IGHO ya están en el censo
-- abierto (respondieron o las agregó su familia) y quién falta.
-- Solo Consejo y administrador.
-- =====================================================================
create or replace function public.censo_avance() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare c record; r jsonb;
begin
  if not public.es_anciano_o_admin() then raise exception 'Sin permiso'; end if;
  select id, anio, abierta into c from censo_campanas order by id desc limit 1;
  if not found then return null; end if;

  with gente as (
    select x.m ->> 'persona_id' as pid,
           case when coalesce(x.m ->> 'igho_id', '') <> '' then x.m ->> 'igho_id'
                when x.m ->> 'vive_conmigo' = 'true' then cr.datos -> 'yo' ->> 'igho_id' end as ig, cr.estado
      from censo_respuestas cr
      cross join lateral (select cr.datos -> 'yo' as m union all select jsonb_array_elements(coalesce(cr.datos -> 'familia', '[]'))) x
     where cr.campana_id = c.id and cr.estado <> 'descartada'
  ), ya as (
    select distinct pid from gente where pid is not null
  ), pers as (
    select p.id, p.igho_id, btrim(p.nombres || ' ' || coalesce(p.apellidos, '')) as nombre, p.telefono, (ya.pid is not null) as listo
      from personas p left join ya on ya.pid = p.id::text where p.activo
  ), grupos as (
    select g.id, g.nombre, g.lider_persona_id from igho g where g.activo
    union all select null, 'Sin IGHO', null
  )
  select jsonb_build_object('anio', c.anio, 'abierta', c.abierta,
    'grupos', jsonb_agg(jsonb_build_object(
      'id', g.id, 'nombre', g.nombre,
      'lider', (select btrim(x.nombres || ' ' || coalesce(x.apellidos, '')) from personas x where x.id = g.lider_persona_id),
      'cobertura', coalesce((select jsonb_agg(distinct public.nombre_usuario(cc.user_id)) from cobertura_consejo cc where cc.igho_id = g.id), '[]'),
      'mio', exists (select 1 from cobertura_consejo cc where cc.igho_id = g.id and cc.user_id = auth.uid()),
      'total', (select count(*) from pers where pers.igho_id is not distinct from g.id),
      'listos', (select count(*) from pers where pers.igho_id is not distinct from g.id and listo),
      'nuevos', (select count(*) from gente where pid is null and estado = 'pendiente'
                  and case when g.id is null then coalesce(ig, 'ninguno') in ('', 'ninguno') else ig = g.id::text end),
      'faltan', coalesce((select jsonb_agg(jsonb_build_object('nombre', nombre, 'telefono', telefono) order by nombre)
                            from pers where pers.igho_id is not distinct from g.id and not listo), '[]')
    ) order by (g.id is null), g.nombre)) into r
  from grupos g;
  return r;
end $$;
revoke all on function public.censo_avance() from public, anon;
grant execute on function public.censo_avance() to authenticated;
