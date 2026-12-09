-- Check-list: o resultado (resumo ao concluir) também pode ir para um GRUPO do WhatsApp,
-- além de (ou em vez de) as pessoas de "Recebe o resultado". Mesmo padrão da contagem (mig 86).
-- tg_whatsapp_checklist_enviado: corpo igual ao da migration 20261201000091 (PR #206, resumo
-- do preenchimento); só entra o grupo no union. Aplicar DEPOIS do #206.
-- Migration idempotente.

alter table public.checklist_modelos
  add column if not exists resultado_grupo_id uuid references public.whatsapp_contatos (id) on delete set null;

create or replace function public.tg_whatsapp_checklist_enviado()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_auto boolean;
  v_texto text;
  v_fuso text;
  v_unidade text;
  v_membros uuid[];
  v_grupo uuid;
  v_conexao uuid;
  v_itens text;
  v_proc int;
  r record;
begin
  select coalesce(a.checklist_auto, false) into v_auto
  from public.whatsapp_automacoes a where a.empresa_id = new.empresa_id;
  select fuso_horario into v_fuso from public.empresas where id = new.empresa_id;
  select nome into v_unidade from public.unidades where id = new.unidade_id;
  select resultado_membros, resultado_grupo_id into v_membros, v_grupo
  from public.checklist_modelos where id = new.modelo_id;

  select coalesce(string_agg(
    case
      when coalesce(cr.resposta, cr.valor_numero::text, cr.valor_texto) is null then null
      else
        (case
          when cr.problema then '❌'
          when cr.resposta = 'sim' then '✅'
          when cr.resposta = 'em_processo' then '⏳'
          when cr.resposta in ('nao', 'na') then '➖'
          else '•'
        end) || ' ' || cr.item_texto || ': ' ||
        (case
          when cr.tipo_resposta = 'sim_nao' then
            case cr.resposta when 'sim' then 'Sim' when 'nao' then 'Não' when 'em_processo' then 'Em processo' else 'N/A' end
          when cr.tipo_resposta = 'numero' then coalesce(cr.valor_numero::text, '-')
          else coalesce(cr.valor_texto, '-')
        end) ||
        coalesce(' (' || cr.observacao || ')', '')
    end, E'\n' order by cr.ordem), ''),
    count(*) filter (where cr.resposta = 'em_processo')
  into v_itens, v_proc
  from public.checklist_respostas cr where cr.execucao_id = new.id;

  v_texto := concat_ws(E'\n',
    '*Check-list concluído* ✅',
    '',
    format('*%s* — %s', new.modelo_nome, coalesce(v_unidade, '-')),
    format('Por %s em %s', new.executor_nome, to_char(new.enviado_em at time zone v_fuso, 'DD/MM HH24:MI')),
    case when new.qtd_nao > 0 then format('⚠️ %s item(ns) com problema', new.qtd_nao)
         when v_proc = 0 then 'Tudo certo ✅' end,
    case when v_proc > 0 then format('⏳ %s item(ns) em processo', v_proc) end,
    case when v_itens <> '' then E'\n' || v_itens end,
    case when nullif(trim(new.observacao), '') is not null then E'\nObs.: ' || trim(new.observacao) end
  );
  -- limite do WhatsApp: corta a lista e manda ver o resto no link
  if length(v_texto) > 3000 then
    v_texto := left(v_texto, 2900) || E'\n… (lista completa no link)';
  end if;

  -- conexão preferida da unidade (a real vem antes do Ensaio)
  v_conexao := public.whatsapp_conexao_para(new.empresa_id, new.unidade_id);

  for r in
    select distinct on (x.contato_id) x.empresa_id, x.conexao_id, x.contato_id
    from (
      select g.empresa_id,
             case when c.provedor = 'simulacao' then coalesce(v_conexao, g.conexao_id) else g.conexao_id end as conexao_id,
             g.contato_id
      from public.whatsapp_gatilhos g
      join public.whatsapp_conexoes c on c.id = g.conexao_id
      join public.whatsapp_contatos t on t.id = g.contato_id and t.ativo
      where g.modelo_id = new.modelo_id and g.ativo
        and (c.unidade_id is null or c.unidade_id = new.unidade_id)
      union all
      -- quem recebe o resultado (lista do check-list), se tiver WhatsApp autorizado
      select new.empresa_id, v_conexao, (
               select t.id from public.whatsapp_contatos t
               where t.empresa_id = new.empresa_id and t.membro_id = u.membro and t.ativo
               order by t.autorizado_em desc limit 1
             )
      from unnest(coalesce(v_membros, '{}')) as u (membro)
      where v_conexao is not null
      union all
      -- o grupo escolhido em "Grupo que recebe o resultado"
      select new.empresa_id, v_conexao, t.id
      from public.whatsapp_contatos t
      where v_conexao is not null and v_grupo is not null
        and t.id = v_grupo and t.empresa_id = new.empresa_id and t.tipo = 'grupo' and t.ativo
    ) x
    join public.whatsapp_conexoes c2 on c2.id = x.conexao_id
    where x.contato_id is not null
    order by x.contato_id, (c2.provedor <> 'simulacao') desc
  loop
    if coalesce(v_auto, false) then
      perform public.whatsapp_enfileirar_contato(
        r.empresa_id, r.conexao_id, r.contato_id, v_texto, 'checklist', new.id,
        'checklist:' || new.id || ':' || r.contato_id
      );
    elsif not exists (
      select 1 from public.whatsapp_mensagens m
      where m.origem = 'checklist' and m.origem_id = new.id and m.contato_id = r.contato_id
    ) then
      insert into public.whatsapp_mensagens (empresa_id, conexao_id, pedido_id, contato_id, texto, origem, origem_id)
      values (r.empresa_id, r.conexao_id, gen_random_uuid(), r.contato_id, v_texto, 'checklist', new.id);
    end if;
  end loop;
  return null;
exception
  -- o aviso nunca pode impedir de enviar o check-list
  when others then
    raise warning 'whatsapp_checklist_enviado: %', sqlerrm;
    return null;
end;
$$;
