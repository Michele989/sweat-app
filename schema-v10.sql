-- ============================================================
-- SWEAT — schema v10 (migrazione additiva)
-- Blocco grande: blocco utenti, hashtag, allenamenti completi
-- (esercizi palestra + statistiche corsa estese), aggiornamenti
-- mensili di progresso, foto/video nei messaggi diretti, chat
-- di gruppo vera, video nelle storie.
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

-- ---------- Blocco utenti ----------
create table if not exists public.blocked_users (
  blocker_id uuid references auth.users(id) on delete cascade,
  blocked_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (blocker_id, blocked_id)
);
alter table public.blocked_users enable row level security;

drop policy if exists "Ognuno vede solo i propri blocchi" on public.blocked_users;
create policy "Ognuno vede solo i propri blocchi"
  on public.blocked_users for select using (auth.uid() = blocker_id);
drop policy if exists "Un utente blocca a proprio nome" on public.blocked_users;
create policy "Un utente blocca a proprio nome"
  on public.blocked_users for insert with check (auth.uid() = blocker_id);
drop policy if exists "Un utente sblocca a proprio nome" on public.blocked_users;
create policy "Un utente sblocca a proprio nome"
  on public.blocked_users for delete using (auth.uid() = blocker_id);

-- ---------- Hashtag sui post (per la tab Scopri/Popolari) ----------
alter table public.posts add column if not exists hashtags text[];

-- ---------- Allenamenti completi: esercizi palestra + statistiche corsa ----------
alter table public.posts add column if not exists exercises jsonb;
alter table public.posts add column if not exists avg_heart_rate integer;
alter table public.posts add column if not exists elevation_gain_m numeric;
alter table public.posts add column if not exists perceived_effort integer;

-- ---------- Aggiornamenti mensili di progresso (fisico + prestazioni) ----------
create table if not exists public.progress_updates (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  author_name text,
  author_avatar_url text,
  photo_urls text[],
  weight_kg numeric,
  body_fat_percent numeric,
  notes text,
  created_at timestamptz default now()
);
alter table public.progress_updates enable row level security;

drop policy if exists "Gli aggiornamenti di progresso sono leggibili da chiunque" on public.progress_updates;
create policy "Gli aggiornamenti di progresso sono leggibili da chiunque"
  on public.progress_updates for select using (auth.role() = 'authenticated');
drop policy if exists "Ogni utente pubblica i propri aggiornamenti" on public.progress_updates;
create policy "Ogni utente pubblica i propri aggiornamenti"
  on public.progress_updates for insert with check (auth.uid() = user_id);
drop policy if exists "Ogni utente cancella i propri aggiornamenti" on public.progress_updates;
create policy "Ogni utente cancella i propri aggiornamenti"
  on public.progress_updates for delete using (auth.uid() = user_id);

-- ---------- Foto/video nei messaggi diretti ----------
alter table public.messages add column if not exists media_url text;
alter table public.messages add column if not exists media_type text;

-- ---------- Chat di gruppo vera ----------
create table if not exists public.group_messages (
  id uuid default gen_random_uuid() primary key,
  group_id uuid references public.groups(id) on delete cascade,
  sender_id uuid references auth.users(id) on delete cascade,
  sender_name text,
  sender_avatar_url text,
  content text,
  media_url text,
  created_at timestamptz default now()
);
alter table public.group_messages enable row level security;

drop policy if exists "Solo i membri leggono i messaggi del gruppo" on public.group_messages;
create policy "Solo i membri leggono i messaggi del gruppo"
  on public.group_messages for select using (
    exists (select 1 from public.group_members gm where gm.group_id = group_messages.group_id and gm.user_id = auth.uid())
  );
drop policy if exists "Solo i membri scrivono nel gruppo, a proprio nome" on public.group_messages;
create policy "Solo i membri scrivono nel gruppo, a proprio nome"
  on public.group_messages for insert with check (
    auth.uid() = sender_id
    and exists (select 1 from public.group_members gm where gm.group_id = group_messages.group_id and gm.user_id = auth.uid())
  );

-- ---------- Video nelle storie ----------
alter table public.stories add column if not exists media_type text not null default 'photo';
alter table public.stories drop constraint if exists stories_media_type_check;
alter table public.stories add constraint stories_media_type_check check (media_type in ('photo','video'));

-- ---------- Bucket di Storage per messaggi diretti e chat di gruppo ----------
insert into storage.buckets (id, name, public) values ('dm-media', 'dm-media', true) on conflict (id) do nothing;
insert into storage.buckets (id, name, public) values ('group-media', 'group-media', true) on conflict (id) do nothing;

drop policy if exists "Media dei messaggi leggibili da chiunque" on storage.objects;
create policy "Media dei messaggi leggibili da chiunque"
  on storage.objects for select using (bucket_id = 'dm-media');
drop policy if exists "Ogni utente carica i propri media nei messaggi" on storage.objects;
create policy "Ogni utente carica i propri media nei messaggi"
  on storage.objects for insert with check (bucket_id = 'dm-media' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Media dei gruppi leggibili da chiunque" on storage.objects;
create policy "Media dei gruppi leggibili da chiunque"
  on storage.objects for select using (bucket_id = 'group-media');
drop policy if exists "Ogni utente carica i propri media nei gruppi" on storage.objects;
create policy "Ogni utente carica i propri media nei gruppi"
  on storage.objects for insert with check (bucket_id = 'group-media' and (storage.foldername(name))[1] = auth.uid()::text);

-- ---------- Bucket di Storage per le foto degli aggiornamenti di progresso ----------
insert into storage.buckets (id, name, public) values ('progress-photos', 'progress-photos', true) on conflict (id) do nothing;

drop policy if exists "Foto di progresso leggibili da chiunque" on storage.objects;
create policy "Foto di progresso leggibili da chiunque"
  on storage.objects for select using (bucket_id = 'progress-photos');
drop policy if exists "Ogni utente carica le proprie foto di progresso" on storage.objects;
create policy "Ogni utente carica le proprie foto di progresso"
  on storage.objects for insert with check (bucket_id = 'progress-photos' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "Ogni utente cancella le proprie foto di progresso" on storage.objects;
create policy "Ogni utente cancella le proprie foto di progresso"
  on storage.objects for delete using (bucket_id = 'progress-photos' and (storage.foldername(name))[1] = auth.uid()::text);
