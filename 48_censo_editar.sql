-- 48 · Censo: el administrador puede corregir una respuesta que sigue por revisar. Aplicar después de 47.
-- Guarda una copia de lo que la persona envió (datos_original) la primera vez que se corrige.
alter table censo_respuestas add column if not exists datos_original jsonb;
alter table censo_respuestas add column if not exists editado_en timestamptz;
alter table censo_respuestas add column if not exists editado_por_nombre text;

create or replace function public.censo_editar(p_id bigint, p_datos jsonb, p_quien text) returns void
language plpgsql security definer set search_path = public as $$
begin
  if not public.tiene_rol('admin') then raise exception 'Solo el administrador'; end if;
  if p_datos is null or p_datos -> 'yo' is null then raise exception 'Faltan los datos de quien responde'; end if;
  update censo_respuestas
     set datos_original = coalesce(datos_original, datos), datos = p_datos,
         editado_en = now(), editado_por_nombre = p_quien
   where id = p_id and estado = 'pendiente';
  if not found then raise exception 'Solo se pueden corregir respuestas que siguen por revisar'; end if;
end $$;
revoke all on function public.censo_editar(bigint, jsonb, text) from public, anon;
grant execute on function public.censo_editar(bigint, jsonb, text) to authenticated;
