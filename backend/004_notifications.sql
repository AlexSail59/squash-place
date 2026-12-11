begin;
create extension if not exists pg_net with schema extensions;
create extension if not exists pg_cron with schema pg_catalog;

create table squash_private.notification_preferences (
 player_id text primary key references squash_private.players(id),
 invitation boolean not null default true,
 training boolean not null default true,
 result boolean not null default true
);
create table squash_private.notifications (
 id uuid primary key default extensions.gen_random_uuid(),
 player_id text not null references squash_private.players(id),
 kind text not null check(kind in ('invitation','training','result')),
 title text not null, body text not null,
 data jsonb not null default '{}', event_key text not null,
 created_at timestamptz not null default now(), read_at timestamptz,
 unique(player_id,event_key)
);
create index notifications_player_time on squash_private.notifications(player_id,created_at desc);
create table squash_private.push_subscriptions (
 id uuid primary key default extensions.gen_random_uuid(),
 player_id text not null references squash_private.players(id),
 endpoint text not null unique, p256dh text not null, auth text not null,
 active boolean not null default true, updated_at timestamptz not null default now()
);
create table squash_private.push_deliveries (
 id bigserial primary key,
 notification_id uuid not null references squash_private.notifications(id) on delete cascade,
 subscription_id uuid not null references squash_private.push_subscriptions(id) on delete cascade,
 state text not null default 'pending' check(state in ('pending','sending','sent','failed','cancelled')),
 attempts integer not null default 0,
 next_attempt timestamptz not null default now(), lease uuid, lease_until timestamptz,
 last_status integer, unique(notification_id,subscription_id)
);
create index push_deliveries_pending on squash_private.push_deliveries(next_attempt) where state in ('pending','sending');
create table squash_private.push_dispatch_config (
 id integer primary key check(id=1), endpoint text not null, secret text not null
);
create table squash_private.game_invitations (
 id uuid primary key, organizer text not null references squash_private.players(id),
 recipients text[] not null, starts_at timestamptz not null,
 place text not null default '', created_at timestamptz not null default now()
);

create function squash_private.wake_push_worker() returns void
language plpgsql security definer set search_path='' as $$
declare settings squash_private.push_dispatch_config;
begin
 if not exists(select 1 from squash_private.push_deliveries where
  (state='pending' and next_attempt<=now()) or (state='sending' and lease_until<now())) then return; end if;
 select * into settings from squash_private.push_dispatch_config where id=1;
 if settings.id is null then return; end if;
 perform net.http_post(url:=settings.endpoint,
  headers:=jsonb_build_object('Content-Type','application/json','x-push-secret',settings.secret),
  body:='{}'::jsonb,timeout_milliseconds:=10000);
exception when others then
 -- The durable queue is retried by cron, so a webhook failure cannot undo a score.
 raise warning 'Push dispatch deferred';
end $$;

create function squash_private.emit_notification(
 recipient text,event_kind text,event_title text,event_body text,event_data jsonb,event_id text
) returns void language plpgsql security definer set search_path='' as $$
declare notification_id uuid; allowed boolean;
begin
 insert into squash_private.notifications(player_id,kind,title,body,data,event_key)
 values(recipient,event_kind,event_title,event_body,event_data,event_id)
 on conflict(player_id,event_key) do nothing returning id into notification_id;
 if notification_id is null then return; end if;
 select case event_kind when 'invitation' then invitation when 'training' then training else result end
 into allowed from squash_private.notification_preferences where player_id=recipient;
 if coalesce(allowed,true) then
  insert into squash_private.push_deliveries(notification_id,subscription_id)
  select notification_id,id from squash_private.push_subscriptions where player_id=recipient and active
  on conflict do nothing;
 end if;
end $$;

create function public.sp_notification_feed(p_token text,p_endpoint text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; items jsonb; prefs jsonb;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc,n.id),'[]') into items
 from (select id,kind,title,body,data,created_at,read_at from squash_private.notifications
  where player_id=actor.id order by created_at desc,id limit 50) n;
 select jsonb_build_object('invitation',invitation,'training',training,'result',result)
 into prefs from squash_private.notification_preferences where player_id=actor.id;
 return jsonb_build_object('items',items,'preferences',coalesce(prefs,'{"invitation":true,"training":true,"result":true}'),
  'deviceEnabled',exists(select 1 from squash_private.push_subscriptions where endpoint=p_endpoint and player_id=actor.id and active));
end $$;
create function public.sp_read_notification(p_token text,p_id uuid) returns void
language plpgsql security definer set search_path='' as $$
declare actor squash_private.players;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 update squash_private.notifications set read_at=coalesce(read_at,now()) where id=p_id and player_id=actor.id;
end $$;
create function public.sp_notification_preferences(p_token text,p_invitation boolean,p_training boolean,p_result boolean)
returns void language plpgsql security definer set search_path='' as $$
declare actor squash_private.players;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 if p_invitation is null or p_training is null or p_result is null then raise exception 'Выберите типы уведомлений'; end if;
 insert into squash_private.notification_preferences values(actor.id,p_invitation,p_training,p_result)
 on conflict(player_id) do update set invitation=excluded.invitation,training=excluded.training,result=excluded.result;
end $$;
create function public.sp_push_subscribe(p_token text,p_subscription jsonb) returns void
language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; address text; public_key text; auth_key text;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 address:=p_subscription->>'endpoint'; public_key:=p_subscription->'keys'->>'p256dh'; auth_key:=p_subscription->'keys'->>'auth';
 if address is null or length(address)>2048 or address !~ '^https://(web[.]push[.]apple[.]com|fcm[.]googleapis[.]com|updates[.]push[.]services[.]mozilla[.]com|[a-z0-9-]+[.]notify[.]windows[.]com)/[^[:space:]]+$'
 or public_key is null or public_key !~ '^[A-Za-z0-9_-]{87}=?$'
 or auth_key is null or auth_key !~ '^[A-Za-z0-9_-]{22}={0,2}$' then raise exception 'Не удалось проверить подписку устройства'; end if;
 insert into squash_private.push_subscriptions(player_id,endpoint,p256dh,auth)
 values(actor.id,address,public_key,auth_key)
 on conflict(endpoint) do update set player_id=excluded.player_id,p256dh=excluded.p256dh,auth=excluded.auth,active=true,updated_at=now();
end $$;
create function public.sp_push_unsubscribe(p_token text,p_endpoint text) returns void
language plpgsql security definer set search_path='' as $$
declare actor squash_private.players;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 update squash_private.push_subscriptions set active=false where endpoint=p_endpoint and player_id=actor.id;
end $$;

create function public.sp_invite_to_game(p_token text,p_id uuid,p_recipients text[],p_starts_at timestamptz,p_place text default '')
returns uuid language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; recipient text; previous squash_private.game_invitations; message text;
begin
 actor:=squash_private.identity(p_token);
 if actor.id is null then raise exception 'Войдите снова'; end if;
 if p_id is null or p_recipients is null or cardinality(p_recipients) not between 1 and 2
 or actor.id=any(p_recipients) or array_position(p_recipients,null) is not null
 or (select count(distinct x) from unnest(p_recipients) x)<>cardinality(p_recipients)
 or exists(select 1 from unnest(p_recipients) x where not exists(select 1 from squash_private.players where id=x))
 then raise exception 'Выберите одного или двух друзей'; end if;
 if p_starts_at is null or p_starts_at<now()-interval '5 minutes' or p_starts_at>now()+interval '1 year'
 or p_place is null or length(p_place)>120 then raise exception 'Проверьте дату, время и место игры'; end if;
 -- Serialize retries by request ID and keep them idempotent.
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_id::text,0));
 select * into previous from squash_private.game_invitations where id=p_id;
 if previous.id is not null then
  if previous.organizer<>actor.id or previous.recipients<>p_recipients or previous.starts_at<>p_starts_at or previous.place<>trim(p_place)
  then raise exception 'Приглашение уже создано с другими данными'; end if;
  return previous.id;
 end if;
 if (select count(*) from squash_private.game_invitations where organizer=actor.id and created_at>now()-interval '1 hour')>=20
 then raise exception 'Слишком много приглашений. Повторите позже'; end if;
 insert into squash_private.game_invitations values(p_id,actor.id,p_recipients,p_starts_at,trim(p_place),now());
 message:=actor.name||' приглашает на игру '||to_char(p_starts_at at time zone 'Asia/Yekaterinburg','DD.MM в HH24:MI')||
 case when trim(p_place)<>'' then ' · '||trim(p_place) else '' end;
 foreach recipient in array p_recipients loop
  perform squash_private.emit_notification(recipient,'invitation','Приглашение на игру',message,
   jsonb_build_object('invitation',p_id,'startsAt',p_starts_at,'place',trim(p_place),'organizer',actor.id),'invite:'||p_id);
 end loop;
 perform squash_private.wake_push_worker();
 return p_id;
end $$;

create function squash_private.notify_store_changes() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor_id text; actor_name text; current_session jsonb; match jsonb; previous jsonb;
 recipient text; first_name text; second_name text; games_text text; wins_a int; wins_b int;
begin
 actor_id:=nullif(current_setting('squash.actor',true),'');
 if actor_id is null then return new; end if;
 select name into actor_name from squash_private.players where id=actor_id;
 for current_session in select value from jsonb_array_elements(new.data->'sessions') loop
  if current_session->>'ended' is null and coalesce((current_session->>'historical')::boolean,false)=false
  and current_session->>'date'=to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD')
  and not exists(select 1 from jsonb_array_elements(old.data->'sessions') s where s->>'id'=current_session->>'id') then
   for recipient in select value from jsonb_array_elements_text(current_session->'players') loop
    if recipient<>actor_id then
     perform squash_private.emit_notification(recipient,'training','Тренировка началась',actor_name||' начал тренировку. Присоединяйся!',
      jsonb_build_object('session',current_session->>'id'),'training:'||(current_session->>'id'));
    end if;
   end loop;
  end if;
 end loop;
 for match in select value from jsonb_array_elements(new.data->'matches') loop
  select value into previous from jsonb_array_elements(old.data->'matches') where value->>'id'=match->>'id';
  if jsonb_array_length(match->'games')=0 or (previous->'games') is not distinct from (match->'games') then continue; end if;
  select value into current_session from jsonb_array_elements(new.data->'sessions') where value->>'id'=match->>'session';
  if coalesce((current_session->>'historical')::boolean,false) then continue; end if;
  select name into first_name from squash_private.players where id=match->'players'->>0;
  select name into second_name from squash_private.players where id=match->'players'->>1;
  select string_agg((g->>0)||':'||(g->>1),', ' order by n),
   count(*) filter(where (g->>0)::int>(g->>1)::int),count(*) filter(where (g->>1)::int>(g->>0)::int)
  into games_text,wins_a,wins_b from jsonb_array_elements(match->'games') with ordinality as x(g,n);
  for recipient in select value from jsonb_array_elements_text(current_session->'players') loop
   if recipient<>actor_id then
    perform squash_private.emit_notification(recipient,'result',
     case when (wins_a=3 or wins_b=3) and not (match->>'single')::boolean then 'Матч завершён' else 'Новый результат' end,
     first_name||' — '||second_name||' · '||games_text,
     jsonb_build_object('session',match->>'session','match',match->>'id'),
     'result:'||(match->>'id')||':'||(new.data->>'version'));
   end if;
  end loop;
 end loop;
 perform squash_private.wake_push_worker();
 return new;
end $$;
create trigger store_notifications after update of data on squash_private.store
for each row execute function squash_private.notify_store_changes();

create function public.sp_claim_push_batch(p_limit integer default 20) returns jsonb
language plpgsql security definer set search_path='' as $$
declare batch jsonb;
begin
 update squash_private.push_deliveries d set state='cancelled' where d.state in ('pending','sending') and (
  exists(select 1 from squash_private.notifications n join squash_private.push_subscriptions s on s.id=d.subscription_id
   left join squash_private.notification_preferences p on p.player_id=n.player_id
   where n.id=d.notification_id and (not s.active or s.player_id<>n.player_id or n.created_at<now()-interval '1 day'
   or not coalesce(case n.kind when 'invitation' then p.invitation when 'training' then p.training else p.result end,true))));
 update squash_private.push_deliveries set state='failed' where attempts>=5 and
  (state='pending' or (state='sending' and lease_until<now()));
 with candidates as (
  select id from squash_private.push_deliveries where attempts<5 and
   ((state='pending' and next_attempt<=now()) or (state='sending' and lease_until<now()))
  order by id for update skip locked limit greatest(1,least(coalesce(p_limit,20),30))
 ), claimed as (
  update squash_private.push_deliveries d set state='sending',attempts=attempts+1,
   lease=extensions.gen_random_uuid(),lease_until=now()+interval '3 minutes'
  from candidates c where d.id=c.id returning d.*
 )
 select coalesce(jsonb_agg(jsonb_build_object('id',d.id,'lease',d.lease,
  'subscription',jsonb_build_object('endpoint',s.endpoint,'keys',jsonb_build_object('p256dh',s.p256dh,'auth',s.auth)),
  'payload',jsonb_build_object('title',n.title,'body',n.body,'tag','sp-'||n.id,
   'url','https://alexsail59.github.io/squash-place/#notification='||n.id))),'[]') into batch
 from claimed d join squash_private.notifications n on n.id=d.notification_id
 join squash_private.push_subscriptions s on s.id=d.subscription_id;
 return batch;
end $$;
create function public.sp_finish_push(p_id bigint,p_lease uuid,p_status integer) returns void
language plpgsql security definer set search_path='' as $$
declare delivery squash_private.push_deliveries;
begin
 select * into delivery from squash_private.push_deliveries where id=p_id and lease=p_lease and state='sending' for update;
 if delivery.id is null then return; end if;
 update squash_private.push_deliveries set
  state=case when p_status between 200 and 299 then 'sent'
   when p_status in (400,401,403,404,410) or attempts>=5 then 'failed' else 'pending' end,
  last_status=p_status,next_attempt=now()+make_interval(secs:=least(3600,30*(2^attempts)::int)),lease_until=null
 where id=p_id;
 if p_status in (404,410) then update squash_private.push_subscriptions set active=false where id=delivery.subscription_id; end if;
end $$;

revoke all on function public.sp_notification_feed(text,text),public.sp_read_notification(text,uuid),
 public.sp_notification_preferences(text,boolean,boolean,boolean),public.sp_push_subscribe(text,jsonb),
 public.sp_push_unsubscribe(text,text),public.sp_invite_to_game(text,uuid,text[],timestamptz,text) from public;
grant execute on function public.sp_notification_feed(text,text),public.sp_read_notification(text,uuid),
 public.sp_notification_preferences(text,boolean,boolean,boolean),public.sp_push_subscribe(text,jsonb),
 public.sp_push_unsubscribe(text,text),public.sp_invite_to_game(text,uuid,text[],timestamptz,text) to anon;
revoke all on function public.sp_claim_push_batch(integer),public.sp_finish_push(bigint,uuid,integer) from public,anon,authenticated;
grant execute on function public.sp_claim_push_batch(integer),public.sp_finish_push(bigint,uuid,integer) to service_role;
create or replace function public.sp_write(p_token text,p_version integer,p_state jsonb) returns void language plpgsql security definer set search_path='' as $$
declare p squash_private.players; old jsonb; item jsonb; previous jsonb; g jsonb; a int; b int; wa int; wb int; profile jsonb;
begin
 p=squash_private.identity(p_token); if p.id is null then raise exception 'Войдите снова'; end if;
 perform pg_catalog.set_config('squash.actor',p.id,true);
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

select cron.schedule('squash-push-retry','* * * * *','select squash_private.wake_push_worker()');
commit;
