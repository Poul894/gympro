-- GYMPRO · base de datos del gimnasio (Supabase / Postgres)
-- Pegar completo en Supabase > SQL Editor > Run. Después crear cada gimnasio con la última línea.
-- Ninguna tabla se puede leer desde afuera: todo pasa por las funciones gp_*, que piden sesión.

create schema if not exists extensions;
create extension if not exists pgcrypto with schema extensions;

create table if not exists gp_gyms(id uuid primary key default gen_random_uuid(), code text unique not null, name text not null, key_hash text not null, fails int not null default 0, locked timestamptz, brand jsonb not null default '{}', cfg jsonb not null default '{}');
create table if not exists gp_plans(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, name text not null, price numeric(12,2) not null default 0, unit text not null default 'mes' check(unit in('mes','dia')), qty int not null default 1, week int, active boolean not null default true, pos bigserial);
create table if not exists gp_staff(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, name text not null, role text not null check(role in('dueno','recepcion','profe')), key_hash text not null, active boolean not null default true, fails int not null default 0, locked timestamptz);
create table if not exists gp_members(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, phone text not null, name text not null, key_hash text not null,
  profile jsonb not null default '{}', social boolean not null default false, rank boolean not null default false, expires date, created timestamptz not null default now(), fails int not null default 0, locked timestamptz,
  info jsonb not null default '{}', plan uuid references gp_plans on delete set null, debt numeric(12,2) not null default 0, status text not null default 'activo', left_day date, coach jsonb, unique(gym,phone));
create table if not exists gp_tokens(hash text primary key, gym uuid not null references gp_gyms on delete cascade, member uuid references gp_members on delete cascade, staff uuid references gp_staff on delete cascade, until timestamptz not null default now()+interval '90 days');
create table if not exists gp_machines(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, name text not null, muscle text not null, active boolean not null default true, pos bigserial);
create table if not exists gp_sessions(id uuid primary key, member uuid not null references gp_members on delete cascade, gym uuid not null references gp_gyms on delete cascade, day date not null, started timestamptz not null, ended timestamptz, data jsonb not null);
create table if not exists gp_uses(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, member uuid not null references gp_members on delete cascade, machine uuid not null references gp_machines on delete cascade, day date not null, started timestamptz not null default now(), ended timestamptz);
create table if not exists gp_shares(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, machine uuid not null references gp_machines on delete cascade, day date not null, a uuid not null references gp_members on delete cascade, b uuid not null references gp_members on delete cascade, ok boolean, created timestamptz not null default now());
create table if not exists gp_cash(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, opened timestamptz not null default now(), opened_by text, start numeric(12,2) not null, closed timestamptz, closed_by text, counted numeric(12,2), expected numeric(12,2), note text);
create unique index if not exists gp_cash_una on gp_cash(gym) where closed is null;
create table if not exists gp_moves(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, at timestamptz not null default now(), day date not null, kind text not null check(kind in('in','out')), cat text not null, method text not null, amount numeric(12,2) not null, member uuid references gp_members on delete set null, plan uuid references gp_plans on delete set null, note text, by_name text, void text, cash uuid references gp_cash on delete set null, meta jsonb not null default '{}');
create index if not exists gp_moves_i on gp_moves(gym,day desc);
create table if not exists gp_visits(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, member uuid not null references gp_members on delete cascade, day date not null, at timestamptz not null default now(), by_name text, unique(member,day));
create index if not exists gp_visits_i on gp_visits(gym,day desc);
create table if not exists gp_classes(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, name text not null, coach text, dow int[] not null, time text not null, mins int not null default 60, cap int not null, active boolean not null default true);
create table if not exists gp_books(class uuid not null references gp_classes on delete cascade, member uuid not null references gp_members on delete cascade, day date not null, present boolean, created timestamptz not null default now(), primary key(class,member,day));
create unique index if not exists gp_shares_uno on gp_shares(machine,day,least(a,b),greatest(a,b));
create index if not exists gp_sessions_i on gp_sessions(member,day desc);
create index if not exists gp_uses_i on gp_uses(gym,machine,started desc);

alter table gp_gyms enable row level security; alter table gp_members enable row level security; alter table gp_tokens enable row level security;
alter table gp_machines enable row level security; alter table gp_sessions enable row level security; alter table gp_uses enable row level security; alter table gp_shares enable row level security;
alter table gp_plans enable row level security; alter table gp_staff enable row level security; alter table gp_cash enable row level security; alter table gp_moves enable row level security; alter table gp_visits enable row level security; alter table gp_classes enable row level security; alter table gp_books enable row level security;

create or replace function gp__today() returns date language sql stable set search_path=public,extensions as $$ select (now() at time zone 'America/Argentina/Buenos_Aires')::date $$;
create or replace function gp__short(n text) returns text language sql immutable set search_path=public,extensions as $$ select split_part(trim(n),' ',1)||case when split_part(trim(n),' ',2)<>'' then ' '||left(split_part(trim(n),' ',2),1)||'.' else '' end $$;
create or replace function gp__phone(p text) returns text language sql immutable set search_path=public,extensions as $$ select regexp_replace(coalesce(p,''),'\D','','g') $$;
-- DNI normalizado: solo números, sin ceros adelante (el código del DNI a veces los trae).
create or replace function gp__dni(p text) returns text language sql immutable set search_path=public,extensions as $$ select nullif(ltrim(regexp_replace(coalesce(p,''),'\D','','g'),'0'),'') $$;
create or replace function gp__token(g uuid, m uuid) returns text language plpgsql security definer set search_path=public,extensions as $$
declare t text := encode(gen_random_bytes(24),'hex'); begin
  delete from gp_tokens where until<now();
  insert into gp_tokens(hash,gym,member) values(encode(digest(t,'sha256'),'hex'),g,m); return t; end $$;
create or replace function gp__who(t text, admin boolean, out gym uuid, out member uuid) language plpgsql security definer set search_path=public,extensions as $$ begin
  select k.gym,k.member into gym,member from gp_tokens k where k.hash=encode(digest(coalesce(t,''),'sha256'),'hex') and k.until>now() and (k.member is null)=admin;
  if gym is null then raise exception 'SESION'; end if; end $$;

create or replace function gp_gym(p_code text) returns jsonb language sql security definer set search_path=public,extensions as $$ select jsonb_build_object('name',name,'brand',brand) from gp_gyms where code=lower(trim(p_code)) $$;

create or replace function gp_signup(p_code text,p_phone text,p_key text,p_name text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare g uuid; m uuid; begin
  select id into g from gp_gyms where code=lower(trim(p_code)); if g is null then return jsonb_build_object('error','No existe un gimnasio con ese código.'); end if;
  if length(gp__phone(p_phone)) not between 8 and 15 then return jsonb_build_object('error','Revisá el número de celular.'); end if;
  if length(coalesce(p_key,'')) not between 6 and 72 then return jsonb_build_object('error','La clave necesita al menos 6 caracteres.'); end if;
  if length(trim(coalesce(p_name,''))) not between 2 and 60 then return jsonb_build_object('error','Escribí tu nombre.'); end if;
  insert into gp_members(gym,phone,name,key_hash) values(g,gp__phone(p_phone),trim(p_name),crypt(p_key,gen_salt('bf'))) on conflict do nothing returning id into m;
  if m is null then return jsonb_build_object('error','Ese celular ya tiene cuenta. Entrá con tu clave.'); end if;
  return jsonb_build_object('token',gp__token(g,m)); end $$;

create or replace function gp_login(p_code text,p_phone text,p_key text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare r gp_members; begin
  select m.* into r from gp_members m join gp_gyms g on g.id=m.gym where g.code=lower(trim(p_code)) and m.phone=gp__phone(p_phone) for update of m;
  if r.id is null then return jsonb_build_object('error','El celular o la clave no coinciden.'); end if;
  if r.locked>now() then return jsonb_build_object('error','Demasiados intentos. Probá en 15 minutos.'); end if;
  if r.status='baja' then return jsonb_build_object('error','Tu cuenta está dada de baja. Hablá con recepción.'); end if;
  if crypt(p_key,r.key_hash)<>r.key_hash then
    update gp_members set fails=case when fails>=4 then 0 else fails+1 end, locked=case when fails>=4 then now()+interval '15 minutes' end where id=r.id;
    return jsonb_build_object('error','El celular o la clave no coinciden.'); end if;
  update gp_members set fails=0,locked=null where id=r.id;
  return jsonb_build_object('token',gp__token(r.gym,r.id)); end $$;

create or replace function gp_logout(p_token text) returns jsonb language sql security definer set search_path=public,extensions as $$
  delete from gp_tokens where hash=encode(digest(coalesce(p_token,''),'sha256'),'hex'); select '{}'::jsonb $$;

-- Ranking del mes: 1 punto por máquina compartida por día, confirmada por los dos, solo entre quienes participan.
create or replace function gp__rank(g uuid, d date, me uuid) returns jsonb language sql stable security definer set search_path=public,extensions as $$
  select coalesce(jsonb_agg(jsonb_build_object('names',jsonb_build_array(gp__short(na),gp__short(nb)),'pts',pts,'days',days,'me',coalesce(me in (a1,b1),false)) order by pts desc,days desc,na),'[]') from (
    select least(s.a,s.b) a1,greatest(s.a,s.b) b1,min(x.name) na,min(y.name) nb,count(*) pts,count(distinct s.day) days
    from gp_shares s join gp_members x on x.id=least(s.a,s.b) join gp_members y on y.id=greatest(s.a,s.b)
    where s.gym=g and s.ok and x.rank and y.rank and s.day>=date_trunc('month',d) and s.day<date_trunc('month',d)+interval '1 month'
    group by 1,2 order by 5 desc limit 50) q $$;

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

create or replace function gp_profile(p_token text,p_profile jsonb,p_social boolean,p_rank boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  if length(p_profile::text)>20000 then raise exception 'GRANDE'; end if;
  update gp_members set profile=p_profile,social=p_social,rank=p_rank and p_social where id=w.member; return '{}'; end $$;

create or replace function gp_session(p_token text,p_data jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  if length(p_data::text)>60000 then raise exception 'GRANDE'; end if;
  insert into gp_sessions(id,member,gym,day,started,ended,data) values((p_data->>'id')::uuid,w.member,w.gym,(p_data->>'day')::date,(p_data->>'start')::timestamptz,(p_data->>'end')::timestamptz,p_data)
  on conflict(id) do update set ended=excluded.ended,data=excluded.data where gp_sessions.member=w.member; return '{}'; end $$;

create or replace function gp_session_del(p_token text,p_id uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false); delete from gp_sessions where id=p_id and member=w.member; return '{}'; end $$;

-- Marca que empecé (o dejé) una máquina y devuelve quién más la está usando, solo si los dos aceptaron mostrarse.
create or replace function gp_use(p_token text,p_machine uuid,p_on boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  if not exists(select 1 from gp_machines where id=p_machine and gym=w.gym) then raise exception 'MAQUINA'; end if;
  if p_on then
    update gp_uses set ended=now() where member=w.member and ended is null and machine<>p_machine;
    if not exists(select 1 from gp_uses where member=w.member and machine=p_machine and ended is null and started>now()-interval '2 hours') then
      update gp_uses set ended=now() where member=w.member and ended is null;
      insert into gp_uses(gym,member,machine,day) values(w.gym,w.member,p_machine,gp__today()); end if;
    insert into gp_visits(gym,member,day,by_name) values(w.gym,w.member,gp__today(),'App') on conflict do nothing;
  else update gp_uses set ended=now() where member=w.member and machine=p_machine and ended is null; end if;
  return jsonb_build_object('here',(select coalesce(jsonb_agg(distinct jsonb_build_object('id',m.id,'name',gp__short(m.name),'state',(select case when s.ok then 'ok' when s.ok is null then 'wait' else 'no' end from gp_shares s where s.machine=p_machine and s.day=gp__today() and least(s.a,s.b)=least(m.id,w.member) and greatest(s.a,s.b)=greatest(m.id,w.member)))),'[]')
    from gp_uses u join gp_members m on m.id=u.member where u.machine=p_machine and u.member<>w.member and m.social and (select social from gp_members where id=w.member)
    and u.started>now()-interval '45 minutes' and coalesce(u.ended,now())>now()-interval '10 minutes')); end $$;

create or replace function gp_share(p_token text,p_machine uuid,p_other uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  if (select count(*) from gp_members where id in(p_other,w.member) and gym=w.gym and social)<>2 or p_other=w.member
   or (select count(distinct member) from gp_uses where machine=p_machine and member in(p_other,w.member) and started>now()-interval '2 hours')<>2 then raise exception 'NO_COINCIDEN'; end if;
  insert into gp_shares(gym,machine,day,a,b) values(w.gym,p_machine,gp__today(),w.member,p_other) on conflict do nothing;
  -- si el otro ya me lo había pedido, queda confirmado
  update gp_shares set ok=true where machine=p_machine and day=gp__today() and a=p_other and b=w.member and ok is null; return '{}'; end $$;

create or replace function gp_answer(p_token text,p_id uuid,p_ok boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false); update gp_shares set ok=p_ok where id=p_id and b=w.member and ok is null; return '{}'; end $$;

-- ===================== ADMINISTRACIÓN DEL GIMNASIO =====================
-- Roles: dueno (todo), recepcion (socios, cobros, caja del día, ingresos, clases), profe (socios sin datos de plata, rutinas, clases, máquinas)
create or replace function gp__adm(t text, roles text[], out gym uuid, out staff uuid, out role text, out who text) language plpgsql security definer set search_path=public,extensions as $$ begin
  select k.gym,k.staff,case when k.staff is null then 'dueno' else s.role end,case when k.staff is null then 'Dueño' else s.name end into gym,staff,role,who
  from gp_tokens k left join gp_staff s on s.id=k.staff where k.hash=encode(digest(coalesce(t,''),'sha256'),'hex') and k.until>now() and k.member is null and (k.staff is null or s.active);
  if gym is null then raise exception 'SESION'; end if;
  if not role=any(roles) then raise exception 'PERMISO'; end if; end $$;

create or replace function gp_admin(p_code text,p_user text,p_key text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare r gp_gyms; s gp_staff; t text; begin
  select * into r from gp_gyms where code=lower(trim(p_code)) for update;
  if r.id is null then return jsonb_build_object('error','El código, el usuario o la clave no coinciden.'); end if;
  if trim(coalesce(p_user,''))='' then
    if r.locked>now() then return jsonb_build_object('error','Demasiados intentos. Probá en 15 minutos.'); end if;
    if crypt(p_key,r.key_hash)<>r.key_hash then update gp_gyms set fails=case when fails>=4 then 0 else fails+1 end,locked=case when fails>=4 then now()+interval '15 minutes' end where id=r.id;
      return jsonb_build_object('error','El código, el usuario o la clave no coinciden.'); end if;
    update gp_gyms set fails=0,locked=null where id=r.id; return jsonb_build_object('token',gp__token(r.id,null)); end if;
  select * into s from gp_staff where gym=r.id and lower(name)=lower(trim(p_user)) and active for update;
  if s.id is null then return jsonb_build_object('error','El código, el usuario o la clave no coinciden.'); end if;
  if s.locked>now() then return jsonb_build_object('error','Demasiados intentos. Probá en 15 minutos.'); end if;
  if crypt(p_key,s.key_hash)<>s.key_hash then update gp_staff set fails=case when fails>=4 then 0 else fails+1 end,locked=case when fails>=4 then now()+interval '15 minutes' end where id=s.id;
    return jsonb_build_object('error','El código, el usuario o la clave no coinciden.'); end if;
  update gp_staff set fails=0,locked=null where id=s.id; t:=gp__token(r.id,null);
  update gp_tokens set staff=s.id where hash=encode(digest(t,'sha256'),'hex'); return jsonb_build_object('token',t); end $$;

create or replace function gp_panel(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; h date:=gp__today(); g gp_gyms; plata boolean; begin select * into w from gp__adm(p_token,'{dueno,recepcion,profe}'); select * into g from gp_gyms where id=w.gym; plata:=w.role<>'profe';
  return jsonb_build_object('role',w.role,'who',w.who,'gym',g.name,'code',g.code,'brand',g.brand,'cfg',g.cfg,
    'plans',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'price',case when plata then price end,'unit',unit,'qty',qty,'week',week,'active',active) order by pos),'[]') from gp_plans where gym=w.gym),
    'members',(select coalesce(jsonb_agg(jsonb_build_object('id',m.id,'name',m.name,'phone',m.phone,'dni',m.info->>'dni','birth',m.info->>'birth','email',m.info->>'email','contact',m.info->>'contact','note',m.info->>'note','plan',m.plan,'expires',case when plata then m.expires end,'debt',case when plata then m.debt end,
       'status',m.status,'created',(m.created at time zone 'America/Argentina/Buenos_Aires')::date,'left',m.left_day,'care',coalesce((m.profile->>'care')::boolean,false),'coach',m.coach,'last',v.l,'month',coalesce(v.mo,0),'wk',coalesce(v.wk,0)) order by m.name),'[]')
       from gp_members m left join (select member,max(day) l,count(*) filter(where day>=date_trunc('month',h)) mo,count(*) filter(where day>=date_trunc('week',h)) wk from gp_visits where gym=w.gym group by 1) v on v.member=m.id where m.gym=w.gym),
    'moves',case when plata then (select coalesce(jsonb_agg(jsonb_build_object('id',id,'at',at,'day',day,'kind',kind,'cat',cat,'method',method,'amount',amount,'member',member,'plan',plan,'note',note,'by',by_name,'void',void,'cash',cash,'items',meta->'items') order by at desc),'[]') from gp_moves x where gym=w.gym
       and (w.role='dueno' and day>=(date_trunc('month',h)-interval '12 months') or day=h or cash=(select id from gp_cash where gym=w.gym and closed is null))) else '[]' end,
    'products',case when plata then (select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'price',price,'cost',case when w.role='dueno' then cost end,'stock',stock,'min',min,'active',active) order by lower(name)),'[]') from gp_products where gym=w.gym) else '[]' end,
    'cash',case when plata then (select coalesce(jsonb_agg(to_jsonb(c)-'gym' order by c.opened desc),'[]') from (select * from gp_cash where gym=w.gym and (w.role='dueno' or closed is null) order by opened desc limit 60) c) else '[]' end,
    'visits',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'member',member,'at',at,'day',day,'by',by_name) order by at desc),'[]') from gp_visits where gym=w.gym and day>h-60),
    'classes',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'coach',coach,'dow',dow,'time',time,'mins',mins,'cap',cap) order by time),'[]') from gp_classes where gym=w.gym and active),
    'books',(select coalesce(jsonb_agg(jsonb_build_object('class',b.class,'member',b.member,'day',b.day,'present',b.present) order by b.created),'[]') from gp_books b join gp_classes c on c.id=b.class where c.gym=w.gym and b.day between h-30 and h+14),
    'staff',case when w.role='dueno' then (select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'role',role,'active',active) order by name),'[]') from gp_staff where gym=w.gym) else '[]' end,
    'machines',(select coalesce(jsonb_agg(jsonb_build_object('id',k.id,'name',k.name,'muscle',k.muscle,'uses',(select count(*) from gp_uses u where u.machine=k.id and u.day>h-30),
       'who',(select coalesce(jsonb_agg(jsonb_build_object('name',q.name,'at',q.started,'on',q.ended is null and q.started>now()-interval '45 minutes') order by q.started desc),'[]') from (select m.name,u.started,u.ended from gp_uses u join gp_members m on m.id=u.member where u.machine=k.id order by u.started desc limit 8) q)) order by k.pos),'[]') from gp_machines k where k.gym=w.gym and k.active),
    'ranking',gp__rank(w.gym,h,null),'prev',gp__rank(w.gym,(h-interval '1 month')::date,null)); end $$;

create or replace function gp_adm_member(p_token text,p_id uuid,p jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; k text:=encode(gen_random_bytes(4),'hex'); ph text:=gp__phone(p->>'phone'); dn text:=gp__dni(p->>'dni'); i jsonb; m uuid; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  if length(trim(coalesce(p->>'name',''))) not between 2 and 60 then return jsonb_build_object('error','Escribí el nombre.'); end if;
  if length(ph) not between 8 and 15 then return jsonb_build_object('error','Revisá el número de celular.'); end if;
  if exists(select 1 from gp_members where gym=w.gym and phone=ph and id is distinct from p_id) then return jsonb_build_object('error','Ya hay un socio con ese celular.'); end if;
  if dn is not null and exists(select 1 from gp_members where gym=w.gym and gp__dni(info->>'dni')=dn and id is distinct from p_id) then return jsonb_build_object('error','Ya hay un socio con ese DNI.'); end if;
  if p->>'plan' is not null and not exists(select 1 from gp_plans where id=(p->>'plan')::uuid and gym=w.gym) then raise exception 'PLAN'; end if;
  -- consent: el día en que el socio aceptó que se guarden los datos leídos de su DNI. Al editar se conserva.
  i:=jsonb_strip_nulls(jsonb_build_object('dni',left(p->>'dni',20),'birth',p->>'birth','email',left(p->>'email',120),'contact',left(p->>'contact',120),'note',left(p->>'note',600),
    'consent',coalesce(case when p->>'consent' ~ '^\d{4}-\d{2}-\d{2}$' then p->>'consent' end,(select info->>'consent' from gp_members where id=p_id and gym=w.gym))));
  if p_id is null then insert into gp_members(gym,phone,name,key_hash,info,plan) values(w.gym,ph,trim(p->>'name'),crypt(k,gen_salt('bf')),i,(p->>'plan')::uuid) returning id into m; return jsonb_build_object('id',m,'key',k); end if;
  update gp_members set phone=ph,name=trim(p->>'name'),info=i,plan=(p->>'plan')::uuid,expires=case when p?'expires' then (p->>'expires')::date else expires end where id=p_id and gym=w.gym; return '{}'; end $$;

create or replace function gp_adm_status(p_token text,p_id uuid,p_status text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  update gp_members set status=p_status,left_day=case when p_status='baja' then gp__today() end where id=p_id and gym=w.gym and p_status in('activo','baja');
  if p_status='baja' then delete from gp_tokens where member=p_id and gym=w.gym; delete from gp_books b using gp_members m where b.member=m.id and m.id=p_id and m.gym=w.gym and b.day>=gp__today() and b.present is not true; end if; return '{}'; end $$;

create or replace function gp_adm_key(p_token text,p_id uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; k text := encode(gen_random_bytes(4),'hex'); begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  update gp_members set key_hash=crypt(k,gen_salt('bf')),fails=0,locked=null where id=p_id and gym=w.gym; if not found then raise exception 'SOCIO'; end if;
  delete from gp_tokens where member=p_id; return jsonb_build_object('key',k); end $$;

-- Cobro de cuota: registra el pago, corre el vencimiento y anota la deuda si pagó una parte. Todo junto o nada.
create or replace function gp_adm_charge(p_token text,p_member uuid,p_plan uuid,p_price numeric,p_amount numeric,p_method text,p_from date,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; m gp_members; l gp_plans; h date:=gp__today(); d0 date; d1 date; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  select * into m from gp_members where id=p_member and gym=w.gym for update; select * into l from gp_plans where id=p_plan and gym=w.gym;
  if m.id is null or l.id is null then raise exception 'SOCIO'; end if;
  if p_price is null or p_amount is null or p_price<=0 or p_amount<0 or p_amount>p_price or p_price>99999999 then return jsonb_build_object('error','Revisá el precio y lo que paga.'); end if;
  if l.unit='mes' then d0:=coalesce(p_from,case when m.expires>=h then m.expires else h end); d1:=(d0+make_interval(months=>l.qty))::date;
  else d0:=coalesce(p_from-1,case when m.expires>=h then m.expires else h-1 end); d1:=d0+l.qty; end if;
  insert into gp_moves(gym,day,kind,cat,method,amount,member,plan,note,by_name,cash,meta) values(w.gym,h,'in','Cuota',p_method,round(p_amount,2),m.id,l.id,left(p_note,300),w.who,(select id from gp_cash where gym=w.gym and closed is null),jsonb_build_object('prev',m.expires,'new',d1,'debt',p_price-p_amount));
  update gp_members set expires=d1,plan=l.id,debt=debt+round(p_price-p_amount,2),status='activo',left_day=null where id=m.id; return jsonb_build_object('expires',d1); end $$;

create or replace function gp_adm_debt(p_token text,p_member uuid,p_amount numeric,p_method text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; m gp_members; begin select * into w from gp__adm(p_token,'{dueno,recepcion}'); select * into m from gp_members where id=p_member and gym=w.gym for update;
  if p_amount is null or p_amount<=0 or p_amount>m.debt then return jsonb_build_object('error','El importe no puede superar la deuda.'); end if;
  insert into gp_moves(gym,day,kind,cat,method,amount,member,by_name,cash) values(w.gym,gp__today(),'in','Pago de deuda',p_method,round(p_amount,2),m.id,w.who,(select id from gp_cash where gym=w.gym and closed is null));
  update gp_members set debt=debt-round(p_amount,2) where id=m.id; return '{}'; end $$;

create or replace function gp_adm_move(p_token text,p_kind text,p_cat text,p_amount numeric,p_method text,p_day date,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; d date:=coalesce(p_day,gp__today()); begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  if p_amount is null or p_amount<=0 or p_amount>99999999 then return jsonb_build_object('error','Escribí el importe.'); end if;
  if d>gp__today() or (w.role<>'dueno' and d<>gp__today()) then return jsonb_build_object('error','Esa fecha no se puede usar.'); end if;
  insert into gp_moves(gym,day,kind,cat,method,amount,note,by_name,cash) values(w.gym,d,p_kind,left(p_cat,40),p_method,round(p_amount,2),left(p_note,300),w.who,case when d=gp__today() then (select id from gp_cash where gym=w.gym and closed is null) end); return '{}'; end $$;

-- Los movimientos no se borran: se anulan, con motivo. Solo el dueño.
create or replace function gp_adm_void(p_token text,p_id uuid,p_why text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; v gp_moves; begin select * into w from gp__adm(p_token,'{dueno}');
  if length(trim(coalesce(p_why,'')))<3 then return jsonb_build_object('error','Escribí el motivo.'); end if;
  select * into v from gp_moves where id=p_id and gym=w.gym and void is null for update; if v.id is null then return jsonb_build_object('error','Ya estaba anulado.'); end if;
  update gp_moves set void=left(trim(p_why),200) where id=v.id;
  if v.cat='Cuota' and v.member is not null and v.meta?'new' then update gp_members set expires=case when expires=(v.meta->>'new')::date then (v.meta->>'prev')::date else expires end,debt=greatest(0,debt-(v.meta->>'debt')::numeric) where id=v.member; end if;
  if v.cat='Pago de deuda' and v.member is not null then update gp_members set debt=debt+v.amount where id=v.member; end if;
  if v.cat='Kiosco' and v.meta?'items' then update gp_products p set stock=p.stock+(x->>'q')::int from jsonb_array_elements(v.meta->'items') x where p.id=(x->>'p')::uuid and p.gym=w.gym; end if; return '{}'; end $$;

create or replace function gp_adm_cash(p_token text,p_op text,p_amount numeric,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; c gp_cash; e numeric; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  if p_amount is null or p_amount<0 then return jsonb_build_object('error','Escribí el importe.'); end if;
  select * into c from gp_cash where gym=w.gym and closed is null for update;
  if p_op='open' then if c.id is not null then return jsonb_build_object('error','La caja ya está abierta.'); end if;
    insert into gp_cash(gym,opened_by,start) values(w.gym,w.who,p_amount); return '{}'; end if;
  if c.id is null then return jsonb_build_object('error','No hay una caja abierta.'); end if;
  select c.start+coalesce(sum(case kind when 'in' then amount else -amount end),0) into e from gp_moves where cash=c.id and void is null and method='Efectivo';
  update gp_cash set closed=now(),closed_by=w.who,counted=p_amount,expected=e,note=left(p_note,300) where id=c.id; return jsonb_build_object('diff',p_amount-e); end $$;

create or replace function gp_adm_visit(p_token text,p_member uuid,p_on boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,recepcion,profe}'); if not exists(select 1 from gp_members where id=p_member and gym=w.gym) then raise exception 'SOCIO'; end if;
  if p_on then insert into gp_visits(gym,member,day,by_name) values(w.gym,p_member,gp__today(),w.who) on conflict do nothing; else delete from gp_visits where member=p_member and day=gp__today(); end if; return '{}'; end $$;

create or replace function gp_adm_plan(p_token text,p_id uuid,p jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno}');
  if length(trim(coalesce(p->>'name','')))<2 or coalesce((p->>'price')::numeric,-1)<0 or coalesce((p->>'qty')::int,0) not between 1 and 366 then return jsonb_build_object('error','Completá nombre, precio y duración.'); end if;
  if p_id is null then insert into gp_plans(gym,name,price,unit,qty,week) values(w.gym,left(trim(p->>'name'),60),(p->>'price')::numeric,p->>'unit',(p->>'qty')::int,(p->>'week')::int);
  else update gp_plans set name=left(trim(p->>'name'),60),price=(p->>'price')::numeric,unit=p->>'unit',qty=(p->>'qty')::int,week=(p->>'week')::int,active=coalesce((p->>'active')::boolean,true) where id=p_id and gym=w.gym; end if; return '{}'; end $$;

create or replace function gp_adm_staff(p_token text,p_id uuid,p_name text,p_role text,p_active boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; k text:=encode(gen_random_bytes(5),'hex'); begin select * into w from gp__adm(p_token,'{dueno}');
  if length(trim(coalesce(p_name,'')))<2 or p_role not in('dueno','recepcion','profe') then return jsonb_build_object('error','Escribí el nombre.'); end if;
  if exists(select 1 from gp_staff where gym=w.gym and lower(name)=lower(trim(p_name)) and id is distinct from p_id) then return jsonb_build_object('error','Ya hay un usuario con ese nombre.'); end if;
  if p_id is null then insert into gp_staff(gym,name,role,key_hash) values(w.gym,left(trim(p_name),40),p_role,crypt(k,gen_salt('bf'))); return jsonb_build_object('key',k); end if;
  update gp_staff set name=left(trim(p_name),40),role=p_role,active=p_active where id=p_id and gym=w.gym; if not p_active then delete from gp_tokens where staff=p_id; end if; return '{}'; end $$;
create or replace function gp_adm_staff_key(p_token text,p_id uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; k text:=encode(gen_random_bytes(5),'hex'); begin select * into w from gp__adm(p_token,'{dueno}');
  update gp_staff set key_hash=crypt(k,gen_salt('bf')),fails=0,locked=null where id=p_id and gym=w.gym; delete from gp_tokens where staff=p_id and gym=w.gym; return jsonb_build_object('key',k); end $$;

create or replace function gp_adm_machine(p_token text,p_id uuid,p_name text,p_muscle text,p_active boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,profe}');
  if p_id is null then insert into gp_machines(gym,name,muscle) values(w.gym,left(trim(p_name),60),p_muscle);
  else update gp_machines set name=left(trim(p_name),60),muscle=p_muscle,active=p_active where id=p_id and gym=w.gym; end if; return '{}'; end $$;

create or replace function gp_adm_class(p_token text,p_id uuid,p jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; d int[]; begin select * into w from gp__adm(p_token,'{dueno,recepcion}'); select coalesce(array_agg(x::int),'{}') into d from jsonb_array_elements_text(p->'dow') x;
  if length(trim(coalesce(p->>'name','')))<2 or coalesce(p->>'time','')!~'^\d\d:\d\d$' or cardinality(d)=0 or coalesce((p->>'cap')::int,0) not between 1 and 500 then return jsonb_build_object('error','Completá nombre, días, hora y cupo.'); end if;
  if p_id is null then insert into gp_classes(gym,name,coach,dow,time,mins,cap) values(w.gym,left(trim(p->>'name'),60),left(p->>'coach',60),d,p->>'time',(p->>'mins')::int,(p->>'cap')::int);
  else update gp_classes set name=left(trim(p->>'name'),60),coach=left(p->>'coach',60),dow=d,time=p->>'time',mins=(p->>'mins')::int,cap=(p->>'cap')::int,active=coalesce((p->>'active')::boolean,true) where id=p_id and gym=w.gym; end if; return '{}'; end $$;

-- Anota con el cupo bloqueado: dos personas no pueden tomar el último lugar.
create or replace function gp__book(g uuid,c uuid,m uuid,d date) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare k gp_classes; begin select * into k from gp_classes where id=c and gym=g and active for update;
  if k.id is null or not extract(dow from d)::int=any(k.dow) or d<gp__today() or d>gp__today()+14 then return jsonb_build_object('error','Esa clase no está disponible.'); end if;
  if exists(select 1 from gp_books where class=c and member=m and day=d) then return '{}'; end if;
  if (select count(*) from gp_books where class=c and day=d)>=k.cap then return jsonb_build_object('error','La clase está completa.'); end if;
  insert into gp_books(class,member,day) values(c,m,d); return '{}'; end $$;
create or replace function gp_adm_book(p_token text,p_class uuid,p_member uuid,p_day date,p_op text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,recepcion,profe}');
  if not exists(select 1 from gp_members where id=p_member and gym=w.gym) or not exists(select 1 from gp_classes where id=p_class and gym=w.gym) then raise exception 'SOCIO'; end if;
  if p_op='add' then return gp__book(w.gym,p_class,p_member,p_day); elsif p_op='del' then delete from gp_books where class=p_class and member=p_member and day=p_day;
  else update gp_books set present=(p_op='si') where class=p_class and member=p_member and day=p_day; if p_op='si' and p_day=gp__today() then insert into gp_visits(gym,member,day,by_name) values(w.gym,p_member,p_day,w.who) on conflict do nothing; end if; end if; return '{}'; end $$;
create or replace function gp_classes_me(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false); return jsonb_build_object('classes',(select coalesce(jsonb_agg(jsonb_build_object('id',id,'name',name,'coach',coach,'dow',dow,'time',time,'mins',mins,'cap',cap) order by time),'[]') from gp_classes where gym=w.gym and active),
  'books',(select coalesce(jsonb_agg(jsonb_build_object('class',q.class,'day',q.day,'n',q.n,'me',q.me)),'[]') from (select b.class,b.day,count(*) n,bool_or(b.member=w.member) me from gp_books b join gp_classes c on c.id=b.class where c.gym=w.gym and b.day>=gp__today() group by 1,2) q)); end $$;
create or replace function gp_book(p_token text,p_class uuid,p_day date,p_on boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false); if p_on then return gp__book(w.gym,p_class,w.member,p_day); end if;
  delete from gp_books where class=p_class and member=w.member and day=p_day and day>=gp__today() and present is not true; return '{}'; end $$;

-- Ficha para el profe. El peso corporal no se envía: es privado del socio.
create or replace function gp_adm_training(p_token text,p_member uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,profe}'); return (select jsonb_build_object('profile',(m.profile-'weights'),'sessions',(select coalesce(jsonb_agg((data-'weight'-'water') order by started desc),'[]') from (select data,started from gp_sessions where member=m.id order by started desc limit 40) q)) from gp_members m where m.id=p_member and m.gym=w.gym); end $$;
create or replace function gp_adm_coach(p_token text,p_member uuid,p_week jsonb,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,profe}'); if length(p_week::text)>4000 then raise exception 'GRANDE'; end if;
  update gp_members set coach=jsonb_build_object('week',p_week,'note',left(p_note,600),'by',w.who,'at',now()) where id=p_member and gym=w.gym; return '{}'; end $$;

-- Solo para vos, desde el SQL Editor: crea un gimnasio con sus máquinas iniciales.
create or replace function gp_nuevo_gimnasio(p_name text,p_code text,p_key text) returns text language plpgsql security definer set search_path=public,extensions as $$
declare g uuid; begin
  if length(p_key)<8 then raise exception 'La clave del gimnasio necesita 8 caracteres o más'; end if;
  insert into gp_gyms(name,code,key_hash) values(p_name,lower(trim(p_code)),crypt(p_key,gen_salt('bf'))) returning id into g;
  insert into gp_machines(gym,name,muscle) select g,x->>0,x->>1 from jsonb_array_elements('[["Press de pecho sentado", "pecho"], ["Mariposa (pec deck)", "pecho"], ["Press banca", "pecho"], ["Press de hombros", "hombros"], ["Vuelos laterales en máquina", "hombros"], ["Hombro posterior", "hombros"], ["Curl de bíceps en máquina", "biceps"], ["Curl con polea", "biceps"], ["Extensión de tríceps en polea", "triceps"], ["Fondos asistidos", "triceps"], ["Curl de muñeca", "antebrazos"], ["Máquina de abdominales", "abdominales"], ["Elevación de piernas", "abdominales"], ["Prensa 45°", "cuadriceps"], ["Sillón de cuádriceps", "cuadriceps"], ["Sentadilla en Smith", "cuadriceps"], ["Máquina de aductores", "aductores"], ["Gemelos sentado", "gemelos"], ["Gemelos de pie", "gemelos"], ["Encogimientos de hombros", "trapecio"], ["Remo alto en polea", "trapecio"], ["Jalón al pecho", "dorsales"], ["Remo sentado", "dorsales"], ["Dominadas asistidas", "dorsales"], ["Banco de lumbares", "lumbares"], ["Patada de glúteo", "gluteos"], ["Hip thrust", "gluteos"], ["Camilla de isquios", "isquios"], ["Curl femoral sentado", "isquios"]]'::jsonb) x;
  insert into gp_plans(gym,name,unit,qty,week) values(g,'Mensual libre','mes',1,null),(g,'Mensual 3 veces por semana','mes',1,3),(g,'Trimestral','mes',3,null),(g,'Pase diario','dia',1,null); return 'Listo: '||p_name; end $$;

-- ===== Ingreso con QR y cobro con Mercado Pago =====
-- Cada socio tiene un secreto propio para firmar su QR (el QR cambia cada 30 segundos).
alter table gp_members add column if not exists qr_secret text not null default encode(extensions.gen_random_bytes(16),'hex');
-- El Access Token de Mercado Pago de cada gimnasio. Nunca vuelve a la app: solo lo leen las funciones del servidor.
create table if not exists gp_gym_secrets(gym uuid primary key references gp_gyms on delete cascade, mp_token text, updated timestamptz not null default now());
create table if not exists gp_mp_orders(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, member uuid references gp_members on delete cascade,
  kind text not null check(kind in('cuota','saldo','kiosco')), items jsonb, plan uuid references gp_plans on delete set null, amount numeric(12,2) not null check(amount>0), title text not null, by_name text,
  status text not null default 'nuevo', payment_id text unique, created timestamptz not null default now(), paid timestamptz);
create index if not exists gp_mp_orders_i on gp_mp_orders(gym,created desc);
alter table gp_gym_secrets enable row level security; alter table gp_mp_orders enable row level security;

-- Recepción lee el QR del socio: valida la firma y, si puede pasar, registra el ingreso del día.
create or replace function gp_adm_checkin(p_token text,p_code text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; c text:=trim(coalesce(p_code,'')); p text[]:=string_to_array(c,'.'); m gp_members; l gp_plans; h date:=gp__today(); st text; n int; plata boolean; via text:=' (QR)'; dn text; begin
  select * into w from gp__adm(p_token,'{dueno,recepcion,profe}'); plata:=w.role<>'profe';
  if c ~ '^DNI\.[0-9]{6,9}$' then dn:=gp__dni(substr(c,5)); via:=' (DNI)';
    select * into m from gp_members where gym=w.gym and gp__dni(info->>'dni')=dn order by status='baja',created limit 1;
    if m.id is null then return jsonb_build_object('state','nodni','dni',dn); end if;
  else
    if coalesce(array_length(p,1),0)<>4 or p[1]<>'GP1' or p[2]!~'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' or p[3]!~'^[0-9]{1,12}$' or p[4]!~'^[0-9a-f]{16}$' then return jsonb_build_object('state','qr'); end if;
    select * into m from gp_members where id=p[2]::uuid and gym=w.gym;
    if m.id is null or left(encode(hmac(m.id::text||'.'||p[3],m.qr_secret,'sha256'),'hex'),16)<>p[4] then return jsonb_build_object('state','qr'); end if;
    if abs(floor(extract(epoch from now())/30)-p[3]::bigint)>10 then return jsonb_build_object('state','viejo','id',m.id,'name',m.name); end if;
  end if;
  select * into l from gp_plans where id=m.plan;
  select count(*) into n from gp_visits where member=m.id and day>=date_trunc('week',h);
  if m.status='baja' then st:='baja'; elsif exists(select 1 from gp_visits where member=m.id and day=h) then st:='ya'; elsif m.expires is null then st:='sin'; elsif m.expires<h then st:='ven';
  else st:='ok'; insert into gp_visits(gym,member,day,by_name) values(w.gym,m.id,h,w.who||via) on conflict do nothing; n:=n+1; end if;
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
drop function if exists gp__mp_order(text,text,uuid,uuid);
create or replace function gp__mp_order(p_token text,p_kind text,p_member uuid,p_plan uuid,p_items jsonb default null) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare k gp_tokens; quien text; m gp_members; l gp_plans; t text; a numeric; ti text; o uuid; ki jsonb; begin
  select * into k from gp_tokens where hash=encode(digest(coalesce(p_token,''),'sha256'),'hex') and until>now(); if k.hash is null then return jsonb_build_object('error','Tu sesión venció. Volvé a entrar.'); end if;
  if p_kind not in('cuota','saldo','kiosco') then return jsonb_build_object('error','Pago no válido.'); end if;
  if p_kind='kiosco' then -- venta del kiosco: la cobra recepción o el dueño; el socio es opcional
    if k.member is not null then return jsonb_build_object('error','Pago no válido.'); end if;
    if k.staff is null then quien:='Dueño'; else select name into quien from gp_staff where id=k.staff and active and role in('dueno','recepcion'); if quien is null then return jsonb_build_object('error','No tenés permiso para cobrar.'); end if; end if;
    if p_member is not null then select * into m from gp_members where id=p_member and gym=k.gym; if m.id is null then return jsonb_build_object('error','No encontramos al socio.'); end if; end if;
    select mp_token into t from gp_gym_secrets where gym=k.gym; if t is null then return jsonb_build_object('error','El gimnasio todavía no conectó Mercado Pago.'); end if;
    if (select count(*) from gp_mp_orders where gym=k.gym and created>now()-interval '1 hour')>=60 then return jsonb_build_object('error','Se pidieron muchos pagos seguidos. Probá en un rato.'); end if;
    ki:=gp__kio(k.gym,p_items,false); if ki?'error' then return ki; end if;
    insert into gp_mp_orders(gym,member,kind,amount,title,by_name,items) values(k.gym,m.id,'kiosco',(ki->>'total')::numeric,left('Kiosco: '||(ki->>'title'),250),quien,ki->'items') returning id into o;
    return jsonb_build_object('order',o,'gym',k.gym,'amount',(ki->>'total')::numeric,'title',left('Kiosco: '||(ki->>'title'),250),'gym_name',(select name from gp_gyms where id=k.gym),'member_name',m.name,'token',t); end if;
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
  if o.kind='kiosco' then -- el stock se descuenta cuando Mercado Pago confirma
    update gp_products p set stock=p.stock-(x->>'q')::int from jsonb_array_elements(o.items) x where p.id=(x->>'p')::uuid and p.gym=o.gym;
    insert into gp_moves(gym,day,kind,cat,method,amount,member,note,by_name,meta) values(o.gym,h,'in','Kiosco','Mercado Pago',o.amount,o.member,left(substr(o.title,9)||'. Pago online '||p_payment,300),'Mercado Pago',jsonb_build_object('items',o.items,'mp',p_payment));
    update gp_mp_orders set status='pagado',payment_id=p_payment,paid=now() where id=o.id; return jsonb_build_object('ok',true,'status','pagado'); end if;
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

-- Carga inicial: el dueño pega su Excel y entran todos los socios de una. Devuelve cuántos entraron y cuáles no, con el motivo.
-- Los socios importados no tienen clave para la app: se la dan desde su ficha (Clave nueva) cuando la quieran.
create or replace function gp_adm_import(p_token text,p_rows jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; r jsonb; i int:=0; ok int:=0; sk jsonb:='[]'; ph text; dn text; pl uuid; e text; d numeric; begin select * into w from gp__adm(p_token,'{dueno}');
  if jsonb_typeof(p_rows) is distinct from 'array' or jsonb_array_length(p_rows)>500 then return jsonb_build_object('error','Mandá hasta 500 socios por vez.'); end if;
  for r in select x from jsonb_array_elements(p_rows) x loop i:=i+1; e:=null; pl:=null; ph:=gp__phone(r->>'phone'); dn:=gp__dni(r->>'dni');
    if length(trim(coalesce(r->>'name',''))) not between 2 and 60 then e:='Falta el nombre.';
    elsif length(ph) not between 8 and 15 then e:='Falta el celular o está incompleto.';
    elsif exists(select 1 from gp_members where gym=w.gym and phone=ph) then e:='Ya hay un socio con ese celular.';
    elsif dn is not null and exists(select 1 from gp_members where gym=w.gym and gp__dni(info->>'dni')=dn) then e:='Ya hay un socio con ese DNI.'; end if;
    if e is null then begin
      if coalesce(r->>'plan','')<>'' then select id into pl from gp_plans where gym=w.gym and id::text=r->>'plan'; end if;
      d:=round(coalesce(nullif(r->>'debt','')::numeric,0),2); if d<0 or d>99999999 then d:=0; end if;
      insert into gp_members(gym,phone,name,key_hash,info,plan,expires,debt) values(w.gym,ph,trim(r->>'name'),crypt(encode(gen_random_bytes(12),'hex'),gen_salt('bf')),
        jsonb_strip_nulls(jsonb_build_object('dni',left(r->>'dni',20),'birth',(nullif(r->>'birth','')::date)::text,'email',left(nullif(r->>'email',''),120),'note',left(nullif(r->>'note',''),600))),
        pl,nullif(r->>'expires','')::date,d);
    exception when others then e:='Revisá las fechas y montos de esa fila.'; end; end if;
    if e is null then ok:=ok+1; else sk:=sk||jsonb_build_array(jsonb_build_object('i',coalesce(r->>'i',i::text),'name',left(r->>'name',60),'error',e)); end if;
  end loop; return jsonb_build_object('ok',ok,'skip',sk); end $$;

-- Kiosco: productos con precio y stock. Cada venta es un ingreso de caja (rubro Kiosco) con el detalle en meta.items.
create table if not exists gp_products(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, name text not null, price numeric(12,2) not null default 0 check(price>=0),
  cost numeric(12,2) check(cost>=0), stock int not null default 0, min int not null default 3 check(min>=0), active boolean not null default true, created timestamptz not null default now());
create unique index if not exists gp_products_nombre on gp_products(gym,lower(name));
-- Entradas de mercadería y ajustes (rotura, vencido). Las ventas quedan en gp_moves.
create table if not exists gp_stock(id uuid primary key default gen_random_uuid(), gym uuid not null references gp_gyms on delete cascade, product uuid not null references gp_products on delete cascade, at timestamptz not null default now(),
  qty int not null, why text, by_name text, move uuid references gp_moves on delete set null);
create index if not exists gp_stock_i on gp_stock(gym,at desc);
alter table gp_products enable row level security; alter table gp_stock enable row level security;

-- Revisa la lista de productos de una venta: [{id,q}]. Devuelve el total y el detalle, o un error.
create or replace function gp__kio(p_gym uuid,p_items jsonb,p_lock boolean) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare r record; t numeric:=0; it jsonb:='[]'; n int:=0; begin
  if jsonb_typeof(p_items) is distinct from 'array' or jsonb_array_length(p_items) not between 1 and 30 then return jsonb_build_object('error','Elegí al menos un producto.'); end if;
  if exists(select 1 from jsonb_array_elements(p_items) x where jsonb_typeof(x)<>'object' or coalesce(x->>'id','')!~'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$' or coalesce(x->>'q','')!~'^[0-9]{1,3}$') then return jsonb_build_object('error','Revisá los productos.'); end if;
  for r in select p.*,q.q from (select (x->>'id')::uuid id,sum((x->>'q')::int) q from jsonb_array_elements(p_items) x group by 1) q left join gp_products p on p.id=q.id and p.gym=p_gym order by p.name loop
    if r.name is null or not r.active then return jsonb_build_object('error','Ese producto ya no está a la venta.'); end if;
    if r.q is null or r.q<1 or r.q>99 then return jsonb_build_object('error','Revisá las cantidades.'); end if;
    if r.stock<r.q then return jsonb_build_object('error','No alcanza el stock de '||r.name||': quedan '||greatest(r.stock,0)||'.'); end if;
    if r.price<=0 then return jsonb_build_object('error',r.name||' no tiene precio cargado.'); end if;
    if p_lock then perform 1 from gp_products where id=r.id for update; end if;
    t:=t+r.price*r.q; n:=n+r.q; it:=it||jsonb_build_array(jsonb_build_object('p',r.id,'name',r.name,'q',r.q,'price',r.price));
  end loop;
  return jsonb_build_object('total',t,'items',it,'title',(select string_agg((x->>'q')||' '||(x->>'name'),', ') from jsonb_array_elements(it) x)); end $$;

-- Alta y edición de productos. Solo el dueño. El stock inicial se carga al crear; después se mueve con gp_adm_stock.
create or replace function gp_adm_product(p_token text,p jsonb) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; i uuid; n text:=trim(coalesce(p->>'name','')); pr numeric; co numeric; mi int; sk int; begin select * into w from gp__adm(p_token,'{dueno}');
  if length(n) not between 2 and 60 then return jsonb_build_object('error','Escribí el nombre del producto.'); end if;
  begin pr:=round((p->>'price')::numeric,2); co:=round(nullif(p->>'cost','')::numeric,2); mi:=coalesce(nullif(p->>'min','')::int,3); sk:=coalesce(nullif(p->>'stock','')::int,0);
  exception when others then return jsonb_build_object('error','Revisá los números.'); end;
  if pr is null or pr<=0 or pr>99999999 then return jsonb_build_object('error','Escribí el precio de venta.'); end if;
  if co<0 or co>99999999 or mi<0 or mi>9999 or sk<0 or sk>99999 then return jsonb_build_object('error','Revisá los números.'); end if;
  if exists(select 1 from gp_products where gym=w.gym and lower(name)=lower(n) and id::text<>coalesce(p->>'id','')) then return jsonb_build_object('error','Ya hay un producto con ese nombre.'); end if;
  if coalesce(p->>'id','')='' then
    if (select count(*) from gp_products where gym=w.gym)>=500 then return jsonb_build_object('error','Llegaste al máximo de 500 productos.'); end if;
    insert into gp_products(gym,name,price,cost,min,stock) values(w.gym,n,pr,co,mi,sk) returning id into i;
    if sk>0 then insert into gp_stock(gym,product,qty,why,by_name) values(w.gym,i,sk,'Stock inicial',w.who); end if;
  else update gp_products set name=n,price=pr,cost=co,min=mi,active=coalesce((p->>'active')::boolean,active) where id::text=p->>'id' and gym=w.gym returning id into i;
    if i is null then return jsonb_build_object('error','No encontramos ese producto.'); end if; end if;
  return jsonb_build_object('id',i); end $$;

-- Entró mercadería (suma) o ajuste (resta, solo el dueño y con motivo). Si se carga lo que costó, queda el gasto en la caja.
create or replace function gp_adm_stock(p_token text,p_product uuid,p_qty int,p_cost numeric,p_method text,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; p gp_products; mv uuid; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  select * into p from gp_products where id=p_product and gym=w.gym for update; if p.id is null then return jsonb_build_object('error','No encontramos ese producto.'); end if;
  if p_qty is null or p_qty=0 or abs(p_qty)>9999 then return jsonb_build_object('error','Escribí la cantidad.'); end if;
  if p_qty<0 and w.role<>'dueno' then raise exception 'PERMISO'; end if;
  if p_qty<0 and length(trim(coalesce(p_note,'')))<3 then return jsonb_build_object('error','Escribí el motivo del ajuste.'); end if;
  if p_cost is not null and (p_cost<0 or p_cost>99999999 or p_qty<0) then return jsonb_build_object('error','Revisá lo que costó.'); end if;
  if coalesce(p_cost,0)>0 then insert into gp_moves(gym,day,kind,cat,method,amount,note,by_name,cash,meta) values(w.gym,gp__today(),'out','Mercadería',left(coalesce(p_method,'Efectivo'),30),round(p_cost,2),
      left(p_qty||' '||p.name||coalesce('. '||nullif(trim(p_note),''),''),300),w.who,(select id from gp_cash where gym=w.gym and closed is null),jsonb_build_object('stock',jsonb_build_object('p',p.id,'q',p_qty))) returning id into mv; end if;
  update gp_products set stock=stock+p_qty,cost=case when coalesce(p_cost,0)>0 then round(p_cost/p_qty,2) else cost end where id=p.id;
  insert into gp_stock(gym,product,qty,why,by_name,move) values(w.gym,p.id,p_qty,left(coalesce(nullif(trim(p_note),''),case when p_qty>0 then 'Entró mercadería' else 'Ajuste' end),200),w.who,mv);
  return jsonb_build_object('stock',p.stock+p_qty); end $$;

-- Venta en recepción: descuenta el stock y deja el ingreso en la caja del día. El socio es opcional.
create or replace function gp_adm_sale(p_token text,p_items jsonb,p_method text,p_member uuid,p_note text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; k jsonb; x jsonb; i uuid; begin select * into w from gp__adm(p_token,'{dueno,recepcion}');
  if coalesce(p_method,'') not in('Efectivo','Transferencia','Mercado Pago','Tarjeta') then return jsonb_build_object('error','Elegí cómo pagó.'); end if;
  if p_member is not null and not exists(select 1 from gp_members where id=p_member and gym=w.gym) then return jsonb_build_object('error','No encontramos al socio.'); end if;
  k:=gp__kio(w.gym,p_items,true); if k?'error' then return k; end if;
  for x in select * from jsonb_array_elements(k->'items') loop update gp_products set stock=stock-(x->>'q')::int where id=(x->>'p')::uuid; end loop;
  insert into gp_moves(gym,day,kind,cat,method,amount,member,note,by_name,cash,meta) values(w.gym,gp__today(),'in','Kiosco',p_method,(k->>'total')::numeric,p_member,left(k->>'title'||coalesce('. '||nullif(trim(p_note),''),''),300),w.who,
    (select id from gp_cash where gym=w.gym and closed is null),jsonb_build_object('items',k->'items')) returning id into i;
  return jsonb_build_object('id',i,'total',(k->>'total')::numeric,'low',(select coalesce(jsonb_agg(name order by name),'[]') from gp_products where gym=w.gym and active and stock<=min and id in(select (y->>'p')::uuid from jsonb_array_elements(k->'items') y))); end $$;

do $$ declare f record; begin
  for f in select p.oid::regprocedure s,p.proname n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname like 'gp\_%' loop
    execute 'revoke all on function '||f.s||' from public,anon,authenticated';
    if f.n not like 'gp\_\_%' and f.n<>'gp_nuevo_gimnasio' then execute 'grant execute on function '||f.s||' to anon,authenticated'; end if;
  end loop; end $$;
revoke all on gp_plans,gp_staff,gp_cash,gp_moves,gp_visits,gp_classes,gp_books,gp_gyms,gp_members,gp_tokens,gp_machines,gp_sessions,gp_uses,gp_shares,gp_gym_secrets,gp_mp_orders,gp_products,gp_stock from anon,authenticated;
-- Las funciones gp__mp_* solo las usa el servidor (Edge Functions de Mercado Pago).
grant execute on function gp__mp_order(text,text,uuid,uuid,jsonb),gp__mp_token(uuid),gp__mp_apply(uuid,uuid,text,text,numeric,text) to service_role;

-- Cambiá los tres datos, sacale los dos guiones del principio y ejecutá esta línea por cada gimnasio:
-- select gp_nuevo_gimnasio('Nombre del gimnasio','codigo-corto','clave-larga-del-dueño');


-- ===== Videos de máquinas (igual que migraciones/2026-12-30_videos_de_maquinas.sql) =====

alter table gp_machines add column if not exists video text;

-- Bucket público de solo lectura: nadie sube directo, solo la Edge Function con la clave de servicio.
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types)
values('gp-videos','gp-videos',true,52428800,array['video/mp4','video/quicktime','video/webm','video/3gpp','video/x-m4v'])
on conflict(id) do update set public=true,file_size_limit=excluded.file_size_limit,allowed_mime_types=excluded.allowed_mime_types;

-- Alta y edición de máquinas, ahora con video. p_video null = no tocar; '' = sacar el video.
drop function if exists gp_adm_machine(text,uuid,text,text,boolean);
create or replace function gp_adm_machine(p_token text,p_id uuid,p_name text,p_muscle text,p_active boolean,p_video text default null) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; v text:=nullif(trim(coalesce(p_video,'')),''); begin select * into w from gp__adm(p_token,'{dueno,profe}');
  if v is not null and (v!~'^https://[^\s<>"'']+$' or length(v)>500) then return jsonb_build_object('error','El link del video tiene que empezar con https://'); end if;
  if p_id is null then insert into gp_machines(gym,name,muscle,video) values(w.gym,left(trim(p_name),60),p_muscle,v);
  else update gp_machines set name=left(trim(p_name),60),muscle=p_muscle,active=p_active,video=case when p_video is null then video else v end where id=p_id and gym=w.gym; end if; return '{}'; end $$;

-- Videos de las máquinas del gimnasio del socio: {id: link}.
create or replace function gp_videos(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__who(p_token,false);
  return (select coalesce(jsonb_object_agg(id,video),'{}') from gp_machines where gym=w.gym and active and video is not null); end $$;

-- Lo mismo para el panel (dueño, recepción y profe).
create or replace function gp_adm_videos(p_token text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; begin select * into w from gp__adm(p_token,'{dueno,recepcion,profe}');
  return (select coalesce(jsonb_object_agg(id,video),'{}') from gp_machines where gym=w.gym and video is not null); end $$;

-- Solo para la Edge Function video-subir: revisa que la sesión sea del dueño o un profe y que la máquina sea de su gimnasio.
create or replace function gp__video_ok(p_token text,p_machine uuid) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; old text; begin select * into w from gp__adm(p_token,'{dueno,profe}');
  select video into old from gp_machines where id=p_machine and gym=w.gym;
  if not found then return jsonb_build_object('error','No encontramos esa máquina.'); end if;
  return jsonb_build_object('gym',w.gym,'old',old); end $$;
create or replace function gp__video_set(p_machine uuid,p_gym uuid,p_url text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
begin update gp_machines set video=p_url where id=p_machine and gym=p_gym; return '{}'; end $$;

-- Permisos (igual que en gympro_nube.sql)
do $$ declare f record; begin
  for f in select p.oid::regprocedure s,p.proname n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname like 'gp\_%' loop
    execute 'revoke all on function '||f.s||' from public,anon,authenticated';
    if f.n not like 'gp\_\_%' and f.n<>'gp_nuevo_gimnasio' then execute 'grant execute on function '||f.s||' to anon,authenticated'; end if;
  end loop; end $$;
revoke all on gp_plans,gp_staff,gp_cash,gp_moves,gp_visits,gp_classes,gp_books,gp_gyms,gp_members,gp_tokens,gp_machines,gp_sessions,gp_uses,gp_shares,gp_gym_secrets,gp_mp_orders,gp_products,gp_stock from anon,authenticated;
grant execute on function gp__mp_order(text,text,uuid,uuid,jsonb),gp__mp_token(uuid),gp__mp_apply(uuid,uuid,text,text,numeric,text) to service_role;
grant execute on function gp__video_ok(text,uuid),gp__video_set(uuid,uuid,text) to service_role;
