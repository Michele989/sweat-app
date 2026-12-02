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
