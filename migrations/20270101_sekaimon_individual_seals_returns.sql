-- Fluxo individual de selamento, retorno e transferência do Sekaimon.
alter table public.sekaimon_state
  add column if not exists sealing_unit_authorized boolean not null default false,
  add column if not exists sealing_unit_authorized_by uuid,
  add column if not exists sealing_unit_authorized_at timestamptz;

alter table public.sekaimon_transits
  add column if not exists character_name text,
  add column if not exists rank_name text,
  add column if not exists country text,
  add column if not exists seal_status text not null default 'sealed',
  add column if not exists seal_requested_at timestamptz,
  add column if not exists seal_released_by uuid,
  add column if not exists seal_released_at timestamptz;
alter table public.sekaimon_transits drop constraint if exists sekaimon_transits_seal_status_check;
alter table public.sekaimon_transits add constraint sekaimon_transits_seal_status_check check (seal_status in ('sealed','released'));


-- Toda a escrita passa pelas RPCs abaixo para garantir selamento e retorno auditáveis.
drop policy if exists sekaimon_transits_insert on public.sekaimon_transits;
drop policy if exists sekaimon_transits_delete on public.sekaimon_transits;
revoke insert,update,delete on public.sekaimon_transits from authenticated;
grant select on public.sekaimon_transits to authenticated;

create or replace function public.sekaimon_authorize_sealing_unit(p_authorized boolean)
returns void language plpgsql security definer set search_path to '' as $$
begin
 if not (select private.is_admin()) and not exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') then
  raise exception 'Somente o ADM ou o Capitão-Geral da Divisão 1 pode autorizar a Unidade de Selamento.';
 end if;
 update public.sekaimon_state set sealing_unit_authorized=p_authorized,sealing_unit_authorized_by=case when p_authorized then (select auth.uid()) else null end,sealing_unit_authorized_at=case when p_authorized then now() else null end,updated_at=now() where id=1;
end; $$;

create or replace function public.sekaimon_register_passage(p_user uuid,p_country text)
returns uuid language plpgsql security definer set search_path to '' as $$
declare v_id uuid; v_name text; v_character text; v_rank text;
begin
 if (select auth.uid()) is null then raise exception 'Faça login para registrar a passagem.'; end if;
 if p_user is null or length(trim(coalesce(p_country,'')))<2 then raise exception 'Selecione o jogador e o país de destino.'; end if;
 if p_user<>(select auth.uid()) and not (select private.is_admin()) and not exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') and not exists(select 1 from public.special_corps_memberships m where m.user_id=(select auth.uid()) and m.corps='kidou' and m.branch_key='sekaimon') then raise exception 'Você só pode registrar sua própria passagem.'; end if;
 if not exists(select 1 from public.sekaimon_state where id=1 and is_open=true) then raise exception 'O Sekaimon está fechado.'; end if;
 if exists(select 1 from public.sekaimon_transits where user_id=p_user) then raise exception 'Este jogador já possui uma travessia ativa.'; end if;
 select p.username,cs.character_name,coalesce(dm.rank_name,'Sem patente') into v_name,v_character,v_rank
 from public.profiles p
 left join lateral(select s.character_name from public.character_sheets s where s.user_id=p.id order by s.updated_at desc nulls last limit 1) cs on true
 left join public.division_memberships dm on dm.user_id=p.id
 where p.id=p_user and p.role='player';
 if not found then raise exception 'Jogador não encontrado.'; end if;
 insert into public.sekaimon_transits(user_id,direction,character_name,rank_name,country,seal_status) values(p_user,'outbound',coalesce(nullif(v_character,''),v_name),v_rank,trim(p_country),'sealed') returning id into v_id;
 return v_id;
end; $$;

create or replace function public.sekaimon_request_seal_release(p_transit uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
 update public.sekaimon_transits set seal_requested_at=now() where id=p_transit and user_id=(select auth.uid()) and seal_status='sealed' and seal_requested_at is null;
 if not found then raise exception 'Registro não encontrado ou a solicitação já foi enviada.'; end if;
end; $$;

create or replace function public.sekaimon_release_transit_seal(p_transit uuid)
returns void language plpgsql security definer set search_path to '' as $$
begin
 if not (select private.is_admin()) and not exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') and not (exists(select 1 from public.sekaimon_state s where s.id=1 and s.sealing_unit_authorized=true) and exists(select 1 from public.special_corps_memberships m where m.user_id=(select auth.uid()) and m.corps='kidou' and m.branch_key='sealing')) then
  raise exception 'A Unidade de Selamento precisa estar autorizada pelo ADM ou Capitão-Geral.';
 end if;
 update public.sekaimon_transits set seal_status='released',seal_released_by=(select auth.uid()),seal_released_at=now() where id=p_transit and seal_status='sealed' and seal_requested_at is not null;
 if not found then raise exception 'O jogador ainda não solicitou a liberação deste selo.'; end if;
end; $$;

create or replace function public.sekaimon_return_transit(p_transit uuid,p_return_type text)
returns void language plpgsql security definer set search_path to '' as $$
declare r public.sekaimon_transits%rowtype; v_prev public.division_memberships%rowtype; v_actor uuid := (select auth.uid());
begin
 if p_return_type not in ('mission','prisoner') then raise exception 'Tipo de retorno inválido.'; end if;
 if not (select private.is_admin()) and not exists(select 1 from public.division_memberships d where d.user_id=v_actor and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') and not exists(select 1 from public.special_corps_memberships m where m.user_id=v_actor and m.corps='kidou' and m.branch_key='sekaimon') then raise exception 'Apenas ADM, Capitão-Geral ou Unidade do Sekaimon pode registrar o retorno.'; end if;
 select * into r from public.sekaimon_transits where id=p_transit for update;
 if not found then raise exception 'Registro temporário não encontrado.'; end if;
 if p_return_type='prisoner' then
  if exists(select 1 from public.prison_records where user_id=r.user_id and status in ('active','awaiting_transfer')) then raise exception 'Este jogador já possui uma detenção ativa.'; end if;
  select * into v_prev from public.division_memberships where user_id=r.user_id;
  insert into public.prison_records(user_id,prison_type,status,offense,sentence,severity,previous_division,previous_rank,detained_by) values(r.user_id,'division6','active','Retorno pelo Sekaimon','Custódia inicial na Prisão da Divisão 6.','light',v_prev.division_name,v_prev.rank_name,v_actor);
  delete from public.division_memberships where user_id=r.user_id;
  insert into public.division_memberships(user_id,division_name,rank_name,updated_at,updated_by) values(r.user_id,'Divisão 6','Prisioneiro',now(),v_actor) on conflict(user_id) do update set division_name=excluded.division_name,rank_name=excluded.rank_name,updated_at=now(),updated_by=v_actor;
 end if;
 delete from public.sekaimon_transits where id=p_transit;
end; $$;

create or replace function public.sekaimon_transfer_prisoner(p_record uuid,p_prison text)
returns void language plpgsql security definer set search_path to '' as $$
begin
 if not (select private.is_admin()) and not exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral') and not exists(select 1 from public.division_memberships d where d.user_id=(select auth.uid()) and d.division_name='Divisão 6' and d.rank_name in ('Capitão','Tenente')) then raise exception 'Somente ADM, Capitão-Geral ou liderança da Divisão 6 pode solicitar a transferência.'; end if;
 if p_prison not in ('maggot_nest','muken') then raise exception 'Prisão de destino inválida.'; end if;
 update public.prison_records set prison_type=p_prison,status='awaiting_transfer',updated_at=now() where id=p_record and prison_type='division6' and status='active';
 if not found then raise exception 'Prisioneiro da Divisão 6 não encontrado.'; end if;
end; $$;

create or replace function public.onmitsukido_process_transfer(p_record uuid,p_accept boolean)
returns void language plpgsql security definer set search_path to '' as $$
declare v_prison text;
begin
 select prison_type into v_prison from public.prison_records where id=p_record and status='awaiting_transfer' for update;
 if not found then raise exception 'Transferência pendente não encontrada.'; end if;
 if not (select private.is_admin()) and not (select private.is_division_lead('Divisão 2')) then raise exception 'Somente Capitão ou Tenente da Divisão 2 pode processar transferências.'; end if;
 if v_prison not in ('maggot_nest','muken') then raise exception 'Destino de transferência inválido.'; end if;
 if p_accept then update public.prison_records set status='active',updated_at=now() where id=p_record;
 else update public.prison_records set prison_type='division6',status='active',updated_at=now() where id=p_record; end if;
end; $$;

revoke all on function public.sekaimon_authorize_kidou_unit(boolean) from public,anon;
revoke all on function public.sekaimon_authorize_sealing_unit(boolean) from public,anon;
revoke all on function public.sekaimon_register_passage(uuid,text) from public,anon;
revoke all on function public.sekaimon_request_seal_release(uuid) from public,anon;
revoke all on function public.sekaimon_release_transit_seal(uuid) from public,anon;
revoke all on function public.sekaimon_return_transit(uuid,text) from public,anon;
revoke all on function public.sekaimon_transfer_prisoner(uuid,text) from public,anon;
revoke all on function public.onmitsukido_process_transfer(uuid,boolean) from public,anon;
grant execute on function public.sekaimon_authorize_kidou_unit(boolean),public.sekaimon_authorize_sealing_unit(boolean),public.sekaimon_register_passage(uuid,text),public.sekaimon_request_seal_release(uuid),public.sekaimon_release_transit_seal(uuid),public.sekaimon_return_transit(uuid,text),public.sekaimon_transfer_prisoner(uuid,text),public.onmitsukido_process_transfer(uuid,boolean) to authenticated;

revoke update on public.sekaimon_state from authenticated;
grant update (is_open,opened_by,opened_at,updated_at) on public.sekaimon_state to authenticated;
