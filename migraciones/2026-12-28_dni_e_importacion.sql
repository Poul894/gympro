-- GYMPRO · migración: alta de socios con DNI, ingreso con DNI e importación desde Excel (28/12/2026)
-- Para una base que ya tiene gympro_nube.sql y la migración del 18/12: pegar completo en Supabase > SQL Editor > Run.
-- Se puede correr más de una vez. No borra datos. Si la base es nueva, alcanza con gympro_nube.sql (ya trae esto).

-- DNI normalizado: solo números, sin ceros adelante (el código del DNI a veces los trae).
create or replace function gp__dni(p text) returns text language sql immutable set search_path=public,extensions as $$ select nullif(ltrim(regexp_replace(coalesce(p,''),'\D','','g'),'0'),'') $$;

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

-- Recepción lee el QR del socio (GP1...) o su DNI (DNI.número): si puede pasar, registra el ingreso del día.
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

-- Permisos (igual que en gympro_nube.sql)
do $$ declare f record; begin
  for f in select p.oid::regprocedure s,p.proname n from pg_proc p join pg_namespace ns on ns.oid=p.pronamespace where ns.nspname='public' and p.proname like 'gp\_%' loop
    execute 'revoke all on function '||f.s||' from public,anon,authenticated';
    if f.n not like 'gp\_\_%' and f.n<>'gp_nuevo_gimnasio' then execute 'grant execute on function '||f.s||' to anon,authenticated'; end if;
  end loop; end $$;
revoke all on gp_plans,gp_staff,gp_cash,gp_moves,gp_visits,gp_classes,gp_books,gp_gyms,gp_members,gp_tokens,gp_machines,gp_sessions,gp_uses,gp_shares,gp_gym_secrets,gp_mp_orders from anon,authenticated;
-- Las funciones gp__mp_* solo las usa el servidor (Edge Functions de Mercado Pago).
grant execute on function gp__mp_order(text,text,uuid,uuid),gp__mp_token(uuid),gp__mp_apply(uuid,uuid,text,text,numeric,text) to service_role;

