-- Gratificações semanais de cargos especiais; incorporadas ao pagamento semanal já agendado.
create table if not exists public.salary_position_bonus_rules (
  bonus_key text primary key,
  corps text not null check (corps in ('kidou','onmitsukido','central46')),
  role_key text not null,
  branch_key text,
  display_name text not null,
  bonus_amount numeric(14,2) not null default 0 check (bonus_amount >= 0),
  active boolean not null default true,
  updated_at timestamptz not null default now(),
  unique (corps, role_key, branch_key)
);
alter table public.salary_position_bonus_rules enable row level security;
drop policy if exists salary_position_bonus_rules_admin_all on public.salary_position_bonus_rules;
create policy salary_position_bonus_rules_admin_all on public.salary_position_bonus_rules
for all to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
grant select, insert, update, delete on public.salary_position_bonus_rules to authenticated;

alter table public.salary_payments
  add column if not exists position_bonus numeric(14,2) not null default 0,
  add column if not exists position_bonus_details jsonb not null default '[]'::jsonb;

insert into public.salary_position_bonus_rules
 (bonus_key,corps,role_key,branch_key,display_name,bonus_amount,active)
values
 ('kidou_commander','kidou','commander',null,'Kidō Corps · Comandante',45000,true),
 ('kidou_grand_chief','kidou','grand_chief',null,'Kidō Corps · Grande Chefe',35000,true),
 ('kidou_vice_chief','kidou','vice_chief',null,'Kidō Corps · Vice-Chefe',28000,true),
 ('kidou_operational','kidou','operational',null,'Kidō Corps · Operacional',12000,true),
 ('kidou_barrier','kidou','operational','barrier','Kidō Corps · Unidade de Barreiras',8000,true),
 ('kidou_sealing','kidou','operational','sealing','Kidō Corps · Unidade de Selamento',10000,true),
 ('kidou_offensive','kidou','operational','offensive','Kidō Corps · Unidade Ofensiva',8000,true),
 ('kidou_defensive','kidou','operational','defensive','Kidō Corps · Unidade Defensiva',8000,true),
 ('kidou_kaido','kidou','operational','kaido','Kidō Corps · Unidade de Kaidō',10000,true),
 ('kidou_sekaimon','kidou','operational','sekaimon','Kidō Corps · Unidade Sekaimon',12000,true),
 ('onmitsukido_commander','onmitsukido','commander_in_chief',null,'Onmitsukidō · Comandante-Chefe',50000,true),
 ('onmitsukido_punishment','onmitsukido','corps_commander','punishment','Onmitsukidō · Comandante da Unidade de Punição',30000,true),
 ('onmitsukido_patrol','onmitsukido','corps_commander','patrol','Onmitsukidō · Comandante da Patrulha',25000,true),
 ('onmitsukido_detention','onmitsukido','corps_commander','detention','Onmitsukidō · Comandante da Detenção',30000,true),
 ('onmitsukido_supply','onmitsukido','corps_commander','supply','Onmitsukidō · Comandante de Suprimentos',18000,true),
 ('onmitsukido_inner_court','onmitsukido','corps_commander','inner_court','Onmitsukidō · Comandante do Pátio Interno',30000,true),
 ('onmitsukido_operational','onmitsukido','operational',null,'Onmitsukidō · Operacional',12000,true),
 ('central46_judge','central46','judge',null,'Central 46 · Juiz',35000,true),
 ('central46_counselor','central46','counselor',null,'Central 46 · Conselheiro',20000,true)
on conflict (bonus_key) do nothing;

create or replace function private.run_weekly_salaries()
returns table(paid_accounts bigint,total_kan numeric,period text)
language plpgsql
security definer
set search_path to 'pg_catalog','public','private'
as $function$
declare
 v_period text:=to_char(current_date,'IYYY-"W"IW');
 v_paid bigint;
 v_total numeric(14,2);
begin
 with special_bonus_rows as (
  select scm.user_id, r.bonus_key, r.display_name, r.bonus_amount
  from public.special_corps_memberships scm
  join public.salary_position_bonus_rules r
    on r.corps=scm.corps
   and r.role_key=scm.role_key
   and coalesce(r.branch_key,'')=coalesce(scm.branch_key,'')
   and r.active=true
  union all
  select ccr.user_id, r.bonus_key, r.display_name, r.bonus_amount
  from public.central_council_roles ccr
  join public.salary_position_bonus_rules r
    on r.corps='central46'
   and r.role_key=ccr.council_role
   and r.branch_key is null
   and r.active=true
  where ccr.active=true
 ),
 special_bonus_totals as (
  select user_id,
   sum(bonus_amount) as bonus_amount,
   jsonb_agg(jsonb_build_object('key',bonus_key,'name',display_name,'weekly_amount',bonus_amount)) as bonus_details
  from special_bonus_rows
  group by user_id
 ),
 eligible as (
  select p.id as user_id,
   coalesce(dm.rank_name,ad.data->>'rank',ad.data->'military'->>'rank') as rank_name,
   coalesce(nf.family_name,ad.data->>'noble_family',ad.data->'military'->>'nobleFamily') as family_name,
   case when lower(trim(coalesce(dm.division_name,''))) in ('divisão 1','divisao 1')
     and lower(trim(coalesce(dm.rank_name,ad.data->>'rank',ad.data->'military'->>'rank','')))='tenente'
    then coalesce((select captain.salary_amount from public.salary_rank_rules captain where captain.active=true and lower(trim(captain.rank_name))='capitão' limit 1),rr.salary_amount)
    else rr.salary_amount end as base_amount,
   case when lower(trim(coalesce(dm.division_name,ad.data->>'division',ad.data->'military'->>'division',''))) in ('divisão zero','divisao zero','zero','0','divisão 0')
     then coalesce(fb.bonus_amount,0)*2 else coalesce(fb.bonus_amount,0) end as family_bonus,
   coalesce(sbt.bonus_amount,0) as position_bonus,
   coalesce(sbt.bonus_details,'[]'::jsonb) as position_bonus_details,
   case when lower(trim(coalesce(dm.division_name,ad.data->>'division',ad.data->'military'->>'division',''))) in ('divisão zero','divisao zero','zero','0','divisão 0') then 2 else 1 end as multiplier,
   least(7,greatest(0,floor(extract(epoch from (now()-p.created_at))/86400)::integer)) as days_paid
  from public.profiles p
  left join public.character_sheets s on s.user_id=p.id
  left join public.character_admin_data ad on ad.sheet_id=s.id
  join public.bank_accounts ba on ba.user_id=p.id
  left join public.division_memberships dm on dm.user_id=p.id
  left join public.noble_family_memberships nf on nf.user_id=p.id
  left join special_bonus_totals sbt on sbt.user_id=p.id
  join public.salary_rank_rules rr on rr.active=true and (
   (lower(trim(coalesce(dm.division_name,''))) in ('divisão zero','divisao zero','zero','0','divisão 0','divisao 0')
    and rr.rank_key=case trim(coalesce(dm.rank_name,ad.data->>'rank',ad.data->'military'->>'rank',''))
     when 'Capitão Geral' then 'zero_capitao_geral'
     when '1º Oficial' then 'zero_1_oficial'
     when '2º Oficial' then 'zero_2_oficial'
     when '3º Oficial' then 'zero_3_oficial'
     when '4º Oficial' then 'zero_4_oficial'
     when '5º Oficial' then 'zero_5_oficial'
     when '6º Oficial' then 'zero_6_oficial'
     when '7º Oficial' then 'zero_7_oficial'
     when '8º Oficial' then 'zero_8_oficial'
     else '__no_zero_salary_rule__' end)
   or (lower(trim(coalesce(dm.division_name,''))) not in ('divisão zero','divisao zero','zero','0','divisão 0','divisao 0')
    and lower(trim(rr.rank_name))=lower(trim(coalesce(dm.rank_name,ad.data->>'rank',ad.data->'military'->>'rank',''))))
  )
  left join public.salary_family_bonuses fb on fb.active=true
   and lower(trim(fb.family_key))=lower(trim(case when nf.family_name='Reikōin' then
    case when nf.member_role='Líder' then 'reikoin_lider' else 'reikoin_membro' end
    else coalesce(ad.data->>'noble_family',ad.data->'military'->>'nobleFamily','') end))
  where p.role='player' and p.created_at<now()-interval '1 day'
 ),
 inserted as (
  insert into public.salary_payments
   (user_id,period_key,rank_name,family_name,base_amount,family_bonus,position_bonus,position_bonus_details,total_amount,days_paid,division_multiplier)
  select user_id,v_period,rank_name,family_name,base_amount,family_bonus,
   position_bonus,position_bonus_details,
   round((base_amount*multiplier*days_paid/7.0)+family_bonus+position_bonus,2),
   days_paid,multiplier
  from eligible
  where days_paid>0
  on conflict(user_id,period_key) do nothing
  returning user_id,total_amount
 ),
 totals as (select user_id,sum(total_amount) as amount from inserted group by user_id),
 updated as (
  update public.bank_accounts ba
  set balance=ba.balance+totals.amount,updated_at=now()
  from totals
  where ba.user_id=totals.user_id
  returning totals.amount
 )
 select count(*),coalesce(sum(amount),0) into v_paid,v_total from updated;
 return query select v_paid,v_total,v_period;
end;
$function$;
