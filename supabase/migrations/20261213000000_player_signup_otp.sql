alter table public.private_profiles alter column email drop not null;
alter table public.private_profiles add column if not exists date_of_birth date;
alter table public.private_profiles add column if not exists player_uid text;
alter table public.private_profiles add column if not exists player_level integer
  check (player_level is null or player_level between 1 and 1000);
alter table public.private_profiles add column if not exists mobile_number text;

create or replace function public.is_arena_phone_verified()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (
    select 1
    from auth.users
    where id = (select auth.uid())
      and phone is not null
      and phone_confirmed_at is not null
  );
$$;

revoke all on function public.is_arena_phone_verified() from public;
grant execute on function public.is_arena_phone_verified() to authenticated;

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
    and new.email_confirmed_at is not null;

  insert into public.profiles (id, display_name)
  values (
    new.id,
    coalesce(
      new.raw_user_meta_data ->> 'display_name',
      new.raw_user_meta_data ->> 'full_name',
      new.raw_user_meta_data ->> 'name'
    )
  )
  on conflict (id) do update
    set display_name = coalesce(public.profiles.display_name, excluded.display_name);

  insert into public.private_profiles (id, email, role, mobile_number)
  values (
    new.id,
    nullif(new.email, ''),
    case when v_is_designated_admin then 'admin' else 'player' end,
    case when new.phone_confirmed_at is not null then nullif(new.phone, '') else null end
  )
  on conflict (id) do update
    set email = excluded.email,
        mobile_number = coalesce(excluded.mobile_number, public.private_profiles.mobile_number),
        role = case when v_is_designated_admin then 'admin' else public.private_profiles.role end;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created_arena_profile on auth.users;
drop trigger if exists on_auth_user_updated_arena_profile on auth.users;
create trigger on_auth_user_created_arena_profile
after insert on auth.users
for each row execute function public.create_arena_profile();
create trigger on_auth_user_updated_arena_profile
after update of email, phone, phone_confirmed_at, email_confirmed_at, raw_app_meta_data on auth.users
for each row execute function public.create_arena_profile();

insert into public.profiles (id, display_name)
select
  id,
  coalesce(
    raw_user_meta_data ->> 'display_name',
    raw_user_meta_data ->> 'full_name',
    raw_user_meta_data ->> 'name'
  )
from auth.users
where phone_confirmed_at is not null
   or email_confirmed_at is not null
on conflict (id) do nothing;

insert into public.private_profiles (id, email, role, mobile_number)
select
  id,
  nullif(email, ''),
  case
    when lower(coalesce(email, '')) = lower('ghans7137@gmail.com')
      and email_confirmed_at is not null then 'admin'
    else 'player'
  end,
  case when phone_confirmed_at is not null then nullif(phone, '') else null end
from auth.users
where phone_confirmed_at is not null
   or email_confirmed_at is not null
on conflict (id) do update
  set email = coalesce(excluded.email, public.private_profiles.email),
      mobile_number = coalesce(excluded.mobile_number, public.private_profiles.mobile_number),
      role = case
        when excluded.role = 'admin' then 'admin'
        else public.private_profiles.role
      end;

drop policy if exists "Users update own verified player details" on public.private_profiles;
create policy "Users update own verified player details" on public.private_profiles
for update to authenticated
using (id = (select auth.uid()) and (select public.is_arena_phone_verified()))
with check (id = (select auth.uid()) and (select public.is_arena_phone_verified()));

grant update (date_of_birth, player_uid, player_level)
on public.private_profiles to authenticated;
