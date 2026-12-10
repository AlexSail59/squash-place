begin;
create table if not exists squash_private.invites (
 token_hash text primary key,
 created_by text not null references squash_private.players(id),
 expires timestamptz not null,
 used_at timestamptz
);

create or replace function public.sp_create_invite(p_token text)
returns jsonb language plpgsql security definer set search_path='' as $$
declare
 actor squash_private.players;
 secret text;
 deadline timestamptz := now() + interval '7 days';
begin
 actor := squash_private.identity(p_token);
 if actor.id is null or not actor.admin then
  raise exception 'Приглашать игроков может администратор';
 end if;
 secret := encode(extensions.gen_random_bytes(32),'hex');
 insert into squash_private.invites(token_hash,created_by,expires)
 values(encode(extensions.digest(secret,'sha256'),'hex'),actor.id,deadline);
 return jsonb_build_object('code',secret,'expires',deadline);
end $$;

create or replace function public.sp_accept_invite(
 p_invite text,p_name text,p_avatar text,p_pin text
) returns text language plpgsql security definer set search_path='' as $$
declare
 invitation squash_private.invites;
 player_id text;
 session_token text;
begin
 if p_invite is null or p_invite !~ '^[a-f0-9]{64}$' then
  raise exception 'Приглашение недействительно или уже использовано. Попросите новую ссылку';
 end if;
 select * into invitation from squash_private.invites
 where token_hash=encode(extensions.digest(p_invite,'sha256'),'hex') for update;
 if invitation.token_hash is null or invitation.expires<=now() or invitation.used_at is not null then
  raise exception 'Приглашение недействительно или уже использовано. Попросите новую ссылку';
 end if;
 if p_name is null or length(trim(p_name)) not between 1 and 40
    or p_avatar is null or length(trim(p_avatar)) not between 1 and 8
    or p_pin is null or p_pin !~ '^[0-9]{6,12}$' then
  raise exception 'Укажите имя, эмодзи и PIN из 6–12 цифр';
 end if;
 player_id := extensions.gen_random_uuid()::text;
 begin
  insert into squash_private.players(id,name,avatar,admin,pin_hash)
  values(player_id,trim(p_name),trim(p_avatar),false,extensions.crypt(p_pin,extensions.gen_salt('bf',10)));
 exception when unique_violation then
  raise exception 'Это имя уже занято. Выберите другое или войдите в существующий профиль';
 end;
 update squash_private.invites set used_at=now() where token_hash=invitation.token_hash;
 session_token := encode(extensions.gen_random_bytes(32),'hex');
 insert into squash_private.tokens(token_hash,player_id,expires)
 values(encode(extensions.digest(session_token,'sha256'),'hex'),player_id,now()+interval '7 days');
 update squash_private.store
 set data=jsonb_set(data,'{version}',to_jsonb((data->>'version')::int+1)) where id=1;
 return session_token;
end $$;

revoke all on function public.sp_create_invite(text),public.sp_accept_invite(text,text,text,text) from public;
grant execute on function public.sp_create_invite(text),public.sp_accept_invite(text,text,text,text) to anon;
commit;
