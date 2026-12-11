-- All fixtures, emitted notifications and queued dispatches roll back.
do $test$
declare
 admin_token text; friend_token text; outsider_token text; test_game uuid; game_version int;
 initial_count int; due_count int; blocked boolean; snapshot jsonb; sid text; mid text;
 first_mid text; match_body text;
begin
 begin
  delete from squash_private.push_dispatch_config;
  admin_token:=encode(extensions.gen_random_bytes(32),'hex'); friend_token:=encode(extensions.gen_random_bytes(32),'hex'); outsider_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into squash_private.players(id,name,avatar,pin_hash) values
   ('schedule-test-a','Schedule Test A','🙂',extensions.crypt('123456',extensions.gen_salt('bf',10))),
   ('schedule-test-b','Schedule Test B','🙂',extensions.crypt('123456',extensions.gen_salt('bf',10)));
  insert into squash_private.tokens values
   (encode(extensions.digest(admin_token,'sha256'),'hex'),'alex',now()+interval '5 minutes'),
   (encode(extensions.digest(friend_token,'sha256'),'hex'),'andrey',now()+interval '5 minutes'),
   (encode(extensions.digest(outsider_token,'sha256'),'hex'),'schedule-test-a',now()+interval '5 minutes');
  test_game:=extensions.gen_random_uuid();
  perform public.sp_plan_game(admin_token,test_game,array['andrey'],now()+interval '2 days','Корт',true,true);
  perform public.sp_plan_game(admin_token,test_game,array['andrey'],now()+interval '2 days','Корт',true,true);
  if (select count(*) from squash_private.game_reminders where game_id=test_game)<>4 then raise exception 'FAIL initial reminder slots'; end if;

  if not exists(select 1 from jsonb_array_elements(public.sp_notification_feed(friend_token)->'games') g where g->>'id'=test_game::text) then raise exception 'FAIL participant schedule'; end if;
  if exists(select 1 from jsonb_array_elements(public.sp_notification_feed(outsider_token)->'games') g where g->>'id'=test_game::text) then raise exception 'FAIL private schedule leaked'; end if;
  blocked:=false;
  begin perform public.sp_update_planned_game(friend_token,test_game,1,array['andrey'],now()+interval '3 days','Корт 2',true,true); exception when others then blocked:=true; end;
  if not blocked then raise exception 'FAIL non-organizer edit'; end if;
  perform public.sp_update_planned_game(admin_token,test_game,1,array['andrey'],now()+interval '3 days','Корт 2',false,true);
  if (select count(*) from squash_private.game_reminders where game_id=test_game and revision=2)<>2 then raise exception 'FAIL reminder reschedule'; end if;
  if exists(select 1 from squash_private.game_reminders where game_id=test_game and revision=1 and state='pending') then raise exception 'FAIL stale reminders'; end if;
  blocked:=false;
  begin perform public.sp_update_planned_game(admin_token,test_game,1,array['andrey'],now()+interval '4 days','Корт 3',true,true); exception when others then blocked:=true; end;
  if not blocked then raise exception 'FAIL stale calendar revision'; end if;
  update squash_private.game_reminders set send_at=now()-interval '1 second' where game_id=test_game;
  perform squash_private.send_game_reminders();
  select count(*) into due_count from squash_private.notifications where event_key like 'reminder:'||test_game||':%';
  if due_count<>2 then raise exception 'FAIL reminders for both players: %',due_count; end if;
  perform squash_private.send_game_reminders();
  if (select count(*) from squash_private.notifications where event_key like 'reminder:'||test_game||':%')<>due_count then raise exception 'FAIL repeated reminders'; end if;
  perform public.sp_cancel_planned_game(admin_token,test_game,2);
  if exists(select 1 from squash_private.game_reminders where game_id=test_game and state='pending') then raise exception 'FAIL cancelled reminder pending'; end if;
  if exists(select 1 from squash_private.push_deliveries d join squash_private.notifications n on n.id=d.notification_id where n.kind='reminder' and n.data->>'game'=test_game::text and d.state in ('pending','sending')) then raise exception 'FAIL cancelled reminder delivery'; end if;
  perform public.sp_cancel_planned_game(admin_token,test_game,2);
  -- Starting a planned game links the training and removes future reminders.
  test_game:=extensions.gen_random_uuid();
  perform public.sp_plan_game(admin_token,test_game,array['andrey'],now()+interval '1 minute','Корт',true,true);
  sid:=extensions.gen_random_uuid()::text; mid:=extensions.gen_random_uuid()::text;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,'{sessions}',(snapshot->'sessions')||jsonb_build_array(jsonb_build_object('id',sid,'players',jsonb_build_array('alex','andrey'),'date',to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD'),'plannedGame',test_game,'historical',false,'ended',null)));
  snapshot:=jsonb_set(snapshot,'{matches}',(snapshot->'matches')||jsonb_build_array(jsonb_build_object('id',mid,'session',sid,'players',jsonb_build_array('alex','andrey'),'games','[]'::jsonb,'single',false,'closed',false)));
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if (select status from squash_private.game_invitations where id=test_game)<>'started' then raise exception 'FAIL planned training link'; end if;
  -- Three wins for a new player, including a 0:2 comeback, verify streaks and achievements.
  sid:=extensions.gen_random_uuid()::text;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,'{sessions}',(snapshot->'sessions')||jsonb_build_array(jsonb_build_object('id',sid,'players',jsonb_build_array('schedule-test-a','schedule-test-b'),'date',to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD'),'historical',false,'ended',null)));
  for game_version in 1..3 loop
   if game_version=3 then insert into squash_private.notification_preferences(player_id,celebration) values('schedule-test-b',false); end if;
   mid:=extensions.gen_random_uuid()::text;
   if game_version=1 then first_mid:=mid; end if;
   snapshot:=jsonb_set(snapshot,'{matches}',(snapshot->'matches')||jsonb_build_array(jsonb_build_object('id',mid,'session',sid,'date',to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD'),'players',jsonb_build_array('schedule-test-a','schedule-test-b'),
    'games',case when game_version=1 then '[[9,11],[11,7],[9,11],[8,11]]'::jsonb when game_version=2 then '[[9,11],[7,11],[8,11]]'::jsonb else '[[11,9],[11,7],[9,11],[7,11],[8,11]]'::jsonb end,'single',false,'closed',true)));
   perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
   snapshot:=public.sp_read(admin_token)->'state';
  end loop;
  if not exists(select 1 from squash_private.notifications where player_id='schedule-test-b' and event_key='victory:'||first_mid and body like '%3:1%') then raise exception 'FAIL winner personal score'; end if;
  if not exists(select 1 from squash_private.notifications where player_id='schedule-test-a' and event_key='motivation:'||first_mid and body like '%1:3%') then raise exception 'FAIL loser personal score'; end if;
  if not exists(select 1 from squash_private.notifications where kind='result' and player_id='schedule-test-b' and event_key like 'result:'||mid||':%') then raise exception 'FAIL score when congratulations muted'; end if;
  select body into match_body from squash_private.notifications where event_key='victory:'||mid;
  if match_body not like '%Побед подряд: 3%' or match_body not like '%камбэк%' then raise exception 'FAIL streak/comeback: %',match_body; end if;
  select count(*) into initial_count from squash_private.notifications where kind='celebration';
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if (select count(*) from squash_private.notifications where kind='celebration')<>initial_count then raise exception 'FAIL duplicate congratulations'; end if;
  perform public.sp_notification_preferences_v2(outsider_token,true,true,true,false,false);
  if squash_private.push_allowed('schedule-test-a','celebration') or squash_private.push_allowed('schedule-test-a','reminder') then raise exception 'FAIL notification controls'; end if;
  raise sqlstate 'ZX001';
 exception when sqlstate 'ZX001' then null;
 end;
end $test$;
