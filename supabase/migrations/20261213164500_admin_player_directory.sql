insert into public.profiles (id, display_name, created_at)
select
  id,
  coalesce(
    raw_user_meta_data ->> 'display_name',
    raw_user_meta_data ->> 'full_name',
    raw_user_meta_data ->> 'name'
  ),
  created_at
from auth.users
on conflict (id) do update
  set display_name = coalesce(public.profiles.display_name, excluded.display_name);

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
on conflict (id) do update
  set email = coalesce(excluded.email, public.private_profiles.email),
      mobile_number = coalesce(excluded.mobile_number, public.private_profiles.mobile_number),
      role = case
        when excluded.role = 'admin' then 'admin'
        else public.private_profiles.role
      end;
