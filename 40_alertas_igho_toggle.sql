-- 40 · Interruptor: alertas de IGHO e interesados en el resumen del Consejo (17 dic 2026, v37)
-- Mientras los IGHO no usan la app, el resumen que se envía al terminar la reunión no lleva
-- «Alertas de IGHO» ni «Interesados que no han ido ni fueron agregados». Se enciende en
-- Consejo › Reunión › Terminar la reunión.
alter table consejo_config add column if not exists alertas_igho_en_acta boolean not null default false;
