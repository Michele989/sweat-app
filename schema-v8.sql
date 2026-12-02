-- ============================================================
-- SWEAT — schema v8 (migrazione additiva)
-- Aggiunge le reazioni multiple (non solo il cuore): fuoco,
-- applauso, wow, muscolo — come scegliere l'emoji tenendo
-- premuto il cuore, stile Instagram/Facebook.
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

alter table public.likes add column if not exists reaction_type text not null default 'like';

alter table public.likes drop constraint if exists likes_reaction_type_check;
alter table public.likes add constraint likes_reaction_type_check
  check (reaction_type in ('like','fire','clap','wow','strong'));
