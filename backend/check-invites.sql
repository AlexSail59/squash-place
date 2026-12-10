-- All test records are rolled back by the inner exception block.
do $test$
declare
 admin_token text;
 player_token text;
 invitation jsonb;
 second_invitation jsonb;
 registered text;
 code text;
 rejected boolean;
begin
 begin
  admin_token := encode(extensions.gen_random_bytes(32),'hex');
  player_token := encode(extensions.gen_random_bytes(32),'hex');
  insert into squash_private.tokens values
   (encode(extensions.digest(admin_token,'sha256'),'hex'),'alex',now()+interval '1 minute'),
   (encode(extensions.digest(player_token,'sha256'),'hex'),'andrey',now()+interval '1 minute');
  rejected := false;
  begin perform public.sp_create_invite(player_token); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL non-admin invitation'; end if;
  invitation := public.sp_create_invite(admin_token);
  code := invitation->>'code';
  rejected := false;
  begin perform public.sp_accept_invite(code,'Invite Test','🙂',null); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL empty PIN accepted'; end if;
  rejected := false;
  begin perform public.sp_accept_invite(code,'Алекс','🙂','123456'); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL duplicate name accepted'; end if;
  registered := public.sp_accept_invite(code,'Invite Test','🙂','987654');
  if (public.sp_read(registered)->'player'->>'admin')::boolean then raise exception 'FAIL registered as admin'; end if;
  if public.sp_read(registered)->'player'->>'name'<>'Invite Test' then raise exception 'FAIL automatic login'; end if;
  if public.sp_login('Invite Test','987654') is null then raise exception 'FAIL personal PIN'; end if;
  rejected := false;
  begin perform public.sp_accept_invite(code,'Invite Test 2','🙂','123456'); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL invitation reusable'; end if;
  second_invitation := public.sp_create_invite(admin_token);
  update squash_private.invites set expires=now()-interval '1 second'
   where token_hash=encode(extensions.digest(second_invitation->>'code','sha256'),'hex');
  rejected := false;
  begin perform public.sp_accept_invite(second_invitation->>'code','Invite Test 2','🙂','123456'); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL expired invitation'; end if;
  rejected := false;
  begin perform public.sp_accept_invite(null,'Invite Test 2','🙂','123456'); exception when others then rejected := true; end;
  if not rejected then raise exception 'FAIL null invitation'; end if;
  raise sqlstate 'ZX001';
 exception when sqlstate 'ZX001' then null;
 end;
end $test$;
