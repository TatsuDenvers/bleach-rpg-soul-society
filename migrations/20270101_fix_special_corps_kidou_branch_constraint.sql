-- Permite nomear integrantes do Corpo de Kidō nas unidades especializadas.
-- Mantém as validações de cargos e unidades do Onmitsukidō inalteradas.

alter table public.special_corps_memberships
  drop constraint if exists special_corps_memberships_check;

alter table public.special_corps_memberships
  add constraint special_corps_memberships_check
  check (
    (
      corps = 'kidou'
      and role_key = any (array['commander','grand_chief','vice_chief','operational']::text[])
      and (
        branch_key is null
        or branch_key = any (array['barrier','sealing','offensive','defensive','kaido','sekaimon']::text[])
      )
    )
    or
    (
      corps = 'onmitsukido'
      and role_key = any (array['commander_in_chief','corps_commander','operational']::text[])
      and (
        (role_key = 'corps_commander' and branch_key = any (array['punishment','patrol','detention','supply','inner_court']::text[]))
        or (role_key <> 'corps_commander' and branch_key is null)
      )
    )
  );
