-- 37_censo_reportes.sql
-- Página «Censo» (reemplaza la tarjeta Mensajes por WhatsApp en el inicio):
-- una sola función que devuelve todo lo necesario para buscar por categorías,
-- armar diagramas Sankey de cobertura y editar fichas.
-- Solo Consejo / admin.

create or replace function public.censo_datos()
returns jsonb
language plpgsql
stable
security definer
set search_path = public
as $$
declare r jsonb;
begin
  if not public.es_anciano_o_admin() then raise exception 'Sin permiso'; end if;

  select jsonb_build_object(
    'personas', coalesce((
      select jsonb_agg(jsonb_build_object(
        'id', p.id, 'nombres', p.nombres, 'apellidos', p.apellidos, 'sexo', p.sexo,
        'fecha_nacimiento', p.fecha_nacimiento, 'anio', p.anio_nacimiento_aprox,
        'estado_civil', p.estado_civil, 'bautizado', p.bautizado, 'fecha_bautismo', p.fecha_bautismo,
        'telefono', p.telefono, 'email', p.email, 'igho_id', p.igho_id, 'igho_rol', p.igho_rol,
        'iglesia_domingo', p.iglesia_domingo,
        'cursos', coalesce((select jsonb_agg(c.codigo order by c.orden) from persona_cursos pc join cursos c on c.id = pc.curso_id where pc.persona_id = p.id), '[]'::jsonb),
        'ministerios', coalesce((select jsonb_agg(distinct jsonb_build_object('m', m.codigo, 'rol', ur.rol))
                                   from perfiles pf join usuarios_roles ur on ur.user_id = pf.user_id join ministerios m on m.id = ur.ministerio_id
                                  where pf.persona_id = p.id), '[]'::jsonb),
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
end $$;

revoke all on function public.censo_datos() from public, anon;
grant execute on function public.censo_datos() to authenticated;
