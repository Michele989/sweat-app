-- ============================================================
-- SWEAT — schema v6 (migrazione additiva)
-- Aggiunge: foto vere sui post (fino a 5, carosello), foto
-- profilo vera, e i due bucket di Storage con le relative
-- policy di sicurezza (ognuno carica/cancella solo le proprie
-- foto, ma tutti le possono vedere perché sono pubbliche).
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

-- ---------- Colonne nuove ----------
alter table public.posts add column if not exists photo_urls text[];
alter table public.posts add column if not exists author_avatar_url text;
alter table public.comments add column if not exists author_avatar_url text;
alter table public.profiles add column if not exists avatar_url text;

-- ---------- Bucket di Storage (pubblici in lettura) ----------
insert into storage.buckets (id, name, public)
values ('post-photos', 'post-photos', true)
on conflict (id) do nothing;

insert into storage.buckets (id, name, public)
values ('avatars', 'avatars', true)
on conflict (id) do nothing;

-- ---------- Policy: chiunque autenticato può leggere le foto ----------
drop policy if exists "Foto dei post leggibili da chiunque" on storage.objects;
create policy "Foto dei post leggibili da chiunque"
  on storage.objects for select
  using (bucket_id = 'post-photos');

drop policy if exists "Foto profilo leggibili da chiunque" on storage.objects;
create policy "Foto profilo leggibili da chiunque"
  on storage.objects for select
  using (bucket_id = 'avatars');

-- ---------- Policy: ogni utente carica/cancella solo le proprie foto ----------
-- Le foto vengono salvate con un percorso che inizia con l'id dell'utente
-- (es. "3f2a.../12345.jpg"), così la policy può verificare la cartella.
drop policy if exists "Ogni utente carica le proprie foto post" on storage.objects;
create policy "Ogni utente carica le proprie foto post"
  on storage.objects for insert
  with check (bucket_id = 'post-photos' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Ogni utente cancella le proprie foto post" on storage.objects;
create policy "Ogni utente cancella le proprie foto post"
  on storage.objects for delete
  using (bucket_id = 'post-photos' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Ogni utente carica la propria foto profilo" on storage.objects;
create policy "Ogni utente carica la propria foto profilo"
  on storage.objects for insert
  with check (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Ogni utente aggiorna la propria foto profilo" on storage.objects;
create policy "Ogni utente aggiorna la propria foto profilo"
  on storage.objects for update
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "Ogni utente cancella la propria foto profilo" on storage.objects;
create policy "Ogni utente cancella la propria foto profilo"
  on storage.objects for delete
  using (bucket_id = 'avatars' and (storage.foldername(name))[1] = auth.uid()::text);
