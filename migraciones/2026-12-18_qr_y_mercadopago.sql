-- GYMPRO · migración: ingreso con QR y cobro con Mercado Pago (18/12/2026)
-- Para una base que ya tiene cargado gympro_nube.sql: pegar completo en Supabase > SQL Editor > Run.
-- Se puede correr más de una vez. No borra datos. Si la base es nueva, alcanza con gympro_nube.sql (ya trae esto).

-- ===== Ingreso con QR y cobro con Mercado Pago =====
-- Cada socio tiene un secreto propio para firmar su QR (el QR cambia cada 30 segundos).
alter table gp_members add column if not exists qr_secret text not null default encode(extensions.gen_random_bytes(16),'hex');
-- El Access Token de Mercado Pago de cada gimnasio. Nunca vuelve a la app: solo lo leen las funciones del servidor.
create table if not exists gp_gym_secrets(gym uuid primary key references gp_gyms on delete cascade, mp_token text, updated timestamptz not null default now());
create table if not exists gp_mp_orders(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, member uuid not null references gp_members on delete cascade,
  kind text not null check(kind in('cuota','saldo')), plan uuid references gp_plans on delete set null, amount numeric(12,2) not null check(amount>0), title text not null, by_name text,
  status text not null default 'nuevo', payment_id text unique, created timestamptz not null default now(), paid timestamptz);
create index if not exists gp_mp_orders_i on gp_mp_orders(gym,created desc);
alter table gp_gym_secrets enable row level security; alter table gp_mp_orders enable row level security;

-- Recepción lee el QR del socio: valida la firma y, si puede pasar, registra el ingreso del día.
create or replace function gp_adm_checkin(p_token text,p_code text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; p text[]:=string_to_array(trim(coalesce(p_code,'')),'.'); m gp_members; l gp_plans; h date:=gp__today(); st text; n int; plata boolean; begin
  select * into w from gp__adm(p_token,'{dueno,recepcion,profe}'); plata:=w.role<>'profe';
  if coalesce(array_length(p,1),0)<>4 or p[1]<>'GP1' or p[2]!~'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or p[3]!~'^[0-9]{1,12}$' or p[4]!~'^[0-9a-f]{16}$' then return jsonb_build_object('state','qr'); end if;
  select * into m from gp_members where id=p[2]::uuid and gym=w.gym;
  if m.id is null or left(encode(hmac(m.id::text||'.'||p[3],m.qr_secret,'sha256'),'hex'),16)<>p[4] then return jsonb_build_object('state','qr'); end if;
  if abs(floor(extract(epoch from now())/30)-p[3]::bigint)>10 then return jsonb_build_object('state','viejo','id',m.id,'name',m.name); end if;
  select * into l from gp_plans where id=m.plan;
  select count(*) into n from gp_visits where member=m.id and day>=date_trunc('week',h);
  if m.status='baja' then st:='baja'; elsif exists(select 1 from gp_visits where member=m.id and day=h) then st:='ya'; elsif m.expires is null then st:='sin'; elsif m.expires<h then st:='ven';
  else st:='ok'; insert into gp_visits(gym,member,day,by_name) values(w.gym,m.id,h,w.who||' (QR)') on conflict do nothing; n:=n+1; end if;
  return jsonb_build_object('state',st,'id',m.id,'name',m.name,'plan',l.name,'week',l.week,'wk',n,'expires',case when plata then m.expires end,'debt',case when plata then m.debt end); end $$;

-- El dueño conecta (o desconecta, con '') la cuenta de Mercado Pago del gimnasio.
create or replace function gp_adm_mp(p_token text,p_mp text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; t text:=trim(coalesce(p_mp,'')); begin select * into w from gp__adm(p_token,'{dueno}');
  if t='' then delete from gp_gym_secrets where gym=w.gym; update gp_gyms set cfg=cfg-'mp' where id=w.gym; return '{}'; end if;
  if length(t)>300 or t!~'^(APP_USR|TEST)-[A-Za-z0-9_-]{20,}$' then return jsonb_build_object('error','Eso no parece un Access Token de Mercado Pago. Empieza con APP_USR-.'); end if;
  insert into gp_gym_secrets(gym,mp_token) values(w.gym,t) on conflict(gym) do update set mp_token=excluded.mp_token,updated=now();
  update gp_gyms set cfg=cfg||'{"mp":true}' where id=w.gym; return '{}'; end $$;

-- Guardar la configuración del gimnasio sin pisar si Mercado Pago está conectado.
create or replace function gp_adm_gym(p_token text,p_name text,p_brand jsonb,p_cfg jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno}'); if length(p_brand::text)>300000 or length(p_cfg::text)>6000 then return jsonb_build_object('error','El logo es muy pesado.'); end if;
  if length(trim(coalesce(p_name,'')))<2 then return jsonb_build_object('error','Escribí el nombre del gimnasio.'); end if;
  update gp_gyms set name=left(trim(p_name),60),brand=p_brand,cfg=(coalesce(p_cfg,'{}')-'mp')||case when exists(select 1 from gp_gym_secrets where gym=w.gym and mp_token is not null) then '{"mp":true}'::jsonb else '{}'::jsonb end where id=w.gym; return '{}'; end $$;

-- Estado de un pago online. Lo puede ver el socio que lo pidió, el dueño o recepción.
create or replace function gp_mp_status(p_token text,p_order uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare k gp_tokens; o gp_mp_orders; begin
  select * into k from gp_tokens where hash=encode(digest(coalesce(p_token,''),'sha256'),'hex') and until>now(); if k.hash is null then raise exception 'SESION'; end if;
  if k.staff is not null and not exists(select 1 from gp_staff where id=k.staff and active and role in('dueno','recepcion')) then raise exception 'PERMISO'; end if;
  select * into o from gp_mp_orders where id=p_order and gym=k.gym and (k.member is null or member=k.member);
  if o.id is null then return jsonb_build_object('status','no'); end if;
  return jsonb_build_object('status',o.status,'expires',(select expires from gp_members where id=o.member)); end $$;

-- Solo para el servidor (Edge Function mp-checkout): arma la orden de pago y devuelve el token de MP del gimnasio.
create or replace function gp__mp_order(p_token text,p_kind text,p_member uuid,p_plan uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare k gp_tokens; quien text; m gp_members; l gp_plans; t text; a numeric; ti text; o uuid; begin
  select * into k from gp_tokens where hash=encode(digest(coalesce(p_token,''),'sha256'),'hex') and until>now(); if k.hash is null then return jsonb_build_object('error','Tu sesión venció. Volvé a entrar.'); end if;
  if p_kind not in('cuota','saldo') then return jsonb_build_object('error','Pago no válido.'); end if;
  if k.member is not null then select * into m from gp_members where id=k.member; quien:='Socio desde la app';
  else if k.staff is null then quien:='Dueño'; else select name into quien from gp_staff where id=k.staff and active and role in('dueno','recepcion'); if quien is null then return jsonb_build_object('error','No tenés permiso para cobrar.'); end if; end if;
    select * into m from gp_members where id=p_member and gym=k.gym; end if;
  if m.id is null then return jsonb_build_object('error','No encontramos al socio.'); end if;
  select mp_token into t from gp_gym_secrets where gym=k.gym; if t is null then return jsonb_build_object('error','El gimnasio todavía no conectó Mercado Pago.'); end if;
  if m.status='baja' then return jsonb_build_object('error','Está dado de baja.'); end if;
  if (select count(*) from gp_mp_orders where gym=k.gym and created>now()-interval '1 hour')>=60 or (select count(*) from gp_mp_orders where member=m.id and created>now()-interval '1 hour')>=10 then return jsonb_build_object('error','Se pidieron muchos pagos seguidos. Probá en un rato.'); end if;
  if p_kind='saldo' then if m.debt<=0 then return jsonb_build_object('error','No tiene saldo pendiente.'); end if; a:=m.debt; ti:='Saldo pendiente';
  else select * into l from gp_plans where id=case when k.member is null then coalesce(p_plan,m.plan) else m.plan end and gym=k.gym and active;
    if l.id is null then return jsonb_build_object('error',case when k.member is null then 'Primero hay que asignarle un plan.' else 'Pedí en recepción que te asignen un plan.' end); end if;
    if l.price<=0 then return jsonb_build_object('error','Ese plan no tiene precio cargado.'); end if; a:=l.price; ti:=l.name; end if;
  insert into gp_mp_orders(gym,member,kind,plan,amount,title,by_name) values(k.gym,m.id,p_kind,l.id,a,ti,quien) returning id into o;
  return jsonb_build_object('order',o,'gym',k.gym,'amount',a,'title',ti,'gym_name',(select name from gp_gyms where id=k.gym),'member_name',m.name,'token',t); end $$;

-- Solo para el servidor (Edge Function mp-webhook).
create or replace function gp__mp_token(p_gym uuid) returns text language sql stable security definer set search_path=public,extensions as $$ select mp_token from gp_gym_secrets where gym=p_gym $$;

-- Solo para el servidor: aplica un pago que Mercado Pago confirmó. Si llega dos veces, la segunda no hace nada.
create or replace function gp__mp_apply(p_order uuid,p_gym uuid,p_payment text,p_status text,p_amount numeric,p_currency text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare o gp_mp_orders; m gp_members; l gp_plans; h date:=gp__today(); d0 date; d1 date; begin
  select * into o from gp_mp_orders where id=p_order and gym=p_gym for update;
  if o.id is null then return jsonb_build_object('ok',false,'why','No existe esa orden'); end if;
  if o.status='pagado' then return jsonb_build_object('ok',true,'dup',true); end if;
  if coalesce(p_status,'')<>'approved' then update gp_mp_orders set status=left(coalesce(p_status,'?'),20) where id=o.id and status<>'revisar'; return jsonb_build_object('ok',true,'status',p_status); end if;
  if exists(select 1 from gp_mp_orders where payment_id=p_payment and id<>o.id) then return jsonb_build_object('ok',false,'why','Ese pago ya se usó en otra orden'); end if;
  if coalesce(p_currency,'')<>'ARS' or p_amount is null or p_amount<o.amount then update gp_mp_orders set status='revisar',payment_id=p_payment where id=o.id; return jsonb_build_object('ok',true,'status','revisar'); end if;
  select * into m from gp_members where id=o.member for update;
  if o.kind='cuota' then select * into l from gp_plans where id=o.plan;
    if l.id is null then update gp_mp_orders set status='revisar',payment_id=p_payment where id=o.id; return jsonb_build_object('ok',true,'status','revisar'); end if;
    if l.unit='mes' then d0:=case when m.expires>=h then m.expires else h end; d1:=(d0+make_interval(months=>l.qty))::date;
    else d0:=case when m.expires>=h then m.expires else h-1 end; d1:=d0+l.qty; end if;
    insert into gp_moves(gym,day,kind,cat,method,amount,member,plan,note,by_name,meta) values(o.gym,h,'in','Cuota','Mercado Pago',o.amount,m.id,l.id,'Pago online '||p_payment,'Mercado Pago',jsonb_build_object('prev',m.expires,'new',d1,'debt',0,'mp',p_payment));
    update gp_members set expires=d1,plan=l.id,status='activo',left_day=null where id=m.id;
  else insert into gp_moves(gym,day,kind,cat,method,amount,member,note,by_name,meta) values(o.gym,h,'in','Pago de deuda','Mercado Pago',o.amount,m.id,'Pago online '||p_payment,'Mercado Pago',jsonb_build_object('mp',p_payment));
    update gp_members set debt=greatest(0,debt-o.amount) where id=m.id; end if;
  update gp_mp_orders set status='pagado',payment_id=p_payment,paid=now() where id=o.id; return jsonb_build_object('ok',true,'status','pagado'); end $$;

-- Lo que ve el socio al entrar: ahora suma su QR, si el gimnasio cobra con Mercado Pago y su plan.
create or replace function gp_me(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  return jsonb_build_object(
    'gym',(select name from gp_gyms where id=w.gym),'brand',(select brand from gp_gyms where id=w.gym),
    'member',(select jsonb_build_object('id',id,'name',name,'profile',profile,'social',social,'rank',rank,'expires',expires,'debt',debt,'coach',coach,'qr',qr_secret) from gp_members where id=w.member),
    'mp',exists(select 1 from gp_gym_secrets where gym=w.gym and mp_token is not null),
    'plan',(select jsonb_build_object('id',l.id,'name',l.name,'price',l.price,'unit',l.unit,'qty',l.qty) from gp_members m join gp_plans l on l.id=m.plan where m.id=w.member),
    'machines',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'muscle',muscle) order by pos),'[]') from gp_machines where gym=w.gym and active),
    'sessions',(select coalesce(jsonb_agg(data order by started desc),'[]') from (select data,started from gp_sessions where member=w.member order by started desc limit 500) q),
    'asks',(select coalesce(jsonb_agg(jsonb_build_object('id',s.id,'name',gp__short(m.name),'machine',k.name,'day',s.day)),'[]') from gp_shares s join gp_members m on m.id=s.a join gp_machines k on k.id=s.machine where s.b=w.member and s.ok is null),
    'partners',(select coalesce(jsonb_agg(jsonb_build_object('name',gp__short(m.name),'times',n,'last',l) order by n desc),'[]') from (select case when a=w.member then b else a end o,count(*) n,max(day) l from gp_shares where ok and w.member in (a,b) group by 1) q join gp_members m on m.id=q.o),
    'shares',(select coalesce(jsonb_agg(jsonb_build_object('day',s.day,'machine',k.name,'name',gp__short(m.name))),'[]') from gp_shares s join gp_members m on m.id=case when s.a=w.member then s.b else s.a end join gp_machines k on k.id=s.machine where s.ok and w.member in (s.a,s.b)),
    'ranking',gp__rank(w.gym,gp__today(),w.member),'prev',gp__rank(w.gym,(gp__today()-interval '1 month')::date,w.member)); end $$;

-- Permisos (igual que en gympro_nube.sql)
do $$ declare f record; begin
  for f in select p.oid::regprocedure s,p.proname n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname like 'gp\_%' loop
    execute 'revoke all on function '||f.s||' from public,anon,authenticated';
    if f.n not like 'gp\_\_%' and f.n<>'gp_nuevo_gimnasio' then execute 'grant execute on function '||f.s||' to anon,authenticated'; end if;
  end loop; end $$;
revoke all on gp_plans,gp_staff,gp_cash,gp_moves,gp_visits,gp_classes,gp_books,gp_gyms,gp_members,gp_tokens,gp_machines,gp_sessions,gp_uses,gp_shares,gp_gym_secrets,gp_mp_orders from anon,authenticated;
-- Las funciones gp__mp_* solo las usa el servidor (Edge Functions de Mercado Pago).
grant execute on function gp__mp_order(text,text,uuid,uuid),gp__mp_token(uuid),gp__mp_apply(uuid,uuid,text,text,numeric,text) to service_role;

