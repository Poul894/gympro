-- GymPro · migración 30/12: video de cómo se usa cada máquina.
-- El dueño o el profe pega un link (YouTube, Instagram, TikTok, Drive) o sube un video del celular.
-- Los archivos van al bucket público gp-videos de Supabase Storage, por la Edge Function video-subir (ella revisa la sesión).
-- Correr después de 2026-12-28_kiosco.sql. Se puede correr más de una vez.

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
