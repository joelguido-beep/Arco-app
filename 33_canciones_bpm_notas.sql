-- =====================================================================
-- 33 · Canciones: BPM y enlace de Notas
-- Notas = un enlace (Drive, Docs, Planning Center…) que los líderes de
-- Worship pegan para que el equipo lo abra con un toque.
-- Ejecutar después de 32_conyuge_pareja.sql. Se puede volver a ejecutar.
-- =====================================================================
alter table canciones add column if not exists bpm integer check (bpm is null or bpm between 20 and 300);
alter table canciones add column if not exists notas_url text;
