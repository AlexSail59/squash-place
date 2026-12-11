-- Changes, queued webhook calls and test notifications roll back together.
do $test$
declare
 admin_token text; player_token text; snapshot jsonb; session_id text; match_id text;
 invitation_id uuid; blocked boolean; existing_count int; total int; claim jsonb; again jsonb;
 delivery jsonb; test_endpoint text := 'https://web.push.apple.com/test-'||extensions.gen_random_uuid();
begin
 begin
  delete from squash_private.push_dispatch_config;
  admin_token:=encode(extensions.gen_random_bytes(32),'hex');
  player_token:=encode(extensions.gen_random_bytes(32),'hex');
  insert into squash_private.tokens values
   (encode(extensions.digest(admin_token,'sha256'),'hex'),'alex',now()+interval '1 minute'),
   (encode(extensions.digest(player_token,'sha256'),'hex'),'andrey',now()+interval '1 minute');
  perform public.sp_push_subscribe(player_token,jsonb_build_object('endpoint',test_endpoint,'keys',jsonb_build_object('p256dh',repeat('A',87),'auth',repeat('B',22))));
  blocked:=false;
  begin perform public.sp_push_subscribe(player_token,'{"endpoint":"http://127.0.0.1/internal","keys":{"p256dh":"bad","auth":"bad"}}'); exception when others then blocked:=true; end;
  if not blocked then raise exception 'FAIL: unsafe subscription endpoint'; end if;
  if has_function_privilege('anon','public.sp_claim_push_batch(integer)','execute') then raise exception 'FAIL: public queue access'; end if;
  invitation_id:=extensions.gen_random_uuid();
  perform public.sp_invite_to_game(admin_token,invitation_id,array['andrey'],now()+interval '1 day','Тестовый корт');
  perform public.sp_invite_to_game(admin_token,invitation_id,array['andrey'],now()+interval '1 day','Тестовый корт');
  if (select count(*) from squash_private.notifications where event_key='invite:'||invitation_id)<>1 then raise exception 'FAIL: duplicate invitation'; end if;
  if not exists(select 1 from jsonb_array_elements(public.sp_notification_feed(player_token,test_endpoint)->'items') n where n->>'kind'='invitation') then raise exception 'FAIL: invitation feed'; end if;
  if (public.sp_notification_feed(admin_token,test_endpoint)->>'deviceEnabled')::boolean then raise exception 'FAIL: subscription leaked to different player'; end if;
  perform public.sp_notification_preferences(player_token,false,true,true);
  invitation_id:=extensions.gen_random_uuid();
  perform public.sp_invite_to_game(admin_token,invitation_id,array['andrey'],now()+interval '1 day','');
  if exists(select 1 from squash_private.push_deliveries d join squash_private.notifications n on n.id=d.notification_id where n.event_key='invite:'||invitation_id) then raise exception 'FAIL: muted invitation queued'; end if;
  perform public.sp_notification_preferences(player_token,true,true,true);
  session_id:=extensions.gen_random_uuid()::text; match_id:=extensions.gen_random_uuid()::text;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,'{sessions}',(snapshot->'sessions')||jsonb_build_array(jsonb_build_object('id',session_id,'players',jsonb_build_array('alex','andrey'),'date',to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD'),'rotation','round','timer',false,'historical',false,'started',0,'ended',null)));
  snapshot:=jsonb_set(snapshot,'{matches}',(snapshot->'matches')||jsonb_build_array(jsonb_build_object('id',match_id,'session',session_id,'date',to_char(now() at time zone 'Asia/Yekaterinburg','YYYY-MM-DD'),'players',jsonb_build_array('alex','andrey'),'games','[]'::jsonb,'single',false,'closed',false)));
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if (select count(*) from squash_private.notifications where event_key='training:'||session_id and player_id='andrey')<>1 then raise exception 'FAIL: training notification'; end if;
  if exists(select 1 from squash_private.notifications where event_key='training:'||session_id and player_id='alex') then raise exception 'FAIL: actor notified'; end if;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,array['matches',(jsonb_array_length(snapshot->'matches')-1)::text,'games'],'[[11,9]]');
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if not exists(select 1 from squash_private.notifications where event_key like 'result:'||match_id||':%' and player_id='andrey' and body like '%11:9%') then raise exception 'FAIL: game result'; end if;
  select count(*) into existing_count from squash_private.notifications;
  snapshot:=public.sp_read(admin_token)->'state';
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if (select count(*) from squash_private.notifications)<>existing_count then raise exception 'FAIL: unchanged score notified'; end if;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,array['matches',(jsonb_array_length(snapshot->'matches')-1)::text,'games'],'[[11,9],[11,6],[11,8]]');
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if not exists(select 1 from squash_private.notifications where event_key like 'result:'||match_id||':%' and title='Матч завершён') then raise exception 'FAIL: match completion'; end if;
  select count(*) into existing_count from squash_private.notifications;
  snapshot:=public.sp_read(admin_token)->'state';
  snapshot:=jsonb_set(snapshot,array['sessions',(jsonb_array_length(snapshot->'sessions')-1)::text,'historical'],'true');
  snapshot:=jsonb_set(snapshot,array['matches',(jsonb_array_length(snapshot->'matches')-1)::text,'games'],'[[11,9],[11,6]]');
  perform public.sp_write(admin_token,(snapshot->>'version')::int,snapshot);
  if (select count(*) from squash_private.notifications)<>existing_count then raise exception 'FAIL: historical result notified'; end if;
  claim:=public.sp_claim_push_batch(30);
  if jsonb_array_length(claim)<3 then raise exception 'FAIL: queue delivery missing'; end if;
  again:=public.sp_claim_push_batch(30);
  if exists(select 1 from jsonb_array_elements(claim) a join jsonb_array_elements(again) b on a->>'id'=b->>'id') then raise exception 'FAIL: duplicate active lease'; end if;
  delivery:=claim->0;
  perform public.sp_finish_push((delivery->>'id')::bigint,(delivery->>'lease')::uuid,503);
  if (select state from squash_private.push_deliveries where id=(delivery->>'id')::bigint)<>'pending' then raise exception 'FAIL: transient retry'; end if;
  update squash_private.push_deliveries set next_attempt=now()-interval '1 second' where id=(delivery->>'id')::bigint;
  again:=public.sp_claim_push_batch(30);
  select value into delivery from jsonb_array_elements(again) where value->>'id'=claim->0->>'id';
  if delivery is null then raise exception 'FAIL: retry not claimed'; end if;
  perform public.sp_finish_push((delivery->>'id')::bigint,(claim->0->>'lease')::uuid,200);
  if (select state from squash_private.push_deliveries where id=(delivery->>'id')::bigint)<>'sending' then raise exception 'FAIL: stale lease completed'; end if;
  perform public.sp_finish_push((delivery->>'id')::bigint,(delivery->>'lease')::uuid,410);
  if (select active from squash_private.push_subscriptions where push_subscriptions.endpoint=test_endpoint) then raise exception 'FAIL: expired subscription retained'; end if;
  raise sqlstate 'ZX001';
 exception when sqlstate 'ZX001' then null;
 end;
end $test$;
