create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users (id) on delete cascade,
  username text unique,
  display_name text,
  avatar_url text,
  favorite_game text,
  region text,
  bio text not null default '',
  rating integer not null default 1000 check (rating >= 0),
  wins integer not null default 0 check (wins >= 0),
  public_profile boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

alter table public.profiles add column if not exists notifications boolean not null default true;
alter table public.profiles add column if not exists arcade_best integer not null default 0 check (arcade_best >= 0);

create table if not exists public.private_profiles (
  id uuid primary key references public.profiles (id) on delete cascade,
  email text not null,
  role text not null default 'player' check (role in ('player', 'admin')),
  created_at timestamptz not null default now()
);

create or replace function public.is_arena_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from public.private_profiles
    where id = (select auth.uid())
      and role = 'admin'
  );
$$;

revoke all on function public.is_arena_admin() from public;
grant execute on function public.is_arena_admin() to anon, authenticated;

create or replace function public.protect_profile_role()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.role is distinct from old.role
    and current_user in ('anon', 'authenticated') then
    raise exception 'Profile roles can only be changed by a trusted server.';
  end if;
  return new;
end;
$$;

drop trigger if exists protect_profile_role on public.private_profiles;
create trigger protect_profile_role
before update on public.private_profiles
for each row execute function public.protect_profile_role();

create or replace function public.create_arena_profile()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_is_designated_admin boolean;
begin
  v_is_designated_admin :=
    lower(coalesce(new.email, '')) = lower('ghans7137@gmail.com')
    and (
      new.raw_app_meta_data ->> 'provider' = 'google'
      or (
        new.raw_app_meta_data ->> 'provider' = 'email'
        and new.email_confirmed_at is not null
      )
    );

  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(new.raw_user_meta_data ->> 'full_name', new.raw_user_meta_data ->> 'name')
  )
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name);

  insert into public.private_profiles (id, email, role)
  values (
    new.id,
    new.email,
    case when v_is_designated_admin then 'admin' else 'player' end
  )
  on conflict (id) do update
    set email = excluded.email,
        role = case when v_is_designated_admin then 'admin' else public.private_profiles.role end;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_arena_profile on auth.users;
create trigger on_auth_user_created_arena_profile
after insert or update of email_confirmed_at, email, raw_app_meta_data on auth.users
for each row execute function public.create_arena_profile();

insert into public.profiles (id, display_name)
select
  id,
  coalesce(raw_user_meta_data ->> 'full_name', raw_user_meta_data ->> 'name')
from auth.users
where email is not null
  and (
    raw_app_meta_data ->> 'provider' = 'google'
    or (raw_app_meta_data ->> 'provider' = 'email' and email_confirmed_at is not null)
  )
on conflict (id) do nothing;

insert into public.private_profiles (id, email, role)
select
  id,
  email,
  case
    when lower(email) = lower('ghans7137@gmail.com')
      and (
        raw_app_meta_data ->> 'provider' = 'google'
        or (raw_app_meta_data ->> 'provider' = 'email' and email_confirmed_at is not null)
      ) then 'admin'
    else 'player'
  end
from auth.users
where email is not null
  and (
    raw_app_meta_data ->> 'provider' = 'google'
    or (raw_app_meta_data ->> 'provider' = 'email' and email_confirmed_at is not null)
  )
on conflict (id) do update
  set email = excluded.email,
      role = case
        when lower(excluded.email) = lower('ghans7137@gmail.com')
          and excluded.role = 'admin' then 'admin'
        else public.private_profiles.role
      end;

create or replace view public.leaderboard
with (security_invoker = true)
as
select id, username, display_name, avatar_url, favorite_game, region, rating, wins
from public.profiles
where public_profile;

grant select on public.leaderboard to anon, authenticated;

create table if not exists public.tournaments (
  id uuid primary key default gen_random_uuid(),
  name text not null,
  game text not null,
  mode text not null,
  status text not null default 'upcoming' check (status in ('upcoming', 'live', 'complete', 'cancelled')),
  starts_at timestamptz not null,
  capacity integer not null check (capacity between 2 and 512),
  prize_arc integer not null default 0 check (prize_arc >= 0),
  platform text not null default 'PC',
  region text not null default 'Global',
  format text not null default 'Single elimination',
  description text not null default '',
  rules text not null default '',
  organizer text not null default 'Arena Community',
  winner text,
  created_by uuid references public.profiles (id) on delete set null,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.tournament_registrations (
  id uuid primary key default gen_random_uuid(),
  tournament_id uuid not null references public.tournaments (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  team_name text not null default '',
  created_at timestamptz not null default now(),
  unique (tournament_id, user_id)
);

create or replace view public.tournament_stats
with (security_invoker = false)
as
select t.id as tournament_id, count(r.user_id)::integer as players
from public.tournaments t
left join public.tournament_registrations r on r.tournament_id = t.id
group by t.id;

grant select on public.tournament_stats to anon, authenticated;

create or replace function public.register_for_tournament(p_tournament_id uuid, p_team_name text default '')
returns public.tournament_registrations
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_tournament public.tournaments%rowtype;
  v_registration public.tournament_registrations%rowtype;
begin
  if v_user_id is null then
    raise exception 'Sign in to register for a tournament.';
  end if;

  select * into v_tournament
  from public.tournaments
  where id = p_tournament_id
  for update;

  if not found or v_tournament.status not in ('upcoming', 'live') then
    raise exception 'This tournament is not accepting registrations.';
  end if;

  if (select count(*) from public.tournament_registrations where tournament_id = p_tournament_id) >= v_tournament.capacity then
    raise exception 'This tournament is full.';
  end if;

  insert into public.tournament_registrations (tournament_id, user_id, team_name)
  values (p_tournament_id, v_user_id, coalesce(p_team_name, ''))
  returning * into v_registration;

  return v_registration;
end;
$$;

revoke all on function public.register_for_tournament(uuid, text) from public;
grant execute on function public.register_for_tournament(uuid, text) to authenticated;

create table if not exists public.teams (
  id uuid primary key default gen_random_uuid(),
  name text not null unique,
  tag text not null,
  game text not null,
  description text not null default '',
  created_by uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.team_members (
  team_id uuid not null references public.teams (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (team_id, user_id)
);

create unique index if not exists one_team_per_user_idx on public.team_members (user_id);

create or replace function public.create_arena_team(p_name text, p_tag text, p_game text, p_description text)
returns public.teams
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_team public.teams%rowtype;
begin
  if v_user_id is null then
    raise exception 'Sign in to create a team.';
  end if;
  if length(trim(coalesce(p_name, ''))) not between 2 and 28
    or length(trim(coalesce(p_tag, ''))) not between 2 and 5
    or p_tag !~ '^[A-Za-z0-9]+$'
    or length(trim(coalesce(p_game, ''))) = 0 then
    raise exception 'Enter a valid team name, tag, and game.';
  end if;
  if exists (select 1 from public.team_members where user_id = v_user_id) then
    raise exception 'Leave your current team before creating another.';
  end if;
  insert into public.teams (name, tag, game, description, created_by)
  values (trim(p_name), upper(trim(p_tag)), trim(p_game), coalesce(trim(p_description), ''), v_user_id)
  returning * into v_team;
  insert into public.team_members (team_id, user_id) values (v_team.id, v_user_id);
  return v_team;
end;
$$;

revoke all on function public.create_arena_team(text, text, text, text) from public;
grant execute on function public.create_arena_team(text, text, text, text) to authenticated;

create table if not exists public.practice_lobbies (
  id uuid primary key default gen_random_uuid(),
  game text not null check (game in ('BGMI', 'Free Fire')),
  name text not null,
  mode text not null,
  map text not null,
  region text not null,
  capacity integer not null check (capacity in (2, 4)),
  starts_at timestamptz not null,
  host_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now()
);

create table if not exists public.lobby_members (
  lobby_id uuid not null references public.practice_lobbies (id) on delete cascade,
  user_id uuid not null references public.profiles (id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (lobby_id, user_id)
);

create or replace view public.practice_lobby_stats
with (security_invoker = false)
as
select l.id as lobby_id, count(m.user_id)::integer as players
from public.practice_lobbies l
left join public.lobby_members m on m.lobby_id = l.id
group by l.id;

grant select on public.practice_lobby_stats to anon, authenticated;

create or replace function public.join_practice_lobby(p_lobby_id uuid)
returns public.lobby_members
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_lobby public.practice_lobbies%rowtype;
  v_membership public.lobby_members%rowtype;
begin
  if v_user_id is null then
    raise exception 'Sign in to join a practice lobby.';
  end if;

  select * into v_lobby
  from public.practice_lobbies
  where id = p_lobby_id
  for update;

  if not found or v_lobby.starts_at <= now() then
    raise exception 'This practice lobby is no longer available.';
  end if;

  if (select count(*) from public.lobby_members where lobby_id = p_lobby_id) >= v_lobby.capacity then
    raise exception 'This practice lobby is full.';
  end if;

  insert into public.lobby_members (lobby_id, user_id)
  values (p_lobby_id, v_user_id)
  returning * into v_membership;

  return v_membership;
end;
$$;

revoke all on function public.join_practice_lobby(uuid) from public;
grant execute on function public.join_practice_lobby(uuid) to authenticated;

create or replace function public.create_practice_lobby(
  p_game text, p_name text, p_mode text, p_map text, p_region text, p_capacity integer, p_starts_at timestamptz
)
returns public.practice_lobbies
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_lobby public.practice_lobbies%rowtype;
begin
  if v_user_id is null or not public.is_arena_admin() then
    raise exception 'Admin access is required to create a practice lobby.';
  end if;
  if p_game not in ('BGMI', 'Free Fire')
    or p_capacity not in (2, 4)
    or p_starts_at <= now()
    or length(trim(coalesce(p_name, ''))) not between 1 and 40 then
    raise exception 'Enter valid lobby details and choose a future start time.';
  end if;
  insert into public.practice_lobbies (game, name, mode, map, region, capacity, starts_at, host_id)
  values (p_game, trim(p_name), trim(p_mode), trim(p_map), trim(p_region), p_capacity, p_starts_at, v_user_id)
  returning * into v_lobby;
  insert into public.lobby_members (lobby_id, user_id) values (v_lobby.id, v_user_id);
  return v_lobby;
end;
$$;

revoke all on function public.create_practice_lobby(text, text, text, text, text, integer, timestamptz) from public;
grant execute on function public.create_practice_lobby(text, text, text, text, text, integer, timestamptz) to authenticated;

create table if not exists public.matches (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  event text not null,
  opponent text not null,
  game text not null,
  played_at date not null default current_date,
  result text not null check (result in ('win', 'loss', 'draw')),
  score text not null,
  status text not null default 'pending' check (status in ('pending', 'verified', 'rejected')),
  reviewed_by uuid references public.profiles (id) on delete set null,
  reviewed_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.wallet_transactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  amount integer not null check (amount > 0),
  description text not null,
  source text not null,
  idempotency_key text unique,
  created_at timestamptz not null default now()
);

create table if not exists public.reward_catalog (
  reward_key text primary key check (reward_key in ('daily-login', 'profile-ready', 'community-voice')),
  amount_arc integer not null check (amount_arc between 0 and 1000),
  updated_at timestamptz not null default now(),
  updated_by uuid references public.profiles (id) on delete set null
);

insert into public.reward_catalog (reward_key, amount_arc)
values ('daily-login', 50), ('profile-ready', 100), ('community-voice', 25)
on conflict (reward_key) do nothing;

create or replace function public.claim_arena_reward(p_reward_key text)
returns public.wallet_transactions
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_user_id uuid := auth.uid();
  v_amount integer;
  v_idempotency_key text;
  v_transaction public.wallet_transactions%rowtype;
begin
  if v_user_id is null then
    raise exception 'Sign in to claim rewards.';
  end if;
  if p_reward_key not in ('daily-login', 'profile-ready') then
    raise exception 'This reward is not currently available.';
  end if;
  if p_reward_key = 'profile-ready' and not exists (
    select 1 from public.profiles
    where id = v_user_id
      and nullif(trim(coalesce(bio, '')), '') is not null
      and nullif(trim(coalesce(favorite_game, '')), '') is not null
  ) then
    raise exception 'Complete your player profile before claiming this reward.';
  end if;
  select amount_arc into v_amount from public.reward_catalog where reward_key = p_reward_key;
  if v_amount is null or v_amount = 0 then
    raise exception 'This reward is not available right now.';
  end if;
  v_idempotency_key := p_reward_key || ':' || v_user_id::text || ':' ||
    case when p_reward_key = 'daily-login' then current_date::text else 'once' end;
  insert into public.wallet_transactions (user_id, amount, description, source, idempotency_key)
  values (v_user_id, v_amount, p_reward_key, p_reward_key, v_idempotency_key)
  on conflict (idempotency_key) do nothing
  returning * into v_transaction;
  if not found then
    raise exception 'This reward has already been claimed.';
  end if;
  return v_transaction;
end;
$$;

revoke all on function public.claim_arena_reward(text) from public;
grant execute on function public.claim_arena_reward(text) to authenticated;

create or replace view public.wallet_balances
with (security_invoker = true)
as
select
  p.id as user_id,
  coalesce(sum(t.amount), 0)::bigint as balance_arc
from public.private_profiles p
left join public.wallet_transactions t on t.user_id = p.id
group by p.id;

grant select on public.wallet_balances to authenticated;

create table if not exists public.announcements (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  body text not null,
  published_at timestamptz not null default now(),
  created_by uuid references public.profiles (id) on delete set null
);

create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.profiles (id) on delete cascade,
  category text not null,
  target text not null default 'Community',
  details text not null,
  status text not null default 'open' check (status in ('open', 'resolved')),
  resolved_by uuid references public.profiles (id) on delete set null,
  resolved_at timestamptz,
  created_at timestamptz not null default now()
);

create table if not exists public.user_moderation (
  user_id uuid primary key references public.profiles (id) on delete cascade,
  muted boolean not null default false,
  reason text not null default '',
  updated_by uuid not null references public.profiles (id),
  updated_at timestamptz not null default now()
);

alter table public.profiles enable row level security;
alter table public.private_profiles enable row level security;
alter table public.tournaments enable row level security;
alter table public.tournament_registrations enable row level security;
alter table public.teams enable row level security;
alter table public.team_members enable row level security;
alter table public.practice_lobbies enable row level security;
alter table public.lobby_members enable row level security;
alter table public.matches enable row level security;
alter table public.wallet_transactions enable row level security;
alter table public.announcements enable row level security;
alter table public.reports enable row level security;
alter table public.reward_catalog enable row level security;
alter table public.user_moderation enable row level security;

drop policy if exists "Public profiles are visible" on public.profiles;
create policy "Public profiles are visible" on public.profiles
for select using (public_profile or id = (select auth.uid()) or (select public.is_arena_admin()));
drop policy if exists "Users update their own profile" on public.profiles;
create policy "Users update their own profile" on public.profiles
for update to authenticated using (id = (select auth.uid()))
with check (id = (select auth.uid()));

drop policy if exists "Users and admins see private profiles" on public.private_profiles;
create policy "Users and admins see private profiles" on public.private_profiles
for select to authenticated using (id = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Tournaments are visible" on public.tournaments;
create policy "Tournaments are visible" on public.tournaments
for select using (true);
drop policy if exists "Admins manage tournaments" on public.tournaments;
create policy "Admins manage tournaments" on public.tournaments
for all to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Users see their registrations" on public.tournament_registrations;
create policy "Users see their registrations" on public.tournament_registrations
for select to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Teams are visible" on public.teams;
create policy "Teams are visible" on public.teams
for select using (true);
drop policy if exists "Users create teams" on public.teams;
create policy "Users create teams" on public.teams
for insert to authenticated with check (created_by = (select auth.uid()));
drop policy if exists "Owners and admins update teams" on public.teams;
create policy "Owners and admins update teams" on public.teams
for update to authenticated using (created_by = (select auth.uid()) or (select public.is_arena_admin()))
with check (created_by = (select auth.uid()) or (select public.is_arena_admin()));
drop policy if exists "Owners and admins delete teams" on public.teams;
create policy "Owners and admins delete teams" on public.teams
for delete to authenticated using (created_by = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Team membership is visible" on public.team_members;
create policy "Team membership is visible" on public.team_members
for select using (true);
drop policy if exists "Users join teams as themselves" on public.team_members;
create policy "Users join teams as themselves" on public.team_members
for insert to authenticated with check (user_id = (select auth.uid()));
drop policy if exists "Users or admins remove team members" on public.team_members;
create policy "Users or admins remove team members" on public.team_members
for delete to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Practice lobbies are visible" on public.practice_lobbies;
create policy "Practice lobbies are visible" on public.practice_lobbies
for select using (true);
drop policy if exists "Admins manage practice lobbies" on public.practice_lobbies;
create policy "Admins manage practice lobbies" on public.practice_lobbies
for all to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Lobby membership is visible" on public.lobby_members;
create policy "Lobby membership is visible" on public.lobby_members
for select to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));
drop policy if exists "Users join as themselves" on public.lobby_members;
drop policy if exists "Users leave or admins remove members" on public.lobby_members;
create policy "Users leave or admins remove members" on public.lobby_members
for delete to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Users see verified or own matches" on public.matches;
create policy "Users see verified or own matches" on public.matches
for select to authenticated using (status = 'verified' or user_id = (select auth.uid()) or (select public.is_arena_admin()));
drop policy if exists "Users submit their own pending matches" on public.matches;
drop policy if exists "Admins add verified matches" on public.matches;
create policy "Admins add verified matches" on public.matches
for insert to authenticated
with check (
  (select public.is_arena_admin())
  and status = 'verified'
  and reviewed_by = (select auth.uid())
  and reviewed_at is not null
);
drop policy if exists "Admins review matches" on public.matches;
create policy "Admins review matches" on public.matches
for update to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Users see their wallet ledger" on public.wallet_transactions;
create policy "Users see their wallet ledger" on public.wallet_transactions
for select to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));

drop policy if exists "Announcements are visible" on public.announcements;
create policy "Announcements are visible" on public.announcements
for select using (true);
drop policy if exists "Admins manage announcements" on public.announcements;
create policy "Admins manage announcements" on public.announcements
for all to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Users see their reports" on public.reports;
create policy "Users see their reports" on public.reports
for select to authenticated using (user_id = (select auth.uid()) or (select public.is_arena_admin()));
drop policy if exists "Users submit their own reports" on public.reports;
create policy "Users submit their own reports" on public.reports
for insert to authenticated
with check (
  user_id = (select auth.uid())
  and status = 'open'
  and resolved_by is null
  and resolved_at is null
);
drop policy if exists "Admins resolve reports" on public.reports;
create policy "Admins resolve reports" on public.reports
for update to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Reward catalog is visible" on public.reward_catalog;
create policy "Reward catalog is visible" on public.reward_catalog
for select using (true);
drop policy if exists "Admins manage reward catalog" on public.reward_catalog;
create policy "Admins manage reward catalog" on public.reward_catalog
for all to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

drop policy if exists "Admins manage user moderation" on public.user_moderation;
create policy "Admins manage user moderation" on public.user_moderation
for all to authenticated using ((select public.is_arena_admin()))
with check ((select public.is_arena_admin()));

create index if not exists tournament_registrations_user_id_idx on public.tournament_registrations (user_id);
create index if not exists team_members_user_id_idx on public.team_members (user_id);
create index if not exists lobby_members_user_id_idx on public.lobby_members (user_id);
create index if not exists matches_user_date_idx on public.matches (user_id, played_at desc);
create index if not exists wallet_transactions_user_date_idx on public.wallet_transactions (user_id, created_at desc);
create index if not exists reports_user_date_idx on public.reports (user_id, created_at desc);

revoke all on public.profiles from anon;
grant select on public.profiles to anon, authenticated;
revoke update on public.profiles from authenticated;
grant update (username, display_name, avatar_url, favorite_game, region, bio, public_profile, notifications, arcade_best)
on public.profiles to authenticated;

revoke all on public.private_profiles from anon, authenticated;
grant select on public.private_profiles to authenticated;

grant select on public.tournaments to anon, authenticated;
grant insert, update, delete on public.tournaments to authenticated;

revoke all on public.tournament_registrations from anon, authenticated;
grant select on public.tournament_registrations to authenticated;

grant select on public.teams to anon, authenticated;
grant insert, update, delete on public.teams to authenticated;
grant select, insert, delete on public.team_members to authenticated;

grant select on public.practice_lobbies to anon, authenticated;
grant insert, update, delete on public.practice_lobbies to authenticated;

revoke all on public.lobby_members from anon, authenticated;
grant select, delete on public.lobby_members to authenticated;

grant select, insert, update on public.matches to authenticated;

revoke all on public.wallet_transactions from anon, authenticated;
grant select on public.wallet_transactions to authenticated;

grant select on public.announcements to anon, authenticated;
grant insert, update, delete on public.announcements to authenticated;

grant select, insert, update on public.reports to authenticated;
grant select, insert, update, delete on public.reward_catalog to authenticated;
grant select, insert, update, delete on public.user_moderation to authenticated;
