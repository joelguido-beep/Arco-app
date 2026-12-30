-- 47 · Censo: «Ya llenaste el censo · ¿Necesitas corregir algo?». Aplicar después de 46.
-- ¿Esta persona ya está en el censo abierto? Si su respuesta sigue pendiente, la devuelve para poder corregirla.
create or replace function public.censo_estado(p_codigo text, p_id uuid) returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare v_camp bigint := public.censo_abierto(p_codigo); r record;
begin
  if v_camp is null then raise exception 'El censo no está abierto'; end if;
  -- Primero lo que envió la misma persona; si no, lo que envió su familia
  select x.* into r from (
    select 'yo' as por, cr.id, cr.creado_en, cr.estado, cr.datos as datos, 0 as orden
      from censo_respuestas cr
     where cr.campana_id = v_camp and cr.estado <> 'descartada' and cr.datos -> 'yo' ->> 'persona_id' = p_id::text
    union all
    select 'familia', cr.id, cr.creado_en, cr.estado, m, 1
      from censo_respuestas cr, jsonb_array_elements(coalesce(cr.datos -> 'familia', '[]')) m
     where cr.campana_id = v_camp and cr.estado <> 'descartada' and m ->> 'persona_id' = p_id::text
  ) x order by x.orden, x.creado_en desc limit 1;
  if not found then return jsonb_build_object('respondio', false); end if;
  return jsonb_strip_nulls(jsonb_build_object('respondio', true, 'por', r.por, 'fecha', r.creado_en,
    'datos', case when r.estado = 'pendiente' then r.datos end));
end $$;
revoke all on function public.censo_estado(text, uuid) from public;
grant execute on function public.censo_estado(text, uuid) to anon, authenticated;

-- Una corrección reemplaza la respuesta pendiente anterior de la misma persona (queda en el historial)
do $mig$
declare f text; n text;
begin
  f := pg_get_functiondef('public.censo_enviar(text,jsonb)'::regprocedure);
  n := replace(f, $a$  insert into censo_respuestas (campana_id, datos)$a$, $b$  update censo_respuestas set estado = 'descartada', revisado_en = now(), revisado_por_nombre = 'una respuesta más nueva'
   where campana_id = v_camp and estado = 'pendiente' and nullif(p_datos -> 'yo' ->> 'persona_id', '') is not null
     and datos -> 'yo' ->> 'persona_id' = p_datos -> 'yo' ->> 'persona_id';
  insert into censo_respuestas (campana_id, datos)$b$);
  if n = f then raise exception 'enviar'; end if; execute n;
end $mig$;
