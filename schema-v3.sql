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
