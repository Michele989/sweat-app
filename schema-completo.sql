-- ============================================================
-- SWEAT — schema COMPLETO del database (da zero, tutto incluso)
-- Usa questo file se devi ripartire da un database vuoto, o se
-- hai un database a cui manca qualche tabella/colonna recente
-- (es. l'errore 'relation "public.stories" does not exist' significa
-- che non avevi ancora eseguito gli aggiornamenti che creano quella
-- tabella). Contiene TUTTO, dalla prima versione fino all'ultimo
-- blocco di funzioni (allenamenti completi, progressi mensili,
-- blocco utenti, chat di gruppo, video nelle storie, ecc).
--
-- È scritto in modo da poter essere eseguito anche su un database
-- che ha già alcune di queste tabelle: ogni istruzione controlla
-- prima se la cosa esiste già, quindi non cancella né duplica nulla.
-- Puoi eseguirlo anche più volte senza problemi.
--
-- Vai su Supabase -> il tuo progetto -> "SQL Editor" -> "New query"
-- incolla TUTTO questo file (da qui fino alla fine) e premi "Run".
-- ============================================================

-- ============================================================
-- PARTE 1 — tabelle base: profili, post, like
-- ============================================================

-- ---------- Tabella profili (dati pubblici legati a ogni utente) ----------
create table if not exists public.profiles (
  id uuid references auth.users(id) on delete cascade primary key,
  name text,
  workouts integer default 0,
  km_month numeric default 0,
  streak integer default 0,
  points integer default 0,
  created_at timestamptz default now()
);

alter table public.profiles enable row level security;

drop policy if exists "I profili sono leggibili da chiunque sia autenticato" on public.profiles;
create policy "I profili sono leggibili da chiunque sia autenticato"
  on public.profiles for select
  using (auth.role() = 'authenticated');

drop policy if exists "Ogni utente modifica solo il proprio profilo" on public.profiles;
create policy "Ogni utente modifica solo il proprio profilo"
  on public.profiles for update
  using (auth.uid() = id);

-- Crea automaticamente un profilo quando qualcuno si registra
create or replace function public.handle_new_user()
returns trigger as $$
begin
  insert into public.profiles (id, name)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name', split_part(new.email, '@', 1)));
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute procedure public.handle_new_user();

-- ---------- Tabella post (il feed) ----------
create table if not exists public.posts (
  id uuid default gen_random_uuid() primary key,
  author_id uuid references auth.users(id) on delete cascade,
  author_name text,
  type text,
  caption text,
  likes_count integer default 0,
  created_at timestamptz default now()
);

alter table public.posts enable row level security;

drop policy if exists "I post sono leggibili da chiunque sia autenticato" on public.posts;
create policy "I post sono leggibili da chiunque sia autenticato"
  on public.posts for select
  using (auth.role() = 'authenticated');

drop policy if exists "Ogni utente pubblica i propri post" on public.posts;
create policy "Ogni utente pubblica i propri post"
  on public.posts for insert
  with check (auth.uid() = author_id);

drop policy if exists "Ogni utente cancella solo i propri post" on public.posts;
create policy "Ogni utente cancella solo i propri post"
  on public.posts for delete
  using (auth.uid() = author_id);

-- ---------- Tabella like (chi ha messo like a cosa) ----------
create table if not exists public.likes (
  post_id uuid references public.posts(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (post_id, user_id)
);

alter table public.likes enable row level security;

drop policy if exists "I like sono leggibili da chiunque sia autenticato" on public.likes;
create policy "I like sono leggibili da chiunque sia autenticato"
  on public.likes for select
  using (auth.role() = 'authenticated');

drop policy if exists "Ogni utente gestisce solo i propri like" on public.likes;
create policy "Ogni utente gestisce solo i propri like"
  on public.likes for insert
  with check (auth.uid() = user_id);

drop policy if exists "Ogni utente rimuove solo i propri like" on public.likes;
create policy "Ogni utente rimuove solo i propri like"
  on public.likes for delete
  using (auth.uid() = user_id);

-- Mantiene automaticamente aggiornato il contatore likes_count sui post
create or replace function public.handle_like_change()
returns trigger as $$
begin
  if (tg_op = 'INSERT') then
    update public.posts set likes_count = likes_count + 1 where id = new.post_id;
    return new;
  elsif (tg_op = 'DELETE') then
    update public.posts set likes_count = greatest(likes_count - 1, 0) where id = old.post_id;
    return old;
  end if;
  return null;
end;
$$ language plpgsql security definer;

drop trigger if exists on_like_added on public.likes;
create trigger on_like_added
  after insert on public.likes
  for each row execute procedure public.handle_like_change();

drop trigger if exists on_like_removed on public.likes;
create trigger on_like_removed
  after delete on public.likes
  for each row execute procedure public.handle_like_change();

-- ============================================================
-- PARTE 2 — onboarding, gruppi, messaggi, notifiche, segnalazioni, sponsor
-- ============================================================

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
-- PARTE 13 — palestre partner (Greengym), tessera + QR, dashboard gestori, countdown premio
-- ============================================================

-- ============================================================
-- SWEAT — schema v13 (migrazione additiva)
-- Aggiunge: palestre partner (es. Greengym) con codice di registrazione,
-- tessera abbonamento con QR, dashboard per i gestori, check-in, e il
-- countdown con estrazione automatica del premio speciale.
-- Non cancella nulla di quello che hai già.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

-- ---------- Funzioni di supporto ----------
create or replace function public.rome_today()
returns date language sql stable as $$
  select (now() at time zone 'Europe/Rome')::date;
$$;

create or replace function public.is_app_admin()
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.profiles where id = auth.uid() and is_admin = true);
$$;

-- ---------- Palestre ----------
create table if not exists public.gyms (
  id uuid default gen_random_uuid() primary key,
  name text not null,
  code text not null,                  -- codice di registrazione (case-insensitive)
  logo_url text,
  description text,
  active boolean default true,
  created_at timestamptz default now()
);
create unique index if not exists gyms_code_upper_idx on public.gyms (upper(code));

-- Gestori / proprietari della pagina della palestra (li assegni tu dal Pannello Admin)
create table if not exists public.gym_staff (
  gym_id uuid references public.gyms(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (gym_id, user_id)
);

-- Iscritti a una palestra (chi si registra con il codice, o lo inserisce dopo)
create table if not exists public.gym_memberships (
  id uuid default gen_random_uuid() primary key,
  gym_id uuid not null references public.gyms(id) on delete cascade,
  user_id uuid not null references auth.users(id) on delete cascade,
  plan_name text,                      -- es. "Mensile", "Annuale"
  status text not null default 'in_attesa' check (status in ('attivo','in_attesa','scaduto','sospeso')),
  start_date date,
  end_date date,
  member_code text not null unique default ('SW' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 10))),
  joined_at timestamptz default now(),
  unique (gym_id, user_id)
);

-- Ingressi registrati (quando la palestra verifica la tessera/QR)
create table if not exists public.gym_checkins (
  id uuid default gen_random_uuid() primary key,
  gym_id uuid not null references public.gyms(id) on delete cascade,
  user_id uuid references auth.users(id) on delete cascade,
  checked_in_at timestamptz default now(),
  by_user uuid references auth.users(id) on delete set null
);
create index if not exists gym_checkins_gym_time_idx on public.gym_checkins (gym_id, checked_in_at desc);

-- Premio con countdown ed estrazione
create table if not exists public.gym_prizes (
  id uuid default gen_random_uuid() primary key,
  gym_id uuid not null references public.gyms(id) on delete cascade,
  title text not null default 'Premio speciale',
  description text,
  ends_at timestamptz not null,
  active boolean default true,
  winner_user_id uuid references auth.users(id) on delete set null,
  winner_name text,
  drawn_at timestamptz,
  created_at timestamptz default now()
);

alter table public.gyms enable row level security;
alter table public.gym_staff enable row level security;
alter table public.gym_memberships enable row level security;
alter table public.gym_checkins enable row level security;
alter table public.gym_prizes enable row level security;

-- ---------- Funzioni usate dalle policy ----------
create or replace function public.is_gym_staff(p_gym uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.gym_staff where gym_id = p_gym and user_id = auth.uid())
      or public.is_app_admin();
$$;

create or replace function public.is_gym_member(p_gym uuid)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.gym_memberships where gym_id = p_gym and user_id = auth.uid());
$$;

create or replace function public.gym_effective_status(p_status text, p_end date)
returns text language sql stable as $$
  select case
    when p_status = 'attivo' and p_end is not null and p_end < public.rome_today() then 'scaduto'
    else p_status
  end;
$$;

-- ---------- Policy ----------
drop policy if exists "Palestra visibile a iscritti, gestori e admin" on public.gyms;
create policy "Palestra visibile a iscritti, gestori e admin"
  on public.gyms for select using (public.is_gym_member(id) or public.is_gym_staff(id));
drop policy if exists "Solo admin crea palestre" on public.gyms;
create policy "Solo admin crea palestre"
  on public.gyms for insert with check (public.is_app_admin());
drop policy if exists "Solo admin modifica palestre" on public.gyms;
create policy "Solo admin modifica palestre"
  on public.gyms for update using (public.is_app_admin());
drop policy if exists "Solo admin elimina palestre" on public.gyms;
create policy "Solo admin elimina palestre"
  on public.gyms for delete using (public.is_app_admin());

drop policy if exists "Ognuno vede i propri ruoli da gestore" on public.gym_staff;
create policy "Ognuno vede i propri ruoli da gestore"
  on public.gym_staff for select using (user_id = auth.uid() or public.is_app_admin());
drop policy if exists "Solo admin gestisce i gestori" on public.gym_staff;
create policy "Solo admin gestisce i gestori"
  on public.gym_staff for all using (public.is_app_admin()) with check (public.is_app_admin());

drop policy if exists "Iscritto vede la propria iscrizione, gestore quelle della sua palestra" on public.gym_memberships;
create policy "Iscritto vede la propria iscrizione, gestore quelle della sua palestra"
  on public.gym_memberships for select using (user_id = auth.uid() or public.is_gym_staff(gym_id));
drop policy if exists "Solo admin inserisce iscrizioni a mano" on public.gym_memberships;
create policy "Solo admin inserisce iscrizioni a mano"
  on public.gym_memberships for insert with check (public.is_app_admin());
drop policy if exists "Il gestore aggiorna le iscrizioni della sua palestra" on public.gym_memberships;
create policy "Il gestore aggiorna le iscrizioni della sua palestra"
  on public.gym_memberships for update using (public.is_gym_staff(gym_id)) with check (public.is_gym_staff(gym_id));
drop policy if exists "Iscritto o gestore rimuove l'iscrizione" on public.gym_memberships;
create policy "Iscritto o gestore rimuove l'iscrizione"
  on public.gym_memberships for delete using (user_id = auth.uid() or public.is_gym_staff(gym_id));

-- Il gestore può cambiare solo piano/stato/date: non utente, palestra o codice tessera.
revoke update on public.gym_memberships from anon, authenticated;
grant update (plan_name, status, start_date, end_date) on public.gym_memberships to authenticated;

drop policy if exists "Ingressi visibili al gestore e all'interessato" on public.gym_checkins;
create policy "Ingressi visibili al gestore e all'interessato"
  on public.gym_checkins for select using (user_id = auth.uid() or public.is_gym_staff(gym_id));

drop policy if exists "Premio visibile a iscritti e gestori" on public.gym_prizes;
create policy "Premio visibile a iscritti e gestori"
  on public.gym_prizes for select using (public.is_gym_member(gym_id) or public.is_gym_staff(gym_id));
drop policy if exists "Solo admin gestisce i premi" on public.gym_prizes;
create policy "Solo admin gestisce i premi"
  on public.gym_prizes for all using (public.is_app_admin()) with check (public.is_app_admin());

-- ---------- Iscrizione con codice ----------
create or replace function public._join_gym(p_user uuid, p_code text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v_gym uuid;
begin
  select id into v_gym from public.gyms where active and upper(code) = upper(trim(p_code)) limit 1;
  if v_gym is null then return null; end if;
  insert into public.gym_memberships (gym_id, user_id) values (v_gym, p_user)
    on conflict (gym_id, user_id) do nothing;
  return v_gym;
end;
$$;
revoke all on function public._join_gym(uuid, text) from public, anon, authenticated;

-- Controllo del codice mentre l'utente si registra (anche senza account):
-- restituisce SOLO nome e logo, nient'altro.
create or replace function public.check_gym_code(p_code text)
returns table (id uuid, name text, logo_url text)
language sql stable security definer set search_path = public as $$
  select g.id, g.name, g.logo_url from public.gyms g
  where g.active and upper(g.code) = upper(trim(p_code)) limit 1;
$$;
grant execute on function public.check_gym_code(text) to anon, authenticated;

create or replace function public.join_gym_with_code(p_code text)
returns uuid language plpgsql security definer set search_path = public as $$
declare v uuid;
begin
  if auth.uid() is null then raise exception 'Devi essere autenticato'; end if;
  v := public._join_gym(auth.uid(), p_code);
  if v is null then raise exception 'Codice palestra non valido'; end if;
  return v;
end;
$$;
grant execute on function public.join_gym_with_code(text) to authenticated;

-- La registrazione ora legge anche l'eventuale codice palestra e iscrive subito.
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
  begin
    if coalesce(new.raw_user_meta_data->>'gym_code', '') <> '' then
      perform public._join_gym(new.id, new.raw_user_meta_data->>'gym_code');
    end if;
  exception when others then
    null; -- un codice sbagliato non deve mai bloccare la registrazione
  end;
  return new;
end;
$$ language plpgsql security definer set search_path = public;

-- ---------- Dashboard del gestore ----------
create or replace function public.gym_dashboard_stats(p_gym uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare r jsonb;
begin
  if not public.is_gym_staff(p_gym) then raise exception 'Non autorizzato'; end if;
  select jsonb_build_object(
    'totale',      count(*),
    'attivi',      count(*) filter (where public.gym_effective_status(status, end_date) = 'attivo'),
    'in_scadenza', count(*) filter (where public.gym_effective_status(status, end_date) = 'attivo'
                                     and end_date is not null and end_date <= public.rome_today() + 7),
    'scaduti',     count(*) filter (where public.gym_effective_status(status, end_date) = 'scaduto'),
    'in_attesa',   count(*) filter (where status = 'in_attesa'),
    'nuovi_7g',    count(*) filter (where joined_at > now() - interval '7 days')
  ) into r from public.gym_memberships where gym_id = p_gym;
  r := r || jsonb_build_object(
    'checkin_oggi', (select count(*) from public.gym_checkins
                     where gym_id = p_gym and (checked_in_at at time zone 'Europe/Rome')::date = public.rome_today()),
    'checkin_7g',   (select count(*) from public.gym_checkins
                     where gym_id = p_gym and checked_in_at > now() - interval '7 days')
  );
  return r;
end;
$$;
grant execute on function public.gym_dashboard_stats(uuid) to authenticated;

-- Verifica tessera/QR all'ingresso: registra il check-in solo se l'abbonamento è valido.
create or replace function public.gym_checkin(p_member_code text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare m record; v_state text;
begin
  select gm.id, gm.gym_id, gm.user_id, gm.plan_name, gm.status, gm.end_date, p.name as pname
    into m
    from public.gym_memberships gm
    left join public.profiles p on p.id = gm.user_id
   where gm.member_code = upper(trim(p_member_code)) limit 1;
  if not found or not public.is_gym_staff(m.gym_id) then
    return jsonb_build_object('ok', false, 'reason', 'non_trovata');
  end if;
  v_state := public.gym_effective_status(m.status, m.end_date);
  if v_state <> 'attivo' then
    return jsonb_build_object('ok', false, 'reason', v_state, 'name', m.pname, 'plan', m.plan_name, 'end_date', m.end_date);
  end if;
  insert into public.gym_checkins (gym_id, user_id, by_user) values (m.gym_id, m.user_id, auth.uid());
  return jsonb_build_object('ok', true, 'name', m.pname, 'plan', m.plan_name, 'end_date', m.end_date);
end;
$$;
grant execute on function public.gym_checkin(text) to authenticated;

-- ---------- Premio: countdown + estrazione ----------
-- Estrae un iscritto a caso tra quelli della palestra (esclusi gestori e admin).
create or replace function public._draw_gym_prize(p_prize uuid)
returns void language plpgsql security definer set search_path = public as $$
declare pr record; v_user uuid; v_name text;
begin
  select * into pr from public.gym_prizes where id = p_prize for update;
  if not found then return; end if;
  select gm.user_id into v_user
    from public.gym_memberships gm
   where gm.gym_id = pr.gym_id
     and not exists (select 1 from public.gym_staff s where s.gym_id = gm.gym_id and s.user_id = gm.user_id)
     and not exists (select 1 from public.profiles pa where pa.id = gm.user_id and pa.is_admin)
   order by random() limit 1;
  if v_user is null then return; end if;
  select coalesce(name, 'Iscritto') into v_name from public.profiles where id = v_user;
  update public.gym_prizes set winner_user_id = v_user, winner_name = v_name, drawn_at = now() where id = p_prize;
  insert into public.notifications (user_id, type, content)
  values (v_user, 'system', '🎉 Hai vinto: ' || pr.title || '! Controlla la tua tessera nella sezione La mia palestra.');
end;
$$;
revoke all on function public._draw_gym_prize(uuid) from public, anon, authenticated;

-- Stato del premio per la schermata (e per il countdown). Quando il tempo è
-- scaduto e il premio non è ancora stato assegnato, la prima persona che apre
-- l'app fa partire l'estrazione: non serve nessun lavoro programmato.
create or replace function public.get_gym_prize(p_gym uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pr record; parts integer;
begin
  if not (public.is_gym_member(p_gym) or public.is_gym_staff(p_gym)) then return null; end if;
  select * into pr from public.gym_prizes where gym_id = p_gym and active order by ends_at desc limit 1;
  if not found then return null; end if;
  if pr.winner_user_id is null and pr.drawn_at is null and pr.ends_at <= now() then
    perform public._draw_gym_prize(pr.id);
    select * into pr from public.gym_prizes where id = pr.id;
  end if;
  select count(*) into parts
    from public.gym_memberships gm
   where gm.gym_id = p_gym
     and not exists (select 1 from public.gym_staff s where s.gym_id = gm.gym_id and s.user_id = gm.user_id)
     and not exists (select 1 from public.profiles pa where pa.id = gm.user_id and pa.is_admin);
  return jsonb_build_object(
    'id', pr.id, 'title', pr.title, 'description', pr.description,
    'ends_at', pr.ends_at, 'now', now(),
    'drawn', pr.drawn_at is not null, 'winner_name', pr.winner_name,
    'i_am_winner', pr.winner_user_id is not null and pr.winner_user_id = auth.uid(),
    'participants', parts
  );
end;
$$;
grant execute on function public.get_gym_prize(uuid) to authenticated;

-- ---------- Solo admin: estrazione manuale, azzeramento, gestori ----------
create or replace function public.admin_draw_gym_prize(p_prize uuid)
returns jsonb language plpgsql security definer set search_path = public as $$
declare pr record;
begin
  if not public.is_app_admin() then raise exception 'Non autorizzato'; end if;
  update public.gym_prizes set winner_user_id = null, winner_name = null, drawn_at = null where id = p_prize;
  perform public._draw_gym_prize(p_prize);
  select * into pr from public.gym_prizes where id = p_prize;
  return jsonb_build_object('drawn', pr.drawn_at is not null, 'winner_name', pr.winner_name);
end;
$$;
grant execute on function public.admin_draw_gym_prize(uuid) to authenticated;

create or replace function public.admin_clear_gym_prize_winner(p_prize uuid)
returns void language plpgsql security definer set search_path = public as $$
begin
  if not public.is_app_admin() then raise exception 'Non autorizzato'; end if;
  update public.gym_prizes set winner_user_id = null, winner_name = null, drawn_at = null where id = p_prize;
end;
$$;
grant execute on function public.admin_clear_gym_prize_winner(uuid) to authenticated;

create or replace function public.admin_add_gym_staff(p_gym uuid, p_email text)
returns text language plpgsql security definer set search_path = public, auth as $$
declare v_user uuid; v_name text;
begin
  if not public.is_app_admin() then raise exception 'Non autorizzato'; end if;
  select id into v_user from auth.users where lower(email) = lower(trim(p_email)) limit 1;
  if v_user is null then raise exception 'Nessun utente registrato con questa email'; end if;
  insert into public.gym_staff (gym_id, user_id) values (p_gym, v_user) on conflict do nothing;
  select coalesce(name, p_email) into v_name from public.profiles where id = v_user;
  return v_name;
end;
$$;
grant execute on function public.admin_add_gym_staff(uuid, text) to authenticated;

create or replace function public.admin_list_gym_staff(p_gym uuid)
returns table (user_id uuid, email text, name text)
language plpgsql stable security definer set search_path = public, auth as $$
begin
  if not public.is_app_admin() then raise exception 'Non autorizzato'; end if;
  return query
    select s.user_id, u.email::text, p.name
      from public.gym_staff s
      join auth.users u on u.id = s.user_id
      left join public.profiles p on p.id = s.user_id
     where s.gym_id = p_gym;
end;
$$;
grant execute on function public.admin_list_gym_staff(uuid) to authenticated;

-- ---------- Logo palestre (bucket pubblico, caricabile solo dall'admin) ----------
insert into storage.buckets (id, name, public) values ('gym-logos', 'gym-logos', true) on conflict (id) do nothing;

drop policy if exists "Logo palestre leggibili da chiunque" on storage.objects;
create policy "Logo palestre leggibili da chiunque"
  on storage.objects for select using (bucket_id = 'gym-logos');
drop policy if exists "Solo admin carica logo palestre" on storage.objects;
create policy "Solo admin carica logo palestre"
  on storage.objects for insert with check (bucket_id = 'gym-logos' and public.is_app_admin());
drop policy if exists "Solo admin sostituisce logo palestre" on storage.objects;
create policy "Solo admin sostituisce logo palestre"
  on storage.objects for update using (bucket_id = 'gym-logos' and public.is_app_admin());
drop policy if exists "Solo admin elimina logo palestre" on storage.objects;
create policy "Solo admin elimina logo palestre"
  on storage.objects for delete using (bucket_id = 'gym-logos' and public.is_app_admin());

-- ---------- Dati iniziali: Greengym + countdown del 29 dicembre ----------
-- Il codice di registrazione (GREENGYM) e tutto il resto si cambiano dal
-- Pannello Admin -> "Palestre e premi". Il premio scade il 30/12/2026 alle
-- 00:00 ora italiana, cioè alla mezzanotte del 29 dicembre.
insert into public.gyms (name, code, logo_url, description)
select 'Greengym', 'GREENGYM', 'assets/greengym-logo.png', 'Palestra partner di Sweat'
where not exists (select 1 from public.gyms where upper(code) = 'GREENGYM');

insert into public.gym_prizes (gym_id, title, description, ends_at)
select g.id, 'Premio speciale', 'Il premio verrà svelato a breve!', timestamptz '2026-12-30 00:00:00+01'
from public.gyms g
where upper(g.code) = 'GREENGYM'
  and not exists (select 1 from public.gym_prizes p where p.gym_id = g.id);

-- ============================================================
-- IMPORTANTE — dopo aver eseguito questo file:
-- Per diventare TU l'amministratore dell'app, vai su Supabase ->
-- Table Editor -> tabella "profiles" -> trova la riga con la tua
-- email/il tuo nome -> imposta la colonna "is_admin" a true.
-- Solo chi ha is_admin = true vede il Pannello di Amministrazione.
-- ============================================================

-- ============================================================
-- PARTE 3 — Coach AI Pro, monitoraggio peso/performance, suggerimenti
-- ============================================================

-- ============================================================
-- SWEAT — schema v3 (migrazione additiva)
-- Aggiunge: Coach AI Pro (dati anagrafici/allenamento/alimentazione/
-- salute), monitoraggio peso e performance nel tempo, suggerimenti
-- degli utenti. Non cancella nulla di quello che hai già.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

-- ---------- Estensione profili: Coach AI Pro ----------
alter table public.profiles add column if not exists age integer;
alter table public.profiles add column if not exists height_cm numeric;
alter table public.profiles add column if not exists weight_kg numeric;
alter table public.profiles add column if not exists sex text; -- 'uomo' | 'donna'

alter table public.profiles add column if not exists primary_goal text; -- 'massa' | 'definizione' | 'mantenimento' | 'performance'

alter table public.profiles add column if not exists training_frequency text;
alter table public.profiles add column if not exists training_types text[]; -- es. {pesi,corsa}
alter table public.profiles add column if not exists equipment_access text; -- 'palestra_completa' | 'pesi_casa' | 'corpo_libero'
alter table public.profiles add column if not exists experience_level text; -- 'principiante' | 'intermedio' | 'avanzato'
alter table public.profiles add column if not exists training_constraints text;

alter table public.profiles add column if not exists food_likes text;
alter table public.profiles add column if not exists food_dislikes text;
alter table public.profiles add column if not exists wants_variety boolean default true;

alter table public.profiles add column if not exists wake_time text;
alter table public.profiles add column if not exists work_mode text; -- 'ufficio' | 'smart_working' | 'misto'

alter table public.profiles add column if not exists medical_conditions text; -- MAI inviato all'AI, solo per avviso cautelativo
alter table public.profiles add column if not exists supplements text;

alter table public.profiles add column if not exists is_premium boolean default false;

-- ---------- Monitoraggio peso nel tempo ----------
create table if not exists public.weight_logs (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  weight_kg numeric not null,
  log_date date not null default current_date,
  note text, -- es. "serata con alcol la sera prima"
  created_at timestamptz default now()
);
alter table public.weight_logs enable row level security;

drop policy if exists "Ognuno legge solo i propri log peso" on public.weight_logs;
create policy "Ognuno legge solo i propri log peso"
  on public.weight_logs for select using (auth.uid() = user_id);
drop policy if exists "Ognuno inserisce solo i propri log peso" on public.weight_logs;
create policy "Ognuno inserisce solo i propri log peso"
  on public.weight_logs for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno cancella solo i propri log peso" on public.weight_logs;
create policy "Ognuno cancella solo i propri log peso"
  on public.weight_logs for delete using (auth.uid() = user_id);

-- ---------- Monitoraggio performance in palestra nel tempo ----------
create table if not exists public.performance_logs (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  exercise text not null,
  weight_kg numeric,
  reps integer,
  sets integer,
  log_date date not null default current_date,
  created_at timestamptz default now()
);
alter table public.performance_logs enable row level security;

drop policy if exists "Ognuno legge solo le proprie performance" on public.performance_logs;
create policy "Ognuno legge solo le proprie performance"
  on public.performance_logs for select using (auth.uid() = user_id);
drop policy if exists "Ognuno inserisce solo le proprie performance" on public.performance_logs;
create policy "Ognuno inserisce solo le proprie performance"
  on public.performance_logs for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno cancella solo le proprie performance" on public.performance_logs;
create policy "Ognuno cancella solo le proprie performance"
  on public.performance_logs for delete using (auth.uid() = user_id);

-- ---------- Suggerimenti degli utenti ----------
create table if not exists public.suggestions (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete set null,
  author_name text,
  content text not null,
  status text default 'nuovo', -- 'nuovo' | 'letto'
  created_at timestamptz default now()
);
alter table public.suggestions enable row level security;

drop policy if exists "Un utente autenticato invia suggerimenti" on public.suggestions;
create policy "Un utente autenticato invia suggerimenti"
  on public.suggestions for insert with check (auth.uid() = user_id);
drop policy if exists "Solo gli admin leggono i suggerimenti" on public.suggestions;
create policy "Solo gli admin leggono i suggerimenti"
  on public.suggestions for select
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));
drop policy if exists "Solo gli admin aggiornano i suggerimenti" on public.suggestions;
create policy "Solo gli admin aggiornano i suggerimenti"
  on public.suggestions for update
  using (exists (select 1 from public.profiles where id = auth.uid() and is_admin = true));

-- ============================================================
-- PARTE 4 — commenti reali sui post
-- ============================================================

-- ============================================================
-- SWEAT — schema v4 (migrazione additiva)
-- Aggiunge: commenti reali sui post, con contatore automatico.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

alter table public.posts add column if not exists comments_count integer default 0;

create table if not exists public.comments (
  id uuid default gen_random_uuid() primary key,
  post_id uuid references public.posts(id) on delete cascade,
  author_id uuid references auth.users(id) on delete cascade,
  author_name text,
  content text not null,
  created_at timestamptz default now()
);
alter table public.comments enable row level security;

drop policy if exists "I commenti sono leggibili da chiunque sia autenticato" on public.comments;
create policy "I commenti sono leggibili da chiunque sia autenticato"
  on public.comments for select using (auth.role() = 'authenticated');

drop policy if exists "Ogni utente commenta a proprio nome" on public.comments;
create policy "Ogni utente commenta a proprio nome"
  on public.comments for insert with check (auth.uid() = author_id);

drop policy if exists "Ogni utente cancella solo i propri commenti" on public.comments;
create policy "Ogni utente cancella solo i propri commenti"
  on public.comments for delete using (auth.uid() = author_id);

-- Mantiene aggiornato il contatore commenti sui post, in automatico
create or replace function public.handle_comment_change()
returns trigger as $$
begin
  if (tg_op = 'INSERT') then
    update public.posts set comments_count = comments_count + 1 where id = new.post_id;
    return new;
  elsif (tg_op = 'DELETE') then
    update public.posts set comments_count = greatest(comments_count - 1, 0) where id = old.post_id;
    return old;
  end if;
  return null;
end;
$$ language plpgsql security definer;

drop trigger if exists on_comment_added on public.comments;
create trigger on_comment_added after insert on public.comments
  for each row execute procedure public.handle_comment_change();
drop trigger if exists on_comment_removed on public.comments;
create trigger on_comment_removed after delete on public.comments
  for each row execute procedure public.handle_comment_change();

-- Notifica automatica quando qualcuno commenta un tuo post
create or replace function public.handle_new_comment_notification()
returns trigger as $$
declare
  post_author uuid;
  commenter_name text;
begin
  select author_id into post_author from public.posts where id = new.post_id;
  if post_author is not null and post_author != new.author_id then
    select name into commenter_name from public.profiles where id = new.author_id;
    insert into public.notifications (user_id, type, content, related_id)
    values (post_author, 'comment', coalesce(commenter_name, 'Qualcuno') || ' ha commentato un tuo post', new.post_id);
  end if;
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_comment_notify on public.comments;
create trigger on_comment_notify after insert on public.comments
  for each row execute procedure public.handle_new_comment_notification();

-- ============================================================
-- PARTE 5 — follow, notifiche push, presenza, durata allenamento, Stripe
-- ============================================================

-- ============================================================
-- SWEAT — schema v5 (migrazione additiva)
-- Aggiunge: follow tra utenti, notifiche push (abbonamenti),
-- presenza "online ora", durata allenamento (per i record
-- personali reali), e i campi per i pagamenti Stripe.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

-- ---------- Follow tra utenti ----------
create table if not exists public.follows (
  follower_id uuid references auth.users(id) on delete cascade,
  following_id uuid references auth.users(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (follower_id, following_id)
);
alter table public.follows enable row level security;

drop policy if exists "I follow sono leggibili da chiunque sia autenticato" on public.follows;
create policy "I follow sono leggibili da chiunque sia autenticato"
  on public.follows for select using (auth.role() = 'authenticated');
drop policy if exists "Un utente segue a proprio nome" on public.follows;
create policy "Un utente segue a proprio nome"
  on public.follows for insert with check (auth.uid() = follower_id);
drop policy if exists "Un utente smette di seguire a proprio nome" on public.follows;
create policy "Un utente smette di seguire a proprio nome"
  on public.follows for delete using (auth.uid() = follower_id);

-- Notifica automatica quando qualcuno inizia a seguirti
create or replace function public.handle_new_follow_notification()
returns trigger as $$
declare
  follower_name text;
begin
  select name into follower_name from public.profiles where id = new.follower_id;
  insert into public.notifications (user_id, type, content, related_id)
  values (new.following_id, 'follow', coalesce(follower_name, 'Qualcuno') || ' ha iniziato a seguirti', new.follower_id);
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_follow_notify on public.follows;
create trigger on_follow_notify after insert on public.follows
  for each row execute procedure public.handle_new_follow_notification();

-- ---------- Notifiche push (abbonamenti del browser) ----------
create table if not exists public.push_subscriptions (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  endpoint text not null,
  p256dh text not null,
  auth_key text not null,
  created_at timestamptz default now(),
  unique(user_id, endpoint)
);
alter table public.push_subscriptions enable row level security;

drop policy if exists "Ognuno gestisce solo i propri abbonamenti push" on public.push_subscriptions;
create policy "Ognuno gestisce solo i propri abbonamenti push"
  on public.push_subscriptions for all
  using (auth.uid() = user_id) with check (auth.uid() = user_id);

-- ---------- Presenza "online ora" ----------
alter table public.profiles add column if not exists last_seen timestamptz;

-- ---------- Durata allenamento (per i record personali reali) ----------
alter table public.posts add column if not exists duration_min numeric;

-- ---------- Campi per i pagamenti Stripe ----------
alter table public.profiles add column if not exists stripe_customer_id text;
alter table public.profiles add column if not exists stripe_subscription_id text;
alter table public.profiles add column if not exists stripe_subscription_status text;

-- ============================================================
-- PARTE 6 — foto vere sui post e sul profilo
-- ============================================================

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

-- ============================================================
-- PARTE 7 — sfide 1 contro 1, riepilogo settimanale
-- ============================================================

-- ============================================================
-- SWEAT — schema v7 (migrazione additiva)
-- Aggiunge: sfide 1 contro 1 tra due utenti, i campi per
-- ricordarsi quando è stato inviato l'ultimo riepilogo
-- settimanale e l'ultima notifica "ci manchi", e la relativa
-- notifica automatica quando qualcuno ti lancia una sfida.
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

-- ---------- Sfide 1 contro 1 ----------
create table if not exists public.challenges_1v1 (
  id uuid default gen_random_uuid() primary key,
  challenger_id uuid references auth.users(id) on delete cascade,
  challenger_name text,
  opponent_id uuid references auth.users(id) on delete cascade,
  opponent_name text,
  goal_km numeric not null default 10,
  status text not null default 'pending', -- pending | active | declined | completed
  starts_at timestamptz default now(),
  ends_at timestamptz default (now() + interval '7 days'),
  created_at timestamptz default now()
);
alter table public.challenges_1v1 enable row level security;

drop policy if exists "Solo i due sfidanti leggono la sfida" on public.challenges_1v1;
create policy "Solo i due sfidanti leggono la sfida"
  on public.challenges_1v1 for select
  using (auth.uid() = challenger_id or auth.uid() = opponent_id);

drop policy if exists "Si lancia una sfida a proprio nome" on public.challenges_1v1;
create policy "Si lancia una sfida a proprio nome"
  on public.challenges_1v1 for insert
  with check (auth.uid() = challenger_id);

drop policy if exists "I due sfidanti aggiornano lo stato della sfida" on public.challenges_1v1;
create policy "I due sfidanti aggiornano lo stato della sfida"
  on public.challenges_1v1 for update
  using (auth.uid() = challenger_id or auth.uid() = opponent_id);

-- Notifica automatica all'avversario quando riceve una sfida
create or replace function public.handle_new_challenge_notification()
returns trigger as $$
begin
  insert into public.notifications (user_id, type, content, related_id)
  values (new.opponent_id, 'challenge', coalesce(new.challenger_name, 'Qualcuno') || ' ti ha lanciato una sfida: ' || new.goal_km || ' km in 7 giorni', new.id);
  return new;
end;
$$ language plpgsql security definer;

drop trigger if exists on_challenge_created on public.challenges_1v1;
create trigger on_challenge_created after insert on public.challenges_1v1
  for each row execute procedure public.handle_new_challenge_notification();

-- ---------- Riepilogo settimanale e notifiche "ci manchi" ----------
alter table public.profiles add column if not exists last_recap_sent timestamptz;
alter table public.profiles add column if not exists last_reengagement_sent timestamptz;

-- ============================================================
-- PARTE 8 — reazioni multiple ai post
-- ============================================================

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

-- ============================================================
-- PARTE 9 — Storie 24h
-- ============================================================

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

-- ============================================================
-- PARTE 10 — blocco utenti, hashtag, allenamenti completi, progressi mensili, foto/video nei DM, chat di gruppo, video nelle storie
-- ============================================================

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

-- ============================================================
-- PARTE 11 — archiviazione post, post salvati
-- ============================================================

-- ============================================================
-- SWEAT — schema v11 (migrazione additiva)
-- Aggiunge: archiviazione dei post (nascondere senza cancellare),
-- post salvati (il bottone "salva" ora funziona davvero).
-- Vai su Supabase -> SQL Editor -> New query -> incolla TUTTO
-- questo file -> Run. Va eseguito una volta sola.
-- ============================================================

-- ---------- Archiviazione post ----------
alter table public.posts add column if not exists archived boolean not null default false;

-- ---------- Post salvati ----------
create table if not exists public.saved_posts (
  user_id uuid references auth.users(id) on delete cascade,
  post_id uuid references public.posts(id) on delete cascade,
  created_at timestamptz default now(),
  primary key (user_id, post_id)
);
alter table public.saved_posts enable row level security;

drop policy if exists "Ognuno legge solo i propri post salvati" on public.saved_posts;
create policy "Ognuno legge solo i propri post salvati"
  on public.saved_posts for select using (auth.uid() = user_id);
drop policy if exists "Ognuno salva post a proprio nome" on public.saved_posts;
create policy "Ognuno salva post a proprio nome"
  on public.saved_posts for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno rimuove solo i propri post salvati" on public.saved_posts;
create policy "Ognuno rimuove solo i propri post salvati"
  on public.saved_posts for delete using (auth.uid() = user_id);

-- ============================================================
-- PARTE 12 — scheda allenamento editabile, piano alimentare editabile, diario pasti
-- ============================================================

-- ============================================================
-- SWEAT — schema v12 (migrazione additiva)
-- Aggiunge: scheda di allenamento editabile e persistente, piano
-- alimentare editabile e persistente, diario pasti giornaliero.
-- Non cancella nulla di quello che hai già.
-- Vai su Supabase -> SQL Editor -> New query -> incolla tutto -> Run.
-- ============================================================

-- ---------- Scheda di allenamento (piano settimanale editabile) ----------
create table if not exists public.training_plans (
  user_id uuid references auth.users(id) on delete cascade primary key,
  days jsonb not null default '[]'::jsonb,
  updated_at timestamptz default now()
);
alter table public.training_plans enable row level security;

drop policy if exists "Ognuno legge solo la propria scheda" on public.training_plans;
create policy "Ognuno legge solo la propria scheda"
  on public.training_plans for select using (auth.uid() = user_id);
drop policy if exists "Ognuno crea solo la propria scheda" on public.training_plans;
create policy "Ognuno crea solo la propria scheda"
  on public.training_plans for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno modifica solo la propria scheda" on public.training_plans;
create policy "Ognuno modifica solo la propria scheda"
  on public.training_plans for update using (auth.uid() = user_id);

-- ---------- Piano alimentare (editabile e persistente) ----------
create table if not exists public.diet_plans (
  user_id uuid references auth.users(id) on delete cascade primary key,
  calorie_target numeric,
  days jsonb not null default '[]'::jsonb,
  updated_at timestamptz default now()
);
alter table public.diet_plans enable row level security;

drop policy if exists "Ognuno legge solo il proprio piano alimentare" on public.diet_plans;
create policy "Ognuno legge solo il proprio piano alimentare"
  on public.diet_plans for select using (auth.uid() = user_id);
drop policy if exists "Ognuno crea solo il proprio piano alimentare" on public.diet_plans;
create policy "Ognuno crea solo il proprio piano alimentare"
  on public.diet_plans for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno modifica solo il proprio piano alimentare" on public.diet_plans;
create policy "Ognuno modifica solo il proprio piano alimentare"
  on public.diet_plans for update using (auth.uid() = user_id);

-- ---------- Diario pasti giornaliero ----------
create table if not exists public.meal_logs (
  id uuid default gen_random_uuid() primary key,
  user_id uuid references auth.users(id) on delete cascade,
  log_date date not null default current_date,
  meal_name text not null,
  description text not null,
  created_at timestamptz default now()
);
alter table public.meal_logs enable row level security;

drop policy if exists "Ognuno legge solo il proprio diario pasti" on public.meal_logs;
create policy "Ognuno legge solo il proprio diario pasti"
  on public.meal_logs for select using (auth.uid() = user_id);
drop policy if exists "Ognuno inserisce solo nel proprio diario pasti" on public.meal_logs;
create policy "Ognuno inserisce solo nel proprio diario pasti"
  on public.meal_logs for insert with check (auth.uid() = user_id);
drop policy if exists "Ognuno cancella solo dal proprio diario pasti" on public.meal_logs;
create policy "Ognuno cancella solo dal proprio diario pasti"
  on public.meal_logs for delete using (auth.uid() = user_id);

-- ============================================================
-- IMPORTANTE — dopo aver eseguito questo file:
-- Per diventare TU l'amministratore dell'app, vai su Supabase ->
-- Table Editor -> tabella "profiles" -> trova la riga con la tua
-- email/il tuo nome -> imposta la colonna "is_admin" a true.
-- Solo chi ha is_admin = true vede il Pannello di Amministrazione.
-- ============================================================
