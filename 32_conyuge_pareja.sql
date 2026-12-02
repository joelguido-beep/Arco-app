-- =====================================================================
-- 32 · Cónyuge del Consejo unido a su esposo/a del Consejo
-- Los dos cubren los mismos IGHO y ministerios: el cónyuge ve en su
-- Resumen, en la tarjeta IGHO y en Mi IGHO la cobertura de su pareja.
-- Ejecutar después de 31_calendario_correo.sql: SQL Editor → New query → Run
-- Se puede volver a ejecutar.
-- =====================================================================

-- 1. ¿De quién es esposo/a? (usuario del Consejo)
alter table conyuges_consejo add column if not exists pareja_user_id uuid references auth.users(id) on delete set null;

-- 2. Administración → Editar: marcar cónyuge y elegir su pareja del Consejo.
--    También deja a esta persona como «esposo/a» del miembro del Consejo para
--    la asistencia de los IGHO (visitas de cobertura).
create or replace function public.guardar_pareja_conyuge(p_user uuid, p_pareja uuid)
returns void language plpgsql security definer set search_path = public as $$
declare v_persona uuid;
begin
  if not public.tiene_rol('admin') then raise exception 'Solo el administrador puede cambiar esto'; end if;
  if p_pareja is not null and p_pareja = p_user then raise exception 'Elige a otra persona como su esposo/a'; end if;
  if p_pareja is not null and not exists (select 1 from usuarios_roles where user_id = p_pareja and rol::text in ('anciano', 'admin')) then
    raise exception 'Su esposo/a debe ser miembro del Consejo';
  end if;
  insert into conyuges_consejo (user_id, pareja_user_id) values (p_user, p_pareja)
  on conflict (user_id) do update set pareja_user_id = excluded.pareja_user_id;

  if p_pareja is not null then
    select persona_id into v_persona from perfiles where user_id = p_user;
    if v_persona is not null then
      insert into consejo_visitantes (user_id, conyuge_persona_id, sin_conyuge, actualizado_en)
      values (p_pareja, v_persona, false, now())
      on conflict (user_id) do update set conyuge_persona_id = excluded.conyuge_persona_id, sin_conyuge = false, actualizado_en = now();
    end if;
  end if;
end $$;
grant execute on function public.guardar_pareja_conyuge(uuid, uuid) to authenticated;

-- 3. Mi pareja del Consejo (para el cónyuge que entra a la app)
drop function if exists public.mi_pareja_consejo();
create function public.mi_pareja_consejo()
returns table (user_id uuid, nombre text)
language sql stable security definer set search_path = public as $$
  select c.pareja_user_id, btrim(coalesce(p.nombres, '') || ' ' || coalesce(p.apellidos, ''))
  from conyuges_consejo c
  left join perfiles pf on pf.user_id = c.pareja_user_id
  left join personas p on p.id = pf.persona_id
  where c.user_id = auth.uid() and c.pareja_user_id is not null;
$$;
grant execute on function public.mi_pareja_consejo() to authenticated;

-- 4. La cobertura que me toca: la mía, o la de mi pareja si soy cónyuge del Consejo
drop function if exists public.mi_cobertura();
create function public.mi_cobertura()
returns table (igho_id uuid, ministerio text)
language sql stable security definer set search_path = public as $$
  select c.igho_id, m.codigo
  from cobertura_consejo c
  left join ministerios m on m.id = c.ministerio_id
  where c.user_id = coalesce((select pareja_user_id from conyuges_consejo where user_id = auth.uid()), auth.uid());
$$;
grant execute on function public.mi_cobertura() to authenticated;

-- 5. Revisar: cónyuges y su pareja
select pc.nombres || ' ' || coalesce(pc.apellidos, '') as conyuge, pp.nombres || ' ' || coalesce(pp.apellidos, '') as pareja_del_consejo
from conyuges_consejo c
left join perfiles fc on fc.user_id = c.user_id left join personas pc on pc.id = fc.persona_id
left join perfiles fp on fp.user_id = c.pareja_user_id left join personas pp on pp.id = fp.persona_id;
