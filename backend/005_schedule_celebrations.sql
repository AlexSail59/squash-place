begin;
alter table squash_private.game_invitations
 add column version integer not null default 1,
 add column status text not null default 'planned' check(status in ('planned','started','cancelled')),
 add column remind_day boolean not null default true,
 add column remind_hour boolean not null default true,
 add column session_id text;
alter table squash_private.notification_preferences
 add column celebration boolean not null default true,
 add column reminder boolean not null default true;
alter table squash_private.notifications drop constraint notifications_kind_check;
alter table squash_private.notifications add constraint notifications_kind_check
 check(kind in ('invitation','training','result','celebration','reminder'));
create table squash_private.game_reminders (
 game_id uuid not null references squash_private.game_invitations(id),
 revision integer not null, player_id text not null references squash_private.players(id),
 minutes_before integer not null check(minutes_before in (60,1440)),
 send_at timestamptz not null, state text not null default 'pending' check(state in ('pending','sent')),
 primary key(game_id,revision,player_id,minutes_before)
);
create index game_reminders_due on squash_private.game_reminders(send_at) where state='pending';
create table squash_private.match_celebrations(match_id text primary key, winner_id text not null, created_at timestamptz not null default now());
create table squash_private.player_achievements (
 player_id text not null references squash_private.players(id), code text not null,
 title text not null, match_id text, earned_at timestamptz not null default now(), primary key(player_id,code)
);

create function squash_private.push_allowed(p_player text,p_kind text) returns boolean
language sql stable security definer set search_path='' as $$
 select coalesce((select case p_kind when 'invitation' then invitation when 'training' then training
 when 'result' then result when 'celebration' then celebration when 'reminder' then reminder else false end
 from squash_private.notification_preferences where player_id=p_player),true)
$$;
create or replace function squash_private.emit_notification(recipient text,event_kind text,event_title text,event_body text,event_data jsonb,event_id text)
returns void language plpgsql security definer set search_path='' as $$
declare notification_id uuid;
begin
 insert into squash_private.notifications(player_id,kind,title,body,data,event_key)
 values(recipient,event_kind,event_title,event_body,event_data,event_id)
 on conflict(player_id,event_key) do nothing returning id into notification_id;
 if notification_id is null then return; end if;
 if squash_private.push_allowed(recipient,event_kind) then
  insert into squash_private.push_deliveries(notification_id,subscription_id)
  select notification_id,id from squash_private.push_subscriptions where player_id=recipient and active on conflict do nothing;
 end if;
end $$;

create function squash_private.schedule_for_player(p_player text) returns jsonb
language sql stable security definer set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(g) order by g.starts_at,g.id),'[]') from (
  select id,organizer,recipients,starts_at,place,version,status,remind_day,remind_hour,session_id
  from squash_private.game_invitations where (organizer=p_player or p_player=any(recipients)
   or exists(select 1 from squash_private.players where id=p_player and admin))
   and starts_at>now()-interval '7 days' order by starts_at limit 100
 ) g
$$;
create or replace function public.sp_notification_feed(p_token text,p_endpoint text default null)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; items jsonb; prefs jsonb;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 select coalesce(jsonb_agg(to_jsonb(n) order by n.created_at desc,n.id),'[]') into items
 from (select id,kind,title,body,data,created_at,read_at from squash_private.notifications
  where player_id=actor.id order by created_at desc,id limit 50) n;
 select jsonb_build_object('invitation',invitation,'training',training,'result',result,'celebration',celebration,'reminder',reminder)
 into prefs from squash_private.notification_preferences where player_id=actor.id;
 return jsonb_build_object('items',items,'preferences',coalesce(prefs,'{"invitation":true,"training":true,"result":true,"celebration":true,"reminder":true}'),
  'deviceEnabled',exists(select 1 from squash_private.push_subscriptions where endpoint=p_endpoint and player_id=actor.id and active),
  'games',squash_private.schedule_for_player(actor.id));
end $$;
create or replace function public.sp_notification_preferences(p_token text,p_invitation boolean,p_training boolean,p_result boolean)
returns void language plpgsql security definer set search_path='' as $$
declare actor squash_private.players;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 if p_invitation is null or p_training is null or p_result is null then raise exception 'Выберите типы уведомлений'; end if;
 insert into squash_private.notification_preferences(player_id,invitation,training,result) values(actor.id,p_invitation,p_training,p_result)
 on conflict(player_id) do update set invitation=excluded.invitation,training=excluded.training,result=excluded.result;
end $$;
create function public.sp_notification_preferences_v2(p_token text,p_invitation boolean,p_training boolean,p_result boolean,p_celebration boolean,p_reminder boolean)
returns void language plpgsql security definer set search_path='' as $$
declare actor squash_private.players;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 if p_invitation is null or p_training is null or p_result is null or p_celebration is null or p_reminder is null then raise exception 'Выберите типы уведомлений'; end if;
 insert into squash_private.notification_preferences(player_id,invitation,training,result,celebration,reminder)
 values(actor.id,p_invitation,p_training,p_result,p_celebration,p_reminder)
 on conflict(player_id) do update set invitation=excluded.invitation,training=excluded.training,result=excluded.result,celebration=excluded.celebration,reminder=excluded.reminder;
end $$;

create function squash_private.rebuild_game_reminders() returns trigger
language plpgsql security definer set search_path='' as $$
declare participant text; offset_minutes integer;
begin
 delete from squash_private.game_reminders where game_id=new.id and state='pending';
 update squash_private.push_deliveries d set state='cancelled' from squash_private.notifications n
 where n.id=d.notification_id and n.kind='reminder' and n.data->>'game'=new.id::text and d.state in ('pending','sending');
 if new.status<>'planned' then return new; end if;
 foreach participant in array array_prepend(new.organizer,new.recipients) loop
  foreach offset_minutes in array array[1440,60] loop
   if (offset_minutes=1440 and new.remind_day or offset_minutes=60 and new.remind_hour)
    and new.starts_at-make_interval(mins:=offset_minutes)>now() then
    insert into squash_private.game_reminders values(new.id,new.version,participant,offset_minutes,new.starts_at-make_interval(mins:=offset_minutes),'pending') on conflict do nothing;
   end if;
  end loop;
 end loop;
 return new;
end $$;
create trigger rebuild_game_reminders after insert or update on squash_private.game_invitations for each row execute function squash_private.rebuild_game_reminders();

create function squash_private.validate_planned_game(p_actor text,p_recipients text[],p_starts timestamptz,p_place text) returns void
language plpgsql security definer set search_path='' as $$
begin
 if p_recipients is null or cardinality(p_recipients) not between 1 and 2 or p_actor=any(p_recipients)
 or array_position(p_recipients,null) is not null or (select count(distinct x) from unnest(p_recipients) x)<>cardinality(p_recipients)
 or exists(select 1 from unnest(p_recipients) x where not exists(select 1 from squash_private.players where id=x))
 then raise exception 'Выберите одного или двух друзей'; end if;
 if p_starts is null or p_starts<now()-interval '5 minutes' or p_starts>now()+interval '1 year' or p_place is null or length(p_place)>120
 then raise exception 'Проверьте дату, время и место игры'; end if;
end $$;
create or replace function public.sp_invite_to_game(p_token text,p_id uuid,p_recipients text[],p_starts_at timestamptz,p_place text default '')
returns uuid language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; recipient text; previous squash_private.game_invitations; message text;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 if p_id is null then raise exception 'Не задан номер игры'; end if;
 perform squash_private.validate_planned_game(actor.id,p_recipients,p_starts_at,p_place);
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_id::text,0));
 select * into previous from squash_private.game_invitations where id=p_id;
 if previous.id is not null then
  if previous.organizer<>actor.id or previous.recipients<>p_recipients or previous.starts_at<>p_starts_at or previous.place<>trim(p_place)
  then raise exception 'Игра уже создана с другими данными'; end if;
  return previous.id;
 end if;
 if (select count(*) from squash_private.game_invitations where organizer=actor.id and created_at>now()-interval '1 hour')>=20 then raise exception 'Слишком много приглашений. Повторите позже'; end if;
 insert into squash_private.game_invitations(id,organizer,recipients,starts_at,place) values(p_id,actor.id,p_recipients,p_starts_at,trim(p_place));
 message:=actor.name||' приглашает на игру '||to_char(p_starts_at at time zone 'Asia/Yekaterinburg','DD.MM в HH24:MI')||case when trim(p_place)<>'' then ' · '||trim(p_place) else '' end;
 foreach recipient in array p_recipients loop
  perform squash_private.emit_notification(recipient,'invitation','Приглашение на игру',message,jsonb_build_object('game',p_id,'startsAt',p_starts_at,'place',trim(p_place),'organizer',actor.id),'invite:'||p_id);
 end loop;
 perform squash_private.wake_push_worker(); return p_id;
end $$;
create function public.sp_plan_game(p_token text,p_id uuid,p_recipients text[],p_starts_at timestamptz,p_place text,p_remind_day boolean,p_remind_hour boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare previous squash_private.game_invitations;
begin
 if p_remind_day is null or p_remind_hour is null then raise exception 'Выберите напоминания'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_id::text,0));
 select * into previous from squash_private.game_invitations where id=p_id;
 perform public.sp_invite_to_game(p_token,p_id,p_recipients,p_starts_at,p_place);
 if previous.id is not null and (previous.remind_day<>p_remind_day or previous.remind_hour<>p_remind_hour) then raise exception 'Настройки игры изменились. Обновите расписание'; end if;
 if previous.id is null then update squash_private.game_invitations set remind_day=p_remind_day,remind_hour=p_remind_hour where id=p_id; end if;
 return p_id;
end $$;
create function public.sp_update_planned_game(p_token text,p_id uuid,p_version integer,p_recipients text[],p_starts_at timestamptz,p_place text,p_remind_day boolean,p_remind_hour boolean)
returns void language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; game squash_private.game_invitations; recipient text;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 select * into game from squash_private.game_invitations where id=p_id for update;
 if game.id is null or not(actor.admin or game.organizer=actor.id) then raise exception 'Изменить игру может организатор'; end if;
 if game.status<>'planned' or p_version is distinct from game.version then raise exception 'Игра уже изменена. Обновите расписание'; end if;
 perform squash_private.validate_planned_game(game.organizer,p_recipients,p_starts_at,p_place);
 if p_remind_day is null or p_remind_hour is null then raise exception 'Выберите напоминания'; end if;
 update squash_private.game_invitations set recipients=p_recipients,starts_at=p_starts_at,place=trim(p_place),remind_day=p_remind_day,remind_hour=p_remind_hour,version=version+1 where id=p_id;
 for recipient in select distinct x from unnest(array_prepend(game.organizer,game.recipients||p_recipients)) x loop
  if recipient<>actor.id then perform squash_private.emit_notification(recipient,'invitation','План игры изменён',
   'Игра '||to_char(p_starts_at at time zone 'Asia/Yekaterinburg','DD.MM в HH24:MI')||case when trim(p_place)<>'' then ' · '||trim(p_place) else '' end,
   jsonb_build_object('game',p_id),'game-update:'||p_id||':'||(game.version+1)); end if;
 end loop;
 perform squash_private.wake_push_worker();
end $$;
create function public.sp_cancel_planned_game(p_token text,p_id uuid,p_version integer) returns void
language plpgsql security definer set search_path='' as $$
declare actor squash_private.players; game squash_private.game_invitations; recipient text;
begin
 actor:=squash_private.identity(p_token); if actor.id is null then raise exception 'Войдите снова'; end if;
 select * into game from squash_private.game_invitations where id=p_id for update;
 if game.id is null or not(actor.admin or game.organizer=actor.id) then raise exception 'Отменить игру может организатор'; end if;
 if game.status='cancelled' then return; end if;
 if game.status<>'planned' or p_version is distinct from game.version then raise exception 'Игра уже изменена. Обновите расписание'; end if;
 update squash_private.game_invitations set status='cancelled',version=version+1 where id=p_id;
 foreach recipient in array array_prepend(game.organizer,game.recipients) loop
  if recipient<>actor.id then perform squash_private.emit_notification(recipient,'invitation','Игра отменена',
   'Игра '||to_char(game.starts_at at time zone 'Asia/Yekaterinburg','DD.MM в HH24:MI')||' отменена.',jsonb_build_object('game',p_id),'game-cancel:'||p_id); end if;
 end loop;
 perform squash_private.wake_push_worker();
end $$;

create function squash_private.send_game_reminders() returns void
language plpgsql security definer set search_path='' as $$
declare game squash_private.game_invitations; reminder squash_private.game_reminders; message text;
begin
 for game in select g.* from squash_private.game_invitations g where g.status='planned' and g.starts_at>now()
 and exists(select 1 from squash_private.game_reminders r where r.game_id=g.id and r.revision=g.version and r.state='pending' and r.send_at<=now())
 order by g.starts_at for update skip locked limit 50 loop
  for reminder in select * from squash_private.game_reminders where game_id=game.id and revision=game.version and state='pending' and send_at<=now() for update loop
   message:='Игра '||to_char(game.starts_at at time zone 'Asia/Yekaterinburg','DD.MM в HH24:MI')||case when game.place<>'' then ' · '||game.place else '' end;
   perform squash_private.emit_notification(reminder.player_id,'reminder',case when reminder.minutes_before=1440 then 'Завтра на корт 🎾' else 'Игра через час 🎾' end,
    message,jsonb_build_object('game',game.id,'revision',game.version,'minutesBefore',reminder.minutes_before),
    'reminder:'||game.id||':'||game.version||':'||reminder.minutes_before);
   update squash_private.game_reminders set state='sent' where game_id=reminder.game_id and revision=reminder.revision and player_id=reminder.player_id and minutes_before=reminder.minutes_before;
  end loop;
 end loop;
 perform squash_private.wake_push_worker();
end $$;
select cron.schedule('squash-game-reminders','* * * * *','select squash_private.send_game_reminders()');

create function squash_private.match_winner(match jsonb) returns text language sql immutable set search_path='' as $$
 select case when coalesce((match->>'single')::boolean,false) then null
 when count(*) filter(where (g->>0)::int>(g->>1)::int)=3 then match->'players'->>0
 when count(*) filter(where (g->>1)::int>(g->>0)::int)=3 then match->'players'->>1 end from jsonb_array_elements(match->'games') g
$$;
create function squash_private.record_achievements(snapshot jsonb,p_player text,p_match text) returns text
language plpgsql security definer set search_path='' as $$
declare item jsonb; who text; streak int:=0; best int:=0; any_win boolean:=false; clean boolean:=false; comeback boolean:=false;
 achievement_code text; achievement_label text; added text; output text:='';
begin
 for item in select m from jsonb_array_elements(snapshot->'matches') with ordinality as x(m,n) where (m->'players') ? p_player order by m->>'date' nulls first,n loop
  who:=squash_private.match_winner(item); if who is null then continue; end if;
  if who=p_player then
   any_win:=true; streak:=streak+1; best:=greatest(best,streak);
   if jsonb_array_length(item->'games')=3 then clean:=true; end if;
   if jsonb_array_length(item->'games')=5 and
    (case when item->'players'->>0=p_player then (item->'games'->0->>0)::int<(item->'games'->0->>1)::int and (item->'games'->1->>0)::int<(item->'games'->1->>1)::int
    else (item->'games'->0->>0)::int>(item->'games'->0->>1)::int and (item->'games'->1->>0)::int>(item->'games'->1->>1)::int end) then comeback:=true; end if;
  else streak:=0; end if;
 end loop;
 for achievement_code,achievement_label in select c,l from (values
  ('first_win','Первая победа',any_win),('clean','Победа всухую',clean),('comeback','Первый камбэк с 0:2',comeback),
  ('streak_3','Три победы подряд',best>=3),('streak_5','Пять побед подряд',best>=5)) as t(c,l,earned) where earned loop
  added:=null;
  insert into squash_private.player_achievements(player_id,code,title,match_id) values(p_player,achievement_code,achievement_label,p_match)
  on conflict do nothing returning title into added;
  if added is not null then output:=concat_ws(' · ',nullif(output,''),added); end if;
 end loop;
 return output;
end $$;
-- Establish existing achievements without retrospective notifications.
insert into squash_private.match_celebrations(match_id,winner_id)
 select m->>'id',squash_private.match_winner(m) from squash_private.store s cross join lateral jsonb_array_elements(s.data->'matches') m
 where s.id=1 and squash_private.match_winner(m) is not null;
do $$ declare p text; snapshot jsonb; begin
 select data into snapshot from squash_private.store where id=1;
 for p in select id from squash_private.players loop perform squash_private.record_achievements(snapshot,p,null); end loop;
end $$;

create function squash_private.celebrate_match(snapshot jsonb,match jsonb) returns boolean
language plpgsql security definer set search_path='' as $$
declare victor text; defeated text; rival_name text; recipient text; game_count int; loser_count int; inserted text;
 achievements text; streak int:=0; item jsonb; who text; message text;
begin
 victor:=squash_private.match_winner(match); if victor is null then return false; end if;
 insert into squash_private.match_celebrations(match_id,winner_id) values(match->>'id',victor) on conflict do nothing returning match_id into inserted;
 if inserted is null then return false; end if;
 defeated:=case when match->'players'->>0=victor then match->'players'->>1 else match->'players'->>0 end;
 select count(*) filter(where case when match->'players'->>0=victor then (g->>0)::int<(g->>1)::int else (g->>1)::int<(g->>0)::int end)
 into loser_count from jsonb_array_elements(match->'games') g;
 for item in select m from jsonb_array_elements(snapshot->'matches') with ordinality x(m,n)
  where (m->'players') ? victor order by m->>'date' desc nulls last,n desc loop
  who:=squash_private.match_winner(item); if who is null then continue; end if;
  if who<>victor then exit; end if; streak:=streak+1;
 end loop;
 achievements:=squash_private.record_achievements(snapshot,victor,match->>'id');
 select name into rival_name from squash_private.players where id=defeated;
 message:='Ты выиграл 3:'||loser_count||'! Соперник — '||rival_name||'.';
 if streak>=3 then message:=message||' Побед подряд: '||streak||'.'; end if;
 if achievements<>'' then message:=message||' Новое достижение — '||achievements||'.'; end if;
 perform squash_private.emit_notification(victor,'celebration','🏆 Победа!',message,jsonb_build_object('session',match->>'session','match',match->>'id'),'victory:'||(match->>'id'));
 select name into rival_name from squash_private.players where id=victor;
 perform squash_private.emit_notification(defeated,'celebration','💪 Время для реванша!',
  'Сегодня '||loser_count||':3. Соперник — '||rival_name||'. Следующая игра — новый шанс!',jsonb_build_object('session',match->>'session','match',match->>'id'),'motivation:'||(match->>'id'));
 return true;
end $$;

revoke all on function public.sp_plan_game(text,uuid,text[],timestamptz,text,boolean,boolean),
 public.sp_update_planned_game(text,uuid,integer,text[],timestamptz,text,boolean,boolean),public.sp_cancel_planned_game(text,uuid,integer),
 public.sp_notification_preferences_v2(text,boolean,boolean,boolean,boolean,boolean) from public;
grant execute on function public.sp_plan_game(text,uuid,text[],timestamptz,text,boolean,boolean),
 public.sp_update_planned_game(text,uuid,integer,text[],timestamptz,text,boolean,boolean),public.sp_cancel_planned_game(text,uuid,integer),
 public.sp_notification_preferences_v2(text,boolean,boolean,boolean,boolean,boolean) to anon;

create or replace function squash_private.notify_store_changes() returns trigger
language plpgsql security definer set search_path='' as $$
declare actor_id text; actor_name text; current_session jsonb; match jsonb; previous jsonb;
 planned squash_private.game_invitations; personal_completed boolean; recipient text; first_name text; second_name text; games_text text; wins_a int; wins_b int;
begin
 actor_id:=nullif(current_setting('squash.actor',true),'');
 if actor_id is null then return new; end if;
 select name into actor_name from squash_private.players where id=actor_id;
 for current_session in select value from jsonb_array_elements(new.data->'sessions') loop
  if current_session->>'plannedGame' is not null and not exists(select 1 from jsonb_array_elements(old.data->'sessions') s where s->>'id'=current_session->>'id') then
   select * into planned from squash_private.game_invitations where id=(current_session->>'plannedGame')::uuid for update;
   if planned.id is null or planned.status<>'planned'
    or not(actor_id=planned.organizer or actor_id=any(planned.recipients) or exists(select 1 from squash_private.players where id=actor_id and admin))
   then raise exception 'Запланированная игра недоступна или уже началась'; end if;
   if current_session->>'date'<>to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD')
    or (planned.starts_at at time zone 'Asia/Yekaterinburg')::date<>(now() at time zone 'Asia/Yekaterinburg')::date
   then raise exception 'Начать игру можно в запланированный день'; end if;
   if not ((current_session->'players') @> to_jsonb(array_prepend(planned.organizer,planned.recipients)))
    or jsonb_array_length(current_session->'players')<>cardinality(planned.recipients)+1
   then raise exception 'Проверьте состав запланированной игры'; end if;
   update squash_private.game_invitations set status='started',session_id=current_session->>'id' where id=planned.id;
  end if;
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
  personal_completed:=false;
  if squash_private.match_winner(match) is not null and squash_private.match_winner(previous) is null
   and match->>'date'=to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD') then
   personal_completed:=squash_private.celebrate_match(new.data,match);
  end if;
  for recipient in select value from jsonb_array_elements_text(current_session->'players') loop
   if personal_completed and (match->'players') ? recipient and squash_private.push_allowed(recipient,'celebration') then continue; end if;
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

create or replace function public.sp_claim_push_batch(p_limit integer default 20) returns jsonb
language plpgsql security definer set search_path='' as $$
declare batch jsonb;
begin
 update squash_private.push_deliveries d set state='cancelled' where d.state in ('pending','sending') and (
  exists(select 1 from squash_private.notifications n join squash_private.push_subscriptions s on s.id=d.subscription_id
   left join squash_private.notification_preferences p on p.player_id=n.player_id
   where n.id=d.notification_id and (not s.active or s.player_id<>n.player_id or n.created_at<now()-interval '1 day'
   or not squash_private.push_allowed(n.player_id,n.kind) or (n.kind='reminder' and not exists(select 1 from squash_private.game_invitations g where g.id::text=n.data->>'game' and g.status='planned' and g.version=(n.data->>'revision')::int)))));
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

-- Populate future reminders for existing plans without sending old invitations.
update squash_private.game_invitations set version=version where status='planned' and starts_at>now();
commit;
