-- =====================================================================
-- 35 · Brief del Consejo (miércoles 8:00), asistencia, notas y acta
-- Ejecutar después de 34. Se puede volver a ejecutar.
--
-- Cada reunión (consejo_reuniones, por fecha) guarda: invitados, mensaje
-- del anciano que preside, cuidado pastoral (consejo_pastoral) y asistencia
-- (consejo_asistencia). El miércoles a las 8:00 la función «correo» envía el
-- brief a los invitados. «Reunión terminada» envía el acta a todo el Consejo.
-- =====================================================================

alter table consejo_reuniones add column if not exists invitados uuid[];          -- null = el Consejo
alter table consejo_reuniones add column if not exists mensaje text;
alter table consejo_reuniones add column if not exists terminada_en timestamptz;
alter table consejo_reuniones add column if not exists acta_enviada_en timestamptz;
alter table consejo_config add column if not exists brief_miercoles boolean not null default true;

-- Temas para la reunión (además de Tarea / Decisión / Reporte)
alter table consejo_agenda drop constraint if exists consejo_agenda_categoria_check;
alter table consejo_agenda add constraint consejo_agenda_categoria_check check (categoria in ('tema', 'tarea', 'decision', 'reporte'));
alter table consejo_agenda alter column categoria set default 'tema';

-- Cuidado pastoral: fallecimientos, hospitalizaciones, celebraciones
create table if not exists consejo_pastoral (
  id                bigint generated always as identity primary key,
  reunion_fecha     date not null,
  tipo              text not null check (tipo in ('fallecimiento', 'hospitalizacion', 'celebracion', 'otro')),
  texto             text not null check (length(btrim(texto)) > 0),
  creado_por_nombre text,
  creado_en         timestamptz not null default now()
);

-- Asistencia a la reunión
create table if not exists consejo_asistencia (
  reunion_fecha date not null,
  persona_id    uuid not null references personas(id) on delete cascade,
  nombre        text,
  creado_en     timestamptz not null default now(),
  primary key (reunion_fecha, persona_id)
);

do $$
declare t text;
begin
  foreach t in array array['consejo_pastoral', 'consejo_asistencia'] loop
    execute format('alter table %I enable row level security', t);
    execute format('grant select, insert, update, delete on %I to authenticated', t);
    execute format('grant all on %I to service_role', t);
    execute format('drop policy if exists "consejo maneja" on %I', t);
    execute format('create policy "consejo maneja" on %I for all to authenticated using (public.es_anciano_o_admin()) with check (public.es_anciano_o_admin())', t);
  end loop;
end $$;

-- Notas de la reunión que no son decisiones (antes solo eran notas de un pendiente)
alter table consejo_notas alter column tarea_id drop not null;
alter table consejo_notas add column if not exists tema text;
grant select on consejo_notas, consejo_decisiones, consejo_agenda, consejo_reuniones, consejo_config, consejo_pastoral, consejo_asistencia, cal_eventos, cal_recordatorios to service_role;
grant select, insert, update on consejo_reuniones, cal_recordatorios, correos_enviados to service_role;

-- Destinatarios: también el correo de la cuenta de una persona invitada (si entra con un correo real)
create or replace function public.correo_destinatarios(p_destinos text[], p_personas uuid[])
returns table (nombre text, email text)
language sql stable security definer set search_path = public as $$
  with usuarios as (
    select ur.user_id from usuarios_roles ur where 'consejo' = any(p_destinos) and ur.rol::text in ('admin', 'anciano')
    union select ur.user_id from usuarios_roles ur where 'lideres_min' = any(p_destinos) and ur.rol::text = 'lider_ministerio'
    union select ur.user_id from usuarios_roles ur join ministerios m on m.id = ur.ministerio_id
           where ur.rol::text = 'lider_ministerio' and ('min:' || m.codigo) = any(p_destinos)
    union select ur.user_id from usuarios_roles ur where 'lideres_igho' = any(p_destinos) and ur.rol::text = 'lider_igho'
  ),
  todos as (
    select btrim(p.nombres || ' ' || coalesce(p.apellidos, '')) as nombre,
           coalesce(p.email, case when au.email not like '%@arcorios.app' then au.email end) as email
    from usuarios u
    left join perfiles pf on pf.user_id = u.user_id
    left join personas p on p.id = pf.persona_id
    left join auth.users au on au.id = u.user_id
    union all
    select btrim(p.nombres || ' ' || coalesce(p.apellidos, '')),
           coalesce(p.email, (select au.email from perfiles pf join auth.users au on au.id = pf.user_id where pf.persona_id = p.id and au.email not like '%@arcorios.app' limit 1))
    from personas p where p.id = any(p_personas)
  )
  select distinct on (lower(email)) coalesce(nullif(nombre, ''), email), lower(email)
  from todos where email is not null and email like '%@%'
  order by lower(email), nombre;
$$;
revoke all on function public.correo_destinatarios(text[], uuid[]) from public, anon, authenticated;
grant execute on function public.correo_destinatarios(text[], uuid[]) to service_role;

-- A quién se puede invitar: Consejo, cónyuges, líderes de ministerio y de IGHO
drop function if exists public.consejo_invitables();
create function public.consejo_invitables()
returns table (persona_id uuid, nombre text, grupo text, orden int, tiene_correo boolean)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.es_anciano_o_admin() then raise exception 'Solo el Consejo'; end if;
  return query
  with base as (
    select pf.persona_id as pid, 'Consejo'::text as grupo, 1 as orden, ur.user_id
      from usuarios_roles ur join perfiles pf on pf.user_id = ur.user_id where ur.rol::text in ('anciano', 'admin')
    union all
    select pf.persona_id, 'Cónyuges del Consejo', 2, c.user_id from conyuges_consejo c join perfiles pf on pf.user_id = c.user_id
    union all
    select cv.conyuge_persona_id, 'Cónyuges del Consejo', 2, null::uuid from consejo_visitantes cv where cv.conyuge_persona_id is not null
    union all
    select pf.persona_id, 'Líderes de ministerio', 3, ur.user_id
      from usuarios_roles ur join perfiles pf on pf.user_id = ur.user_id where ur.rol::text = 'lider_ministerio'
    union all
    select pf.persona_id, 'Líderes de IGHO', 4, ur.user_id
      from usuarios_roles ur join perfiles pf on pf.user_id = ur.user_id where ur.rol::text = 'lider_igho'
  ), uno as (
    select distinct on (b.pid) b.pid, b.grupo, b.orden, b.user_id from base b where b.pid is not null order by b.pid, b.orden
  )
  select u.pid, btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), u.grupo, u.orden,
         (p.email is not null and p.email like '%@%')
           or exists (select 1 from perfiles pf2 join auth.users au on au.id = pf2.user_id where pf2.persona_id = u.pid and au.email not like '%@arcorios.app')
  from uno u join personas p on p.id = u.pid
  order by u.orden, 2;
end $$;
grant execute on function public.consejo_invitables() to authenticated;

-- El correo sale todos los días a las 8:00 de Ecuador (13:00 UTC):
-- recordatorios del calendario y, los miércoles, el brief del Consejo.
do $$
begin
  if exists (select 1 from cron.job where jobname = 'correo-diario') then perform cron.unschedule('correo-diario'); end if;
end $$;
select cron.schedule('correo-diario', '0 13 * * *', $cron$
  select net.http_post(
    url := 'https://lmitwnfvelwbbkjkvmtb.supabase.co/functions/v1/correo',
    headers := jsonb_build_object('Content-Type', 'application/json',
                                  'x-cron-secreto', (select valor from public.ajustes_privados where clave = 'cron_secreto')),
    body := jsonb_build_object('accion', 'diario'),
    timeout_milliseconds := 60000);
$cron$);

-- Arreglo: el recordatorio del sábado llamaba a /notificar, pero la función se llama swift-action
do $$
declare j bigint;
begin
  select jobid into j from cron.job where jobname = 'recordatorio-siervos';
  if j is not null then
    perform cron.alter_job(j, command := replace((select command from cron.job where jobid = j), '/functions/v1/notificar', '/functions/v1/swift-action'));
  end if;
end $$;
