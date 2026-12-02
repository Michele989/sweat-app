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
