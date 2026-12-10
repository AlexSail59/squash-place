-- Run once in a dedicated Supabase project. No player data is publicly readable.
begin;
create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;
create schema if not exists squash_private;
revoke all on schema squash_private from public, anon, authenticated;
create table squash_private.players (
 id text primary key, name text not null, avatar text not null default '🙂', admin boolean not null default false,
 pin_hash text not null, failures integer not null default 0, locked_until timestamptz
);
create unique index players_name on squash_private.players(lower(name));
create table squash_private.tokens(token_hash text primary key,player_id text not null references squash_private.players(id),expires timestamptz not null);
create table squash_private.store(id integer primary key check(id=1), data jsonb not null);
insert into squash_private.store values(1,'{"version":0,"players":[],"sessions":[],"matches":[]}');

create function squash_private.identity(p_token text) returns squash_private.players language sql security definer set search_path='' as $$
 select p.* from squash_private.tokens t join squash_private.players p on p.id=t.player_id
 where t.token_hash=encode(extensions.digest(p_token,'sha256'),'hex') and t.expires>now()
$$;
create function public.sp_login(p_name text,p_pin text) returns text language plpgsql security definer set search_path='' as $$
declare p squash_private.players; secret text;
begin
 select * into p from squash_private.players where lower(name)=lower(trim(p_name)) for update;
 if p.id is null then perform extensions.crypt(left(p_pin,12),extensions.gen_salt('bf',10)); return null; end if;
 if p.locked_until>now() then return null; end if;
 if p_pin is null or p_pin!~'^[0-9]{6,12}$' or p.pin_hash<>extensions.crypt(p_pin,p.pin_hash) then
  update squash_private.players set failures=failures+1,locked_until=case when failures>=4 then now()+interval '15 minutes' else null end where id=p.id;
  return null;
 end if;
 update squash_private.players set failures=0,locked_until=null where id=p.id;
 secret=encode(extensions.gen_random_bytes(32),'hex');
 delete from squash_private.tokens where expires<now();
 insert into squash_private.tokens values(encode(extensions.digest(secret,'sha256'),'hex'),p.id,now()+interval '7 days');
 return secret;
end $$;
create function public.sp_read(p_token text) returns jsonb language plpgsql security definer set search_path='' as $$
declare p squash_private.players; data jsonb; profiles jsonb;
begin
 p=squash_private.identity(p_token); if p.id is null then raise exception 'Войдите снова'; end if;
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'avatar',avatar,'admin',admin) order by admin desc,name),'[]') into profiles from squash_private.players;
 select s.data into data from squash_private.store s where id=1;
 return jsonb_build_object('state',jsonb_set(data,'{players}',profiles),'player',jsonb_build_object('id',p.id,'name',p.name,'avatar',p.avatar,'admin',p.admin));
end $$;
create function public.sp_write(p_token text,p_version integer,p_state jsonb) returns void language plpgsql security definer set search_path='' as $$
declare p squash_private.players; old jsonb; item jsonb; previous jsonb; g jsonb; a int; b int; wa int; wb int; profile jsonb;
begin
 p=squash_private.identity(p_token); if p.id is null then raise exception 'Войдите снова'; end if;
 select data into old from squash_private.store where id=1 for update;
 if p_version is null or (old->>'version')::int<>p_version then raise exception 'Счёт обновлён другим игроком. Проверьте результат и повторите ввод'; end if;
 if jsonb_typeof(p_state->'sessions') is distinct from 'array' or jsonb_typeof(p_state->'matches') is distinct from 'array' or jsonb_typeof(p_state->'players') is distinct from 'array' then raise exception 'Неверный формат'; end if;
 if pg_column_size(p_state)>5000000 then raise exception 'Превышен размер истории'; end if;
 if exists(select 1 from jsonb_array_elements(p_state->'matches') x group by x->>'id' having count(*)>1) or exists(select 1 from jsonb_array_elements(p_state->'sessions') x group by x->>'id' having count(*)>1) then raise exception 'Повтор идентификатора'; end if;
 -- Both old and new versions must belong to the caller when changing any match/session.
 if not p.admin then
  for item in select value from jsonb_array_elements(old->'matches') loop
   select value into previous from jsonb_array_elements(p_state->'matches') where value->>'id'=item->>'id';
   if item is distinct from previous and not (item->'players' ? p.id) then raise exception 'Можно изменять только свои матчи'; end if;
  end loop;
  for item in select value from jsonb_array_elements(p_state->'matches') loop
   select value into previous from jsonb_array_elements(old->'matches') where value->>'id'=item->>'id';
   if item is distinct from previous and not (item->'players' ? p.id) then raise exception 'Можно изменять только свои матчи'; end if;
   if previous is not null and (item->'players'<>previous->'players' or item->>'session'<>previous->>'session') then raise exception 'Участников матча изменяет администратор'; end if;
  end loop;
  for item in select value from jsonb_array_elements(old->'sessions') loop
   select value into previous from jsonb_array_elements(p_state->'sessions') where value->>'id'=item->>'id';
   if item is distinct from previous and not (item->'players' ? p.id) then raise exception 'Нет доступа к тренировке'; end if;
  end loop;
  for item in select value from jsonb_array_elements(p_state->'sessions') loop
   select value into previous from jsonb_array_elements(old->'sessions') where value->>'id'=item->>'id';
   if item is distinct from previous and not(item->'players' ? p.id) then raise exception 'Нет доступа к тренировке'; end if;
   if previous is not null and item->'players'<>previous->'players' then raise exception 'Участников изменяет администратор'; end if;
  end loop;
 end if;
 for item in select value from jsonb_array_elements(p_state->'sessions') loop
  if item->>'id' is null or jsonb_typeof(item->'players') is distinct from 'array' or jsonb_array_length(item->'players') not between 2 and 3 or (select count(distinct value) from jsonb_array_elements_text(item->'players'))<>jsonb_array_length(item->'players') then raise exception 'Проверьте участников тренировки'; end if;
  if exists(select 1 from jsonb_array_elements_text(item->'players') x where not exists(select 1 from squash_private.players where id=x.value)) then raise exception 'Игрок не найден'; end if;
 end loop;
 for item in select value from jsonb_array_elements(p_state->'matches') loop
  select value into previous from jsonb_array_elements(p_state->'sessions') where value->>'id'=item->>'session';
  if item->>'id' is null or item->>'single' is null or item->>'closed' is null or previous is null or jsonb_typeof(item->'players') is distinct from 'array' or jsonb_array_length(item->'players')<>2 or item->'players'->>0=item->'players'->>1 then raise exception 'Проверьте участников матча'; end if;
  if not((previous->'players') @> (item->'players')) or (item->>'single')::boolean<>(jsonb_array_length(previous->'players')=3) then raise exception 'Неверный формат матча'; end if;
  if jsonb_typeof(item->'games') is distinct from 'array' or jsonb_array_length(item->'games')>(case when (item->>'single')::boolean then 1 else 5 end) then raise exception 'Слишком много геймов'; end if;
  wa=0; wb=0;
  for g in select value from jsonb_array_elements(item->'games') loop
   if wa=3 or wb=3 then raise exception 'Матч уже завершён'; end if;
   if jsonb_typeof(g) is distinct from 'array' or jsonb_array_length(g)<>2 or g->>0 is null or g->>1 is null or (g->>0)!~'^[0-9]{1,3}$' or (g->>1)!~'^[0-9]{1,3}$' then raise exception 'Неверный счёт'; end if;
   a=(g->>0)::int; b=(g->>1)::int;
   if not ((greatest(a,b)=11 and least(a,b)<=9) or (greatest(a,b)>11 and abs(a-b)=2)) then raise exception 'Гейм до 11, после 10:10 — разница 2'; end if;
   if a>b then wa=wa+1; else wb=wb+1; end if;
  end loop;
 end loop;
 -- Profiles cannot grant privileges. Account creation and PINs use separate procedures.
 for profile in select value from jsonb_array_elements(p_state->'players') loop
  if profile->>'id'=p.id then
   if profile->>'name' is null or profile->>'avatar' is null or length(trim(profile->>'name')) not between 1 and 40 or length(profile->>'avatar')>8 then raise exception 'Проверьте профиль'; end if;
   update squash_private.players set name=trim(profile->>'name'),avatar=profile->>'avatar' where id=p.id;
  end if;
 end loop;
 update squash_private.store set data=jsonb_build_object('version',p_version+1,'players','[]'::jsonb,'sessions',p_state->'sessions','matches',p_state->'matches') where id=1;
end $$;
create function public.sp_add_player(p_token text,p_name text,p_avatar text,p_pin text) returns void language plpgsql security definer set search_path='' as $$
declare p squash_private.players;
begin
 p=squash_private.identity(p_token); if p.id is null or not p.admin then raise exception 'Требуется администратор'; end if;
 if p_pin is null or p_pin!~'^[0-9]{6,12}$' or p_name is null or p_avatar is null or length(trim(p_name)) not between 1 and 40 or length(p_avatar)>8 then raise exception 'Проверьте имя, эмодзи и PIN (6–12 цифр)'; end if;
 insert into squash_private.players(id,name,avatar,pin_hash) values(extensions.gen_random_uuid()::text,trim(p_name),p_avatar,extensions.crypt(p_pin,extensions.gen_salt('bf',10)));
 update squash_private.store set data=jsonb_set(data,'{version}',to_jsonb((data->>'version')::int+1)) where id=1;
end $$;
create function public.sp_change_pin(p_token text,p_pin text) returns void language plpgsql security definer set search_path='' as $$
declare p squash_private.players;
begin
 p=squash_private.identity(p_token); if p.id is null then raise exception 'Войдите снова'; end if;
 if p_pin is null or p_pin!~'^[0-9]{6,12}$' then raise exception 'PIN должен содержать 6–12 цифр'; end if;
 update squash_private.players set pin_hash=extensions.crypt(p_pin,extensions.gen_salt('bf',10)) where id=p.id;
 delete from squash_private.tokens where player_id=p.id and token_hash<>encode(extensions.digest(p_token,'sha256'),'hex');
end $$;
revoke all on function public.sp_login(text,text),public.sp_read(text),public.sp_write(text,integer,jsonb),public.sp_add_player(text,text,text,text),public.sp_change_pin(text,text) from public;
grant execute on function public.sp_login(text,text),public.sp_read(text),public.sp_write(text,integer,jsonb),public.sp_add_player(text,text,text,text),public.sp_change_pin(text,text) to anon;
commit;
-- Bootstrap the administrator privately in SQL Editor, replacing <PERSONAL_PIN>.
-- insert into squash_private.players(id,name,avatar,admin,pin_hash)
-- values('alex','Алекс','😎',true,extensions.crypt('<PERSONAL_PIN>',extensions.gen_salt('bf',10)));
