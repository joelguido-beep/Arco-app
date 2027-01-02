-- 49 · Anuncios: lista de anunciantes para el menú desplegable, con «Añadir alguien». Aplicar después de 48.
-- Solo es una lista de nombres: no da acceso a la app (eso sigue en usuarios_roles).
-- Si la persona tiene cuenta, le aparece «Te toca dar los anuncios» y recibe el recordatorio del sábado.
create table if not exists public.anunciantes_lista (
  id bigint generated always as identity primary key,
  nombre text not null check (btrim(nombre) <> ''),
  persona_id uuid unique references public.personas(id),
  activo boolean not null default true,
  creado_por uuid default auth.uid(),
  creado_en timestamptz not null default now()
);
create unique index if not exists anunciantes_lista_nombre on public.anunciantes_lista (public.unaccent_simple(nombre));
alter table public.anunciantes_lista enable row level security;
drop policy if exists "editores ven anunciantes" on public.anunciantes_lista;
create policy "editores ven anunciantes" on public.anunciantes_lista for select to authenticated using (public.puede_anuncios());

-- Quiénes de la lista dan los anuncios de cada domingo (también los que no tienen cuenta)
alter table public.anuncios_domingo add column if not exists anunciantes_ids bigint[];

create or replace function public.anunciantes_opciones()
returns table (id bigint, nombre text, user_id uuid)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_anuncios() then raise exception 'Sin permiso'; end if;
  return query
    select a.id, a.nombre, (select pf.user_id from perfiles pf where pf.persona_id = a.persona_id limit 1)
    from anunciantes_lista a where a.activo order by public.unaccent_simple(a.nombre);
end $$;

create or replace function public.anunciantes_buscar(q text)
returns table (id uuid, nombre text, igho text)
language plpgsql stable security definer set search_path = public as $$
begin
  if not public.puede_anuncios() then raise exception 'Sin permiso'; end if;
  if length(btrim(coalesce(q, ''))) < 2 then return; end if;
  return query
    select p.id, btrim(p.nombres || ' ' || coalesce(p.apellidos, '')), i.nombre
    from personas p left join igho i on i.id = p.igho_id
    where p.activo and public.unaccent_simple(p.nombres || ' ' || coalesce(p.apellidos, '')) like '%' || public.unaccent_simple(btrim(q)) || '%'
    order by 2 limit 8;
end $$;

-- Añade a alguien (de la base, o solo el nombre). Si ya está en la lista, devuelve el mismo.
create or replace function public.anunciante_agregar(p_nombre text, p_persona uuid default null) returns bigint
language plpgsql security definer set search_path = public as $$
declare v bigint; n text := btrim(coalesce(p_nombre, ''));
begin
  if not public.puede_anuncios() then raise exception 'Sin permiso'; end if;
  if p_persona is not null then
    select btrim(pe.nombres || ' ' || coalesce(split_part(pe.apellidos, ' ', 1), '')) into n from personas pe where pe.id = p_persona;
    if not found then raise exception 'No se encontró a la persona'; end if;
    select a.id into v from anunciantes_lista a where a.persona_id = p_persona;
  end if;
  if n = '' then raise exception 'Escribe el nombre'; end if;
  if v is null then
    select a.id into v from anunciantes_lista a
      where public.unaccent_simple(a.nombre) = public.unaccent_simple(n) and (p_persona is null or a.persona_id is null);
  end if;
  if v is not null then
    update anunciantes_lista a set activo = true, persona_id = coalesce(a.persona_id, p_persona) where a.id = v;
    return v;
  end if;
  -- Otra persona con el mismo nombre corto: se usa el nombre completo
  if p_persona is not null and exists (select 1 from anunciantes_lista a where public.unaccent_simple(a.nombre) = public.unaccent_simple(n)) then
    select btrim(pe.nombres || ' ' || coalesce(pe.apellidos, '')) into n from personas pe where pe.id = p_persona;
  end if;
  insert into anunciantes_lista (nombre, persona_id) values (n, p_persona) returning id into v;
  return v;
end $$;
revoke all on function public.anunciantes_opciones(), public.anunciantes_buscar(text), public.anunciante_agregar(text, uuid) from public, anon;
grant execute on function public.anunciantes_opciones(), public.anunciantes_buscar(text), public.anunciante_agregar(text, uuid) to authenticated;

-- La lista inicial (1 ene 2027), unida a su ficha
insert into public.anunciantes_lista (nombre, persona_id)
select x.nombre, (select p.id from public.personas p where p.activo and p.nombres = x.n and p.apellidos = x.a limit 1)
from (values
  ('David Pazmiño', 'David', 'Pazmiño Serrano'),
  ('Juanjo Hurtado', 'Juanjo', 'Hurtado'),
  ('Diego Aguilar', 'Diego Antonio', 'Aguilar Leon'),
  ('Josué Merchan', 'Josue', 'Merchan'),
  ('Miguel Ángel Padilla', 'Miguel Ángel', 'Padilla Álvarez'),
  ('Juan Carlos León', 'Juan Carlos', 'León Guevara'),
  ('Ana Pachi Ortiz', 'Ana Patricia', 'Ortiz Coronel'),
  ('Esteban García', 'Esteban Danilo', 'García Arpi')
) as x(nombre, n, a)
on conflict do nothing;
