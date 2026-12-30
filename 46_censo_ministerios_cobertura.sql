-- 46 · Censo: rol en el ministerio = siervo, líder o cobertura; la función solo en Arco Worship.
-- Solo dato: no da acceso. Aplicar después de 45.
alter table persona_ministerios drop constraint if exists persona_ministerios_rol_check;
alter table persona_ministerios add constraint persona_ministerios_rol_check check (rol in ('lider', 'servidor', 'cobertura'));

do $mig$
declare f text; n text;
begin
  f := pg_get_functiondef('public.censo_info(text)'::regprocedure);
  n := replace(f, $a$jsonb_build_object('id', id, 'nombre', nombre) order by nombre) from ministerios$a$, $b$jsonb_build_object('id', id, 'nombre', nombre, 'codigo', codigo) order by nombre) from ministerios$b$);
  if n = f then raise exception 'info'; end if; execute n;

  f := pg_get_functiondef('public.censo_guardar_persona(jsonb,uuid)'::regprocedure);
  n := replace(f, $a$case when s ->> 'rol' = 'lider' then 'lider' else 'servidor' end, nullif(left(btrim(s ->> 'detalle'), 80), '')$a$,
    $b$case when s ->> 'rol' in ('lider', 'cobertura') then s ->> 'rol' else 'servidor' end, case when mi.codigo = 'worship' then nullif(left(btrim(s ->> 'detalle'), 80), '') end$b$);
  if n = f then raise exception 'guardar'; end if; execute n;

  f := pg_get_functiondef('public.censo_datos()'::regprocedure);
  n := replace(f, $a$case pm.rol when 'lider' then 'lider_ministerio' else 'servidor' end$a$, $b$case pm.rol when 'lider' then 'lider_ministerio' when 'cobertura' then 'cobertura' else 'servidor' end$b$);
  if n = f then raise exception 'datos'; end if; execute n;
end $mig$;
