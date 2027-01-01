-- Delegação formal da Unidade do Sekaimon (Corpo de Kidō)
alter table public.sekaimon_state
 add column if not exists kidou_unit_authorized boolean not null default false,
 add column if not exists kidou_unit_authorized_by uuid,
 add column if not exists kidou_unit_authorized_at timestamptz;

drop policy if exists sekaimon_state_admin_manage on public.sekaimon_state;
drop policy if exists sekaimon_state_admin_commander_manage on public.sekaimon_state;
drop policy if exists sekaimon_state_kidou_operator_update on public.sekaimon_state;

create policy sekaimon_state_admin_commander_manage on public.sekaimon_state
 for all to authenticated
 using ((select private.is_admin()) or exists(
  select 1 from public.division_memberships d
  where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral'
 ))
 with check ((select private.is_admin()) or exists(
  select 1 from public.division_memberships d
  where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral'
 ));

create policy sekaimon_state_kidou_operator_update on public.sekaimon_state
 for update to authenticated
 using (kidou_unit_authorized=true and exists(
  select 1 from public.special_corps_memberships m
  where m.user_id=(select auth.uid()) and m.corps='kidou' and m.branch_key='sekaimon'
 ))
 with check (kidou_unit_authorized=true and exists(
  select 1 from public.special_corps_memberships m
  where m.user_id=(select auth.uid()) and m.corps='kidou' and m.branch_key='sekaimon'
 ));

revoke update on public.sekaimon_state from authenticated;
grant update (is_open,opened_by,opened_at,seal_released,seal_released_by,seal_released_at,updated_at)
 on public.sekaimon_state to authenticated;

create or replace function public.sekaimon_authorize_kidou_unit(p_authorized boolean)
returns void language plpgsql security definer set search_path to '' as $function$
begin
 if not (select private.is_admin()) and not exists(
  select 1 from public.division_memberships d
  where d.user_id=(select auth.uid()) and d.division_name='Divisão 1' and d.rank_name='Capitão Geral'
 ) then
  raise exception 'Somente o ADM ou o Capitão-Geral da Divisão 1 pode autorizar a Unidade do Sekaimon.';
 end if;
 update public.sekaimon_state
 set kidou_unit_authorized=p_authorized,
     kidou_unit_authorized_by=case when p_authorized then (select auth.uid()) else null end,
     kidou_unit_authorized_at=case when p_authorized then now() else null end,
     updated_at=now()
 where id=1;
end; $function$;
grant execute on function public.sekaimon_authorize_kidou_unit(boolean) to authenticated;
