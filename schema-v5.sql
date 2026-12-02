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
