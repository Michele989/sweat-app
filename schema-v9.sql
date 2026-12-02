-- ============================================================
-- SWEAT — schema v9 (migrazione additiva)
-- Aggiunge le Storie (foto che durano 24 ore, come su Instagram):
-- tabella storie, tabella di chi le ha già viste, bucket di
-- Storage dedicato con le relative policy.
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

create table if not exists public.stories (
  id uuid default gen_random_uuid() primary key,
  author_id uuid references auth.users(id) on delete cascade,
  author_name text,
  author_avatar_url text,
  media_url text not null,
  created_at timestamptz default now(),
  expires_at timestamptz default (now() + interval '24 hours')
);
alter table public.stories enable row level security;

drop policy if exists "Le storie non scadute sono leggibili da chiunque" on public.stories;
create policy "Le storie non scadute sono leggibili da chiunque"
  on public.stories for select
  using (auth.role() = 'authenticated' and expires_at > now());

drop policy if exists "Ogni utente pubblica le proprie storie" on public.stories;
create policy "Ogni utente pubblica le proprie storie"
  on public.stories for insert
  with check (auth.uid() = author_id);

drop policy if exists "Ogni utente cancella le proprie storie" on public.stories;
create policy "Ogni utente cancella le proprie storie"
  on public.stories for delete
  using (auth.uid() = author_id);

-- ---------- Chi ha già visto quale storia ----------
create table if not exists public.story_views (
  story_id uuid references public.stories(id) on delete cascade,
  viewer_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (story_id, viewer_id)
);
alter table public.story_views enable row level security;

drop policy if exists "Ognuno legge solo le proprie visualizzazioni" on public.story_views;
create policy "Ognuno legge solo le proprie visualizzazioni"
  on public.story_views for select
  using (auth.uid() = viewer_id);

drop policy if exists "Ognuno segna come viste le storie a proprio nome" on public.story_views;
create policy "Ognuno segna come viste le storie a proprio nome"
  on public.story_views for insert
  with check (auth.uid() = viewer_id);

-- ---------- Bucket di Storage dedicato alle storie ----------
insert into storage.buckets (id, name, public)
values ('stories', 'stories', true)
on conflict (id) do nothing;

drop policy if exists "Storie leggibili da chiunque" on storage.objects;
create policy "Storie leggibili da chiunque"
  on storage.objects for select
  using (bucket_id = 'stories');

drop policy if exists "Ogni utente carica le proprie storie" on storage.objects;
create policy "Ogni utente carica le proprie storie"
  on storage.objects for insert
  with check (bucket_id = 'stories' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Ogni utente cancella le proprie storie dallo storage" on storage.objects;
create policy "Ogni utente cancella le proprie storie dallo storage"
  on storage.objects for delete
  using (bucket_id = 'stories' and (storage.foldername(name))[1] = auth.uid()::text);
