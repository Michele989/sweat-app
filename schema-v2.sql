-- ============================================================
-- SWEAT — schema v2 (migrazione additiva)
-- Esegui questo DOPO schema.sql (quello originale). Non cancella
-- nulla di quello che hai già: aggiunge solo tabelle e colonne nuove.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

-- ---------- Estensione profili: onboarding, business, admin, referral ----------
alter table public.profiles add column if not exists goal text;
alter table public.profiles add column if not exists city text;
alter table public.profiles add column if not exists level text;
alter table public.profiles add column if not exists onboarded boolean default false;

alter table public.profiles add column if not exists account_type text default 'persona'; -- 'persona' | 'palestra' | 'personal_trainer'
alter table public.profiles add column if not exists business_name text;
alter table public.profiles add column if not exists business_bio text;
alter table public.profiles add column if not exists business_price text;
alter table public.profiles add column if not exists accessible_disability boolean default false;

alter table public.profiles add column if not exists is_admin boolean default false;
alter table public.profiles add column if not exists referral_code text;
alter table public.profiles add column if not exists referred_by uuid references public.profiles(id);
alter table public.profiles add column if not exists points integer default 0;

-- Genera un codice invito unico leggibile per ogni profilo che non ce l'ha
update public.profiles set referral_code = substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)
where referral_code is null;

-- Aggiorna la funzione eseguita alla registrazione: ora gestisce anche
-- il tipo di account (persona/palestra/personal_trainer) e genera subito
-- il codice invito.
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.profiles (id, name, account_type, referral_code)
  values (
    new.id,
    coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)),
    coalesce(new.raw_user_meta_data->>'account_type', 'persona'),
    substr(replace(gen_random_uuid()::text, '-', ''), 1, 8)
  );
  return new;
end;
$$ language plpgsql security definer;

-- ---------- Post: distanza numerica reale per sfide/classifiche ----------
alter table public.posts add column if not exists distance_km numeric;

-- ---------- Gruppi/club creati dagli utenti ----------
create table if not exists public.groups (
  id uuid default gen_random_uuid() primary key,
  name text not null,
  description text,
  city text,
  creator_id uuid references auth.users(id) on delete set null,
  members_count integer default 1,
  created_at timestamptz default now()
);
alter table public.groups enable row level security;

drop policy if exists "I gruppi sono leggibili da chiunque sia autenticato" on public.groups;
create policy "I gruppi sono leggibili da chiunque sia autenticato"
  on public.groups for select using (auth.role() = 'authenticated');
drop policy if exists "Un utente autenticato puo' creare un gruppo" on public.groups;
create policy "Un utente autenticato puo' creare un gruppo"
  on public.groups for insert with check (auth.uid() = creator_id);
drop policy if exists "Il creatore puo' modificare il proprio gruppo" on public.groups;
create policy "Il creatore puo' modificare il proprio gruppo"
  on public.groups for update using (auth.uid() = creator_id);

create table if not exists public.group_members (
  group_id uuid references public.groups(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  joined_at timestamptz default now(),
  primary key (group_id, user_id)
);
alter table public.group_members enable row level security;

drop policy if exists "I membri sono leggibili da chiunque sia autenticato" on public.group_members;
create policy "I membri sono leggibili da chiunque sia autenticato"
  on public.group_members for select using (auth.role() = 'authenticated');
drop policy if exists "Un utente puo' iscriversi da solo" on public.group_members;
create policy "Un utente puo' iscriversi da solo"
  on public.group_members for insert with check (auth.uid() = user_id);
drop policy if exists "Un utente puo' uscire da solo" on public.group_members;
create policy "Un utente puo' uscire da solo"
  on public.group_members for delete using (auth.uid() = user_id);

create or replace function public.handle_group_member_change()
returns trigger as $$
begin
  if (tg_op = 'INSERT') then
    update public.groups set members_count = members_count + 1 where id = new.group_id;
    return new;
  elsif (tg_op = 'DELETE') then
    update public.groups set members_count = greatest(members_count - 1, 0) where id = old.group_id;
    return old;
  end if;
  return null;
end;
$$ language plpgsql security definer;

drop trigger if exists on_group_member_added on public.group_members;
create trigger on_group_member_added after insert on public.group_members
  for each row execute procedure public.handle_group_member_change();
drop trigger if exists on_group_member_removed on public.group_members;
create trigger on_group_member_removed after delete on public.group_members
  for each row execute procedure public.handle_group_member_change();

-- ---------- Messaggistica diretta ----------
create table if not exists public.messages (
  id uuid default gen_random_uuid() primary key,
  sender_id uuid references auth.users(id) on delete cascade,
  receiver_id uuid references auth.users(id) on delete cascade,
  content text not null,
  read boolean default false,
  created_at timestamptz default now()
);
alter table public.messages enable row level security;

drop policy if exists "Ognuno legge solo i messaggi che ha inviato o ricevuto" on public.messages;
create policy "Ognuno legge solo i messaggi che ha inviato o ricevuto"
  on public.messages for select
  using (auth.uid() = sender_id or auth.uid() = receiver_id);
drop policy if exists "Ognuno invia messaggi solo a proprio nome" on public.messages;
create policy "Ognuno invia messaggi solo a proprio nome"
  on public.messages for insert
  with check (auth.uid() = sender_id);
drop policy if exists "Il destinatario puo' segnare come letto" on public.messages;
create policy "Il destinatario puo' segnare come letto"
  on public.messages for update
  using (auth.uid() = receiver_id);

-- ---------- Notifiche reali (in-app) ----------
create table if not exists public.notifications (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  type text not null,               -- 'like' | 'message' | 'group_join' | 'system'
  content text not null,
  related_id uuid,
  read boolean default false,
  created_at timestamptz default now()
);
alter table public.notifications enable row level security;

drop policy if exists "Ognuno legge solo le proprie notifiche" on public.notifications;
create policy "Ognuno legge solo le proprie notifiche"
  on public.notifications for select using (auth.uid() = user_id);
drop policy if exists "Il sistema crea notifiche per qualsiasi utente" on public.notifications;
create policy "Il sistema crea notifiche per qualsiasi utente"
  on public.notifications for insert with check (true);
drop policy if exists "Ognuno aggiorna solo le proprie notifiche" on public.notifications;
create policy "Ognuno aggiorna solo le proprie notifiche"
  on public.notifications for update using (auth.uid() = user_id);

-- Notifica automatica quando qualcuno mette like a un post
create or replace function public.handle_new_like_notification()
returns trigger as $$
declare
  post_author uuid;
  liker_name text;
begin
  select author_id into post_author from public.posts where id = new.post_id;
  if post_author is not null and post_author != new.user_id then
    select name into liker_name from public.profiles where id = new.user_id;
    insert into public.notifications (user_id, type, content, related_id)
    values (post_author, 'like', coalesce(liker_name, 'Qualcuno') || ' ha messo "Dai forza" a un tuo post', new.post_id);
  end if;
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_like_notify on public.likes;
create trigger on_like_notify after insert on public.likes
  for each row execute procedure public.handle_new_like_notification();

-- Notifica automatica quando arriva un messaggio
create or replace function public.handle_new_message_notification()
returns trigger as $$
declare
  sender_name text;
begin
  select name into sender_name from public.profiles where id = new.sender_id;
  insert into public.notifications (user_id, type, content, related_id)
  values (new.receiver_id, 'message', coalesce(sender_name, 'Qualcuno') || ' ti ha scritto un messaggio', new.sender_id);
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_message_notify on public.messages;
create trigger on_message_notify after insert on public.messages
  for each row execute procedure public.handle_new_message_notification();

-- ---------- Segnalazioni contenuti ----------
create table if not exists public.reports (
  id uuid default gen_random_uuid() primary key,
  post_id uuid references public.posts(id) on delete cascade,
  reporter_id uuid references auth.users(id) on delete set null,
  reason text,
  status text default 'in_attesa', -- 'in_attesa' | 'risolto'
  created_at timestamptz default now()
);
alter table public.reports enable row level security;

drop policy if exists "Un utente autenticato puo' segnalare" on public.reports;
create policy "Un utente autenticato puo' segnalare"
  on public.reports for insert with check (auth.uid() = reporter_id);
drop policy if exists "Solo gli admin leggono le segnalazioni" on public.reports;
create policy "Solo gli admin leggono le segnalazioni"
  on public.reports for select
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));
drop policy if exists "Solo gli admin aggiornano le segnalazioni" on public.reports;
create policy "Solo gli admin aggiornano le segnalazioni"
  on public.reports for update
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));

-- ---------- Sponsor / pubblicità gestita dall'admin ----------
create table if not exists public.sponsors (
  id uuid default gen_random_uuid() primary key,
  title text not null,
  description text,
  link text,
  active boolean default true,
  created_at timestamptz default now()
);
alter table public.sponsors enable row level security;

drop policy if exists "Gli sponsor attivi sono visibili a tutti gli autenticati" on public.sponsors;
create policy "Gli sponsor attivi sono visibili a tutti gli autenticati"
  on public.sponsors for select using (auth.role() = 'authenticated');
drop policy if exists "Solo gli admin gestiscono gli sponsor" on public.sponsors;
create policy "Solo gli admin gestiscono gli sponsor"
  on public.sponsors for insert
  with check (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));
drop policy if exists "Solo gli admin modificano gli sponsor" on public.sponsors;
create policy "Solo gli admin modificano gli sponsor"
  on public.sponsors for update
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));
drop policy if exists "Solo gli admin eliminano gli sponsor" on public.sponsors;
create policy "Solo gli admin eliminano gli sponsor"
  on public.sponsors for delete
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));

-- ============================================================
-- IMPORTANTE — dopo aver eseguito questo file:
-- Per diventare TU l'amministratore dell'app, vai su Supabase ->
-- Table Editor -> tabella "profiles" -> trova la riga con la tua
-- email/il tuo nome -> imposta la colonna "is_admin" a true.
-- Solo chi ha is_admin = true vede il Pannello di Amministrazione.
-- ============================================================
