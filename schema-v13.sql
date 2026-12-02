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
