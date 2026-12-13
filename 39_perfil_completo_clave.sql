-- =====================================================================
-- 39 · Perfil completo (cumpleaños, celular, correo) y «¿Olvidaste tu contraseña?»
-- - mi_perfil_basico(): lo que falta en el perfil del usuario (fecha, celular, correo)
-- - completar_mi_perfil(): guarda solo lo que el usuario llena
-- - clave_olvidada_intentos: registro de pedidos (solo la función «olvide-clave» escribe;
--   el admin puede leerlo)
-- - clave_olvidada_buscar(): la usa SOLO la función «olvide-clave» (service_role):
--   busca la cuenta por celular + fecha de nacimiento y devuelve a qué correo enviar
-- Aplicado 13 dic 2026 por el conector de Supabase.
-- =====================================================================

-- "+593 99 123 4567" / "593991234567" / "991234567" → "0991234567"
create or replace function public.normalizar_tel(t text)
returns text language sql immutable as $$
  select case
    when d like '593%' then '0' || substr(d, 4)
    when length(d) = 9 and d like '9%' then '0' || d
    else d end
  from (select regexp_replace(coalesce(t, ''), '\D', '', 'g') as d) x;
$$;

-- Correo al que se puede escribir a una cuenta: el de su ficha, o el de su usuario si es un correo real
create or replace function public.mi_perfil_basico()
returns table(tiene_persona boolean, fecha date, telefono text, email text)
language sql stable security definer set search_path = public as $$
  select pf.persona_id is not null, p.fecha_nacimiento, p.telefono,
         coalesce(nullif(p.email, ''), case when u.email not like '%@arcorios.app' then u.email end)
  from auth.users u
  left join perfiles pf on pf.user_id = u.id
  left join personas p on p.id = pf.persona_id
  where u.id = auth.uid();
$$;
revoke all on function public.mi_perfil_basico() from public, anon;
grant execute on function public.mi_perfil_basico() to authenticated;

create or replace function public.completar_mi_perfil(p_fecha date, p_telefono text, p_email text)
returns void language plpgsql security definer set search_path = public as $$
declare v_p uuid; v_t text := nullif(public.normalizar_tel(p_telefono), '');
        v_e text := lower(nullif(btrim(coalesce(p_email, '')), ''));
begin
  select persona_id into v_p from perfiles where user_id = auth.uid();
  if v_p is null then raise exception 'Tu cuenta no está unida a una persona de la base. Pide ayuda al administrador.'; end if;
  if p_fecha is not null and (p_fecha > current_date or p_fecha < date '1900-01-01') then raise exception 'Revisa la fecha de nacimiento'; end if;
  if v_t is not null and v_t !~ '^09\d{8}$' then raise exception 'Escribe tu celular de 10 dígitos (09…)'; end if;
  if v_e is not null and (v_e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or v_e like '%@arcorios.app') then raise exception 'Ese correo no parece válido'; end if;
  update personas set
    fecha_nacimiento = coalesce(p_fecha, fecha_nacimiento),
    anio_nacimiento_aprox = coalesce(extract(year from p_fecha)::smallint, anio_nacimiento_aprox),
    telefono = coalesce(v_t, telefono),
    email = coalesce(v_e, email),
    actualizado_en = now()
  where id = v_p;
end $$;
revoke all on function public.completar_mi_perfil(date, text, text) from public, anon;
grant execute on function public.completar_mi_perfil(date, text, text) to authenticated;

-- Registro de pedidos «Olvidé mi contraseña» (sirve para limitar intentos)
create table if not exists public.clave_olvidada_intentos (
  id bigserial primary key,
  creado_en timestamptz not null default now(),
  telefono text,
  ip text,
  resultado text   -- enviado | sin_correo | no_coincide | limite | error
);
create index if not exists clave_olvidada_intentos_tel on public.clave_olvidada_intentos (telefono, creado_en);
create index if not exists clave_olvidada_intentos_ip on public.clave_olvidada_intentos (ip, creado_en);
alter table public.clave_olvidada_intentos enable row level security;
drop policy if exists "admin lee" on public.clave_olvidada_intentos;
create policy "admin lee" on public.clave_olvidada_intentos for select to authenticated using (public.tiene_rol('admin'));
grant select on public.clave_olvidada_intentos to authenticated;
grant all on public.clave_olvidada_intentos to service_role;
grant usage, select on sequence public.clave_olvidada_intentos_id_seq to service_role;

-- Cuentas que coinciden con celular + fecha de nacimiento (solo service_role)
create or replace function public.clave_olvidada_buscar(p_tel text, p_fecha date)
returns table(user_id uuid, email_destino text, nombre text)
language sql stable security definer set search_path = public as $$
  select u.id,
         coalesce(nullif(p.email, ''), case when u.email not like '%@arcorios.app' then u.email end),
         p.nombres
  from auth.users u
  join perfiles pf on pf.user_id = u.id
  join personas p on p.id = pf.persona_id
  where p.fecha_nacimiento = p_fecha
    and (public.normalizar_tel(p.telefono) = public.normalizar_tel(p_tel)
         or u.email = public.normalizar_tel(p_tel) || '@arcorios.app')
  limit 3;
$$;
revoke all on function public.clave_olvidada_buscar(text, date) from public, anon, authenticated;
grant execute on function public.clave_olvidada_buscar(text, date) to service_role;
