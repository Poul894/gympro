-- GymPro · migración 28/12: kiosco (productos, stock y ventas en recepción, también con QR de Mercado Pago).
-- Correr después de 2026-12-28_dni_e_importacion.sql. Se puede correr más de una vez.

alter table gp_mp_orders alter column member drop not null;
alter table gp_mp_orders add column if not exists items jsonb;
alter table gp_mp_orders drop constraint if exists gp_mp_orders_kind_check;
alter table gp_mp_orders add constraint gp_mp_orders_kind_check check(kind in('cuota','saldo','kiosco'));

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

create or replace function gp_adm_void(p_token text,p_id uuid,p_why text) returns jsonb language plpgsql security definer set search_path=public,extensions as $$
declare w record; v gp_moves; begin select * into w from gp__adm(p_token,'{dueno}');
  if length(trim(coalesce(p_why,'')))<3 then return jsonb_build_object('error','Escribí el motivo.'); end if;
  select * into v from gp_moves where id=p_id and gym=w.gym and void is null for update; if v.id is null then return jsonb_build_object('error','Ya estaba anulado.'); end if;
  update gp_moves set void=left(trim(p_why),200) where id=v.id;
  if v.cat='Cuota' and v.member is not null and v.meta?'new' then update gp_members set expires=case when expires=(v.meta->>'new')::date then (v.meta->>'prev')::date else expires end,debt=greatest(0,debt-(v.meta->>'debt')::numeric) where id=v.member; end if;
  if v.cat='Pago de deuda' and v.member is not null then update gp_members set debt=debt+v.amount where id=v.member; end if;
  if v.cat='Kiosco' and v.meta?'items' then update gp_products p set stock=p.stock+(x->>'q')::int from jsonb_array_elements(v.meta->'items') x where p.id=(x->>'p')::uuid and p.gym=w.gym; end if; return '{}'; end $$;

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

-- Permisos (igual que en gympro_nube.sql)
do $$ declare f record; begin
  for f in select p.oid::regprocedure s,p.proname n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname like 'gp\_%' loop
    execute 'revoke all on function '||f.s||' from public,anon,authenticated';
    if f.n not like 'gp\_\_%' and f.n<>'gp_nuevo_gimnasio' then execute 'grant execute on function '||f.s||' to anon,authenticated'; end if;
  end loop; end $$;
revoke all on gp_plans,gp_staff,gp_cash,gp_moves,gp_visits,gp_classes,gp_books,gp_gyms,gp_members,gp_tokens,gp_machines,gp_sessions,gp_uses,gp_shares,gp_gym_secrets,gp_mp_orders,gp_products,gp_stock from anon,authenticated;
-- Las funciones gp__mp_* solo las usa el servidor (Edge Functions de Mercado Pago).
grant execute on function gp__mp_order(text,text,uuid,uuid,jsonb),gp__mp_token(uuid),gp__mp_apply(uuid,uuid,text,text,numeric,text) to service_role;
