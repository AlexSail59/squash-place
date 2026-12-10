create or replace function public.sp_write(p_token text,p_version integer,p_state jsonb) returns void language plpgsql security definer set search_path='' as $$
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
