-- =====================================================================
-- 36 · Párrafo de la semana en el brief y bitácora de la reunión
-- Ejecutar después de 35. Se puede volver a ejecutar.
-- =====================================================================

-- Un párrafo para enseñar o contar algo (va en el brief del miércoles)
alter table consejo_reuniones add column if not exists reflexion_titulo text;
alter table consejo_reuniones add column if not exists reflexion text;
alter table consejo_reuniones add column if not exists iniciada_en time;

-- Bitácora: lo que pasó en la reunión, en orden y con hora
create table if not exists consejo_bitacora (
  id                bigint generated always as identity primary key,
  reunion_fecha     date not null,
  hora              time not null,
  hora_fin          time,
  tipo              text not null check (tipo in ('inicio', 'tema', 'nota', 'decision', 'pendiente_nuevo', 'pendiente_hecho', 'fin')),
  texto             text,
  ref_id            bigint,          -- id de la decisión, nota o pendiente que se creó / completó
  creado_por_nombre text,
  creado_en         timestamptz not null default now()
);
create index if not exists consejo_bitacora_fecha_idx on consejo_bitacora (reunion_fecha, hora);
alter table consejo_bitacora enable row level security;
grant select, insert, update, delete on consejo_bitacora to authenticated;
grant all on consejo_bitacora to service_role;
drop policy if exists "consejo maneja" on consejo_bitacora;
create policy "consejo maneja" on consejo_bitacora for all to authenticated using (public.es_anciano_o_admin()) with check (public.es_anciano_o_admin());
