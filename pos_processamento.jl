"""
# pos_processamento.jl
#
# Funções de pós-processamento para ajustes no DataFrame consolidado
# após as projeções individuais terem sido executadas.
#
# Autor: Sistema BCB Saúde 2025
# Data: 2025
"""

using DataFrames

"""
    processar_conversao_pensionista!(df::DataFrame, dict_crescimento_beneficio::Dict{Int,Float64}; percentual_pensao::Float64=0.70)

Processa o DataFrame consolidado identificando mortes de titulares e convertendo
TODA A FAMÍLIA (cônjuge + dependentes) para o regime de pensão.

**VERSÃO OTIMIZADA:** Usa máscaras booleanas e operações vetorizadas para eliminar
loop O(n²) e reduzir tempo de processamento em ~50-100x.

**CORREÇÃO 2025:** Aplica reajuste salarial mensal aos pensionistas usando
`dict_crescimento_beneficio`. Antes, o salário era fixo após a conversão.

# Regras de Negócio
Quando um titular (Ativo ou Aposentado) morre:
1. Cônjuge assume papel de Titular (tipo_td: "D" → "T")
2. TODOS os membros da família se tornam Pensionistas (situacao_titular: → "Pensionista")
3. Salário BASE da pensão = 70% do ÚLTIMO salário do titular antes da morte
4. Salário de cada mês = salário base × (1 + reajuste do mês) via dict_crescimento_beneficio
5. Contribuição é recalculada com base no novo salário para TODOS
6. Filhos continuam no plano vinculados ao novo pensionista (mantêm tipo_td = "D")
7. status_ativo = 0 para TODOS (pensionista não é ativo trabalhando)

# Argumentos
- `df::DataFrame`: DataFrame consolidado (df_all_completo)
- `dict_crescimento_beneficio::Dict{Int,Float64}`: Dicionário de reajustes por AnoMes (ex: 202511 => 0.04)
- `percentual_pensao::Float64`: Percentual do salário para pensão (padrão: 0.70 = 70%)

# Retorna
- `Dict`: Relatório com estatísticas do processamento
  - `:total_conversoes` - Número total de conversões realizadas
  - `:familias_afetadas` - Vector com matrículas afetadas
  - `:detalhes` - Vector com detalhes de cada conversão

# Modificações no DataFrame
Para TODOS os membros da família (do mês da morte do titular em diante):
- `tipo_td`: "D" → "T" (APENAS para cônjuge, filhos mantêm "D")
- `situacao_titular`: "Ativo"/"Aposentado" → "Pensionista" (TODOS)
- `salario_base`: calculado mês a mês com reajuste (TODOS)
- `salario_ajustado`: recalculado (salario_base × qtd_segurados) (TODOS)
- `contribuicao_mensal`: recalculada com novo salário (TODOS)
- `status_ativo`: 0 (TODOS - pensionista não é ativo trabalhando)

# Exemplo
```julia
include("pos_processamento.jl")
relatorio_rotat = processar_saida_rotatividade!(df_all_completo)
relatorio = processar_conversao_pensionista!(df_all_completo, dict_crescimento_beneficio)
display("Conversões realizadas: ", relatorio[:total_conversoes])
```
"""

# =============================================
# FUNÇÃO: PROCESSAR SAÍDA POR ROTATIVIDADE
# =============================================
"""
    processar_saida_rotatividade!(df::DataFrame)

Processa o DataFrame consolidado identificando titulares que saíram por ROTATIVIDADE
(não por morte) e zerando a cobertura de todos os dependentes da família a partir
do mês da saída do titular.

Quando um titular ativo sai por rotatividade, a família perde a cobertura do plano.
Diferente da morte, onde a família tem direito a pensão.

Deve ser executada ANTES de `processar_conversao_pensionista!`.
"""
function processar_saida_rotatividade!(df::DataFrame)

    display("\n" * "="^70)
    display("🔄 PÓS-PROCESSAMENTO: SAÍDA POR ROTATIVIDADE (TITULAR → FAMÍLIA SAI)")
    display("="^70)

    # Verificar se a coluna motivo_saida existe
    if !(:motivo_saida in propertynames(df))
        display("⚠️  Coluna motivo_saida não encontrada — pulando etapa de rotatividade")
        return Dict(:total_familias => 0, :total_registros_zerados => 0)
    end

    # Agrupar por matrícula
    familias = groupby(df, :matricula)
    total_familias_afetadas = 0
    total_registros_zerados = 0

    display("   Analisando $(length(familias)) famílias...")

    tempo = @elapsed begin
        for familia in familias
            matricula = first(familia.matricula)

            # Identificar titular
            titular_rows = findall(familia.tipo_td .== "T")
            if isempty(titular_rows)
                continue
            end

            titular_df = familia[titular_rows, :]
            sort!(titular_df, :AnoMes)

            # Encontrar entrada do titular (primeira ocorrência de qtd_segurados > 0)
            idx_entrada = findfirst(titular_df.qtd_segurados .> 0)
            if isnothing(idx_entrada)
                continue
            end

            # Encontrar mês de saída (primeira ocorrência de qtd_segurados = 0 APÓS entrada)
            idx_saida = findfirst(i -> i > idx_entrada && titular_df.qtd_segurados[i] == 0, 1:nrow(titular_df))
            if isnothing(idx_saida)
                continue  # Titular não saiu durante a projeção
            end

            # Verificar se o motivo da saída é Rotatividade
            motivo = titular_df[idx_saida, :motivo_saida]
            if motivo != "Rotatividade"
                continue  # Saiu por morte ou invalidez — não mexer nos dependentes
            end

            mes_saida = titular_df[idx_saida, :AnoMes]

            # Encontrar TODOS os registros da família (titular + dependentes) a partir do mês de saída
            # e zerar qtd_segurados, custos e contribuições
            indices_globais = findall(
                (df.matricula .== matricula) .&
                (df.AnoMes .>= mes_saida)
            )

            if !isempty(indices_globais)
                n_zerados = 0
                for idx in indices_globais
                    if df[idx, :qtd_segurados] > 0
                        df[idx, :qtd_segurados] = 0.0
                        df[idx, :status_ativo] = 0
                        df[idx, :salario_ajustado] = 0.0
                        df[idx, :custo_mensal] = 0.0
                        df[idx, :custo_anual] = 0.0
                        df[idx, :contribuicao_mensal] = 0.0
                        df[idx, :motivo_saida] = "Rotatividade"
                        n_zerados += 1
                    end
                end

                if n_zerados > 0
                    total_familias_afetadas += 1
                    total_registros_zerados += n_zerados
                end
            end
        end
    end

    display("   ⏱️  Tempo: $(round(tempo, digits=2))s")
    display("   ✓ Famílias afetadas por rotatividade: $total_familias_afetadas")
    display("   ✓ Registros de dependentes zerados: $total_registros_zerados")
    display("="^70)

    return Dict(
        :total_familias => total_familias_afetadas,
        :total_registros_zerados => total_registros_zerados
    )
end

function processar_conversao_pensionista!(df::DataFrame, dict_crescimento_beneficio::Dict{Int,Float64}=Dict{Int,Float64}(); percentual_pensao::Float64=0.70)

    display("\n" * "="^70)
    display("🔄 PÓS-PROCESSAMENTO: CONVERSÃO TITULAR FALECIDO → CÔNJUGE PENSIONISTA")
    display("="^70)
    display("📊 Percentual de pensão: $(Int(percentual_pensao*100))%")
    display("⚡ Usando versão OTIMIZADA (operações vetorizadas)")

    # Verificar se dicionário de crescimento foi fornecido
    if isempty(dict_crescimento_beneficio)
        display("⚠️  AVISO: dict_crescimento_beneficio vazio - pensionistas NÃO receberão reajuste!")
    else
        display("✓ Reajuste de benefício carregado: $(length(dict_crescimento_beneficio)) meses")
    end

    # Verificar colunas necessárias
    colunas_necessarias = [:matricula, :ordem, :AnoMes, :tipo_td, :situacao_titular,
                           :vinculo, :qtd_segurados, :salario_base, :salario_ajustado,
                           :contribuicao_mensal, :idade, :vinculo_dependente, :status_ativo]

    for col in colunas_necessarias
        if !(col in propertynames(df))
            error("❌ Coluna $col não encontrada no DataFrame!")
        end
    end

    # Estatísticas
    detalhes_conversoes = []
    # matricula => (mes_morte, mes_ultimo_vivo, salario_base_pensao, situacao_original)
    # salario_base_pensao = salário original do titular (sem crescimento) × percentual_pensao
    conversoes_para_aplicar = Dict{Int, Tuple{Int, Int, Float64, String}}()

    # Agrupar por matrícula para processar família por família
    familias = groupby(df, :matricula)

    display("\n🔍 FASE 1/2: Identificando mortes de titulares ($(length(familias)) famílias)...")

    tempo_fase1 = @elapsed begin
        for familia in familias
            matricula = first(familia.matricula)

            # Identificar APENAS titular
            titular_rows = findall(familia.tipo_td .== "T")

            # Se não tem titular, pular família
            if isempty(titular_rows)
                continue
            end

            # Separar dados do titular
            titular_df = familia[titular_rows, :]

            # Ordenar por AnoMes
            sort!(titular_df, :AnoMes)

            # CORREÇÃO: Para geração futura, beneficiários têm qtd_segurados=0 ANTES da entrada
            # Primeiro, encontrar quando o titular ENTROU (primeira ocorrência de qtd_segurados > 0)
            idx_entrada = findfirst(titular_df.qtd_segurados .> 0)

            if isnothing(idx_entrada)
                continue  # Titular nunca entrou (erro de dados)
            end

            # Agora, encontrar o mês da morte APÓS a entrada
            # (primeira ocorrência de qtd_segurados = 0 DEPOIS da entrada)
            idx_morte = findfirst(i -> i > idx_entrada && titular_df.qtd_segurados[i] == 0, 1:nrow(titular_df))

            if isnothing(idx_morte)
                continue  # Titular não morreu durante a projeção
            end

            mes_morte = titular_df[idx_morte, :AnoMes]

            # Verificar se HÁ ALGUM DEPENDENTE VIVO no mês da morte do titular
            dependentes_vivos_na_morte = filter(row ->
                row.tipo_td == "D" &&
                row.AnoMes == mes_morte &&
                row.qtd_segurados > 0,
                familia
            )

            if nrow(dependentes_vivos_na_morte) == 0
                continue  # Nenhum dependente sobrevivente
            end

            # Obter salário do titular no ÚLTIMO MÊS VIVO (com crescimento aplicado)
            # CORREÇÃO: O último mês vivo é o mês ANTERIOR ao mês da morte
            # (já sabemos que idx_morte é válido e > idx_entrada)
            idx_ultimo_vivo = idx_morte - 1

            if idx_ultimo_vivo < 1
                continue  # Erro de dados
            end

            salario_titular_com_crescimento = titular_df[idx_ultimo_vivo, :salario_base]
            situacao_titular_original = titular_df[idx_ultimo_vivo, :situacao_titular]
            mes_ultimo_vivo = titular_df[idx_ultimo_vivo, :AnoMes]

            # CORREÇÃO: Calcular salário ORIGINAL do titular (sem crescimento aplicado)
            # O salário no DataFrame já tem crescimento: salario_com_cresc = original * (1 + taxa)
            # Precisamos reverter para obter o original e depois aplicar crescimento mês a mês
            crescimento_mes_ultimo_vivo = get(dict_crescimento_beneficio, mes_ultimo_vivo, 0.0)
            if crescimento_mes_ultimo_vivo != 0.0
                salario_titular_original = salario_titular_com_crescimento / (1.0 + crescimento_mes_ultimo_vivo)
            else
                # Se não há crescimento registrado, assume que o salário já é o original
                salario_titular_original = salario_titular_com_crescimento
            end

            # Calcular salário BASE da pensão (70% do salário ORIGINAL do titular)
            # Este valor será usado como base para aplicar crescimento em cada mês futuro
            salario_base_pensao = salario_titular_original * percentual_pensao

            # Registrar conversão para aplicação vetorizada
            # Guarda: mes_morte, mes_ultimo_vivo, salario_base_pensao (sem crescimento), situacao_original
            conversoes_para_aplicar[matricula] = (mes_morte, mes_ultimo_vivo, salario_base_pensao, situacao_titular_original)

            # Adicionar aos detalhes
            push!(detalhes_conversoes, (
                matricula = matricula,
                mes_morte = mes_morte,
                mes_ultimo_vivo = mes_ultimo_vivo,
                situacao_titular = situacao_titular_original,
                salario_titular_original = salario_titular_original,
                salario_titular_com_crescimento = salario_titular_com_crescimento,
                salario_base_pensao = salario_base_pensao,
                percentual = percentual_pensao
            ))
        end
    end

    total_conversoes = length(conversoes_para_aplicar)
    display("   ⏱️  Tempo: $(round(tempo_fase1, digits=2))s")
    display("   ✓ Identificadas $total_conversoes famílias para conversão")

    # ==============================================
    # FASE 2: APLICAR CONVERSÕES COM REAJUSTE MENSAL
    # ==============================================
    if total_conversoes > 0
        display("\n⚡ FASE 2/2: Aplicando conversões COM REAJUSTE MENSAL...")

        tempo_fase2 = @elapsed begin
            total_registros_modificados = 0

            for (matricula, (mes_morte, mes_ultimo_vivo, salario_base_pensao, situacao_original)) in conversoes_para_aplicar

                # ========================================
                # CRIAR MÁSCARA BOOLEANA (O(n) uma vez)
                # ========================================
                # Dependentes desta família, após mês da morte, que estão vivos
                mask = (df.matricula .== matricula) .&
                       (df.tipo_td .== "D") .&
                       (df.AnoMes .>= mes_morte) .&
                       (df.qtd_segurados .> 0)

                n_afetados = sum(mask)
                if n_afetados == 0
                    continue
                end

                total_registros_modificados += n_afetados

                # ========================================
                # APLICAR MUDANÇAS COM REAJUSTE MÊS A MÊS
                # ========================================

                # 1. TODOS viram Pensionistas
                df[mask, :situacao_titular] .= "Pensionista"

                # 4. TODOS têm status_ativo = 0 (pensionista não trabalha)
                df[mask, :status_ativo] .= 0

                # 5. Cônjuge vira Titular (tipo_td: "D" → "T")
                mask_conjuge = mask .& ((df.vinculo .== "Cônjuge") .| (df.vinculo .== "Conjuge"))
                if any(mask_conjuge)
                    df[mask_conjuge, :tipo_td] .= "T"
                end

                # 2 e 3. APLICAR SALÁRIO COM REAJUSTE MENSAL
                # Para cada registro afetado, calcular salário baseado no AnoMes
                indices_afetados = findall(mask)
                for idx in indices_afetados
                    anomes_atual = df[idx, :AnoMes]

                    # Obter taxa de reajuste para este mês específico
                    crescimento_mes = get(dict_crescimento_beneficio, anomes_atual, 0.0)

                    # Calcular salário com reajuste: base × (1 + taxa)
                    salario_mes = salario_base_pensao * (1.0 + crescimento_mes)

                    # Aplicar salário
                    df[idx, :salario_base] = salario_mes
                    df[idx, :salario_ajustado] = salario_mes * df[idx, :qtd_segurados]

                    # Recalcular contribuição
                    idade = df[idx, :idade]
                    vinculo_dep = df[idx, :vinculo_dependente]
                    df[idx, :contribuicao_mensal] = Contribuicao(idade, vinculo_dep, salario_mes) * df[idx, :qtd_segurados]
                end
            end
        end

        display("   ⏱️  Tempo: $(round(tempo_fase2, digits=2))s")
        display("   ✓ Total de registros modificados: $total_registros_modificados")
        display("   ✓ Reajuste mensal aplicado a cada período")
    end

    # Relatório
    display("\n" * "="^70)
    display("✅ PÓS-PROCESSAMENTO CONCLUÍDO")
    display("="^70)
    display("📊 Total de conversões: $total_conversoes")
    display("👨‍👩‍👧‍👦 Famílias afetadas: $(length(conversoes_para_aplicar))")
    display("⏱️  Tempo total: $(round(tempo_fase1 + (total_conversoes > 0 ? tempo_fase2 : 0.0), digits=2))s")

    if total_conversoes > 0
        display("\n📋 AMOSTRA DAS CONVERSÕES (primeiras 10):")
        display("-"^70)

        for (i, det) in enumerate(detalhes_conversoes[1:min(10, length(detalhes_conversoes))])
            display("  $i. Matrícula $(det.matricula) - Morte em $(det.mes_morte)")
            display("     Titular era: $(det.situacao_titular)")
            display("     Salário titular (c/ cresc.): R\$ $(round(det.salario_titular_com_crescimento, digits=2))")
            display("     Salário titular (original): R\$ $(round(det.salario_titular_original, digits=2))")
            display("     Salário BASE pensão ($(Int(det.percentual*100))%): R\$ $(round(det.salario_base_pensao, digits=2))")
            display("     → Reajuste será aplicado mês a mês via dict_crescimento_beneficio")
            println()
        end

        if length(detalhes_conversoes) > 10
            display("  ... e mais $(length(detalhes_conversoes) - 10) conversões")
        end
    else
        display("\nℹ️  Nenhuma conversão necessária (nenhum titular morreu com dependente sobrevivente)")
    end

    display("="^70)

    # Retornar relatório
    return Dict(
        :total_conversoes => total_conversoes,
        :familias_afetadas => collect(keys(conversoes_para_aplicar)),
        :detalhes => detalhes_conversoes
    )
end


"""
    _recalcular_contribuicoes_vetorizado!(df::DataFrame, mask::BitVector, novo_salario::Float64)

Função auxiliar para recalcular contribuições apenas nos registros afetados.
Usa a função Contribuicao() que requer idade e vínculo individuais.

# Argumentos
- `df::DataFrame`: DataFrame principal
- `mask::BitVector`: Máscara booleana indicando quais registros recalcular
- `novo_salario::Float64`: Novo salário base para cálculo

# Modificações
- Atualiza `df.contribuicao_mensal` apenas nas posições onde mask == true
"""
function _recalcular_contribuicoes_vetorizado!(df::DataFrame, mask::BitVector, novo_salario::Float64)
    # Encontrar índices dos registros afetados
    indices_afetados = findall(mask)

    # Loop apenas nos registros que precisam ser recalculados
    for idx in indices_afetados
        idade = df[idx, :idade]
        vinculo_dep = df[idx, :vinculo_dependente]

        # Chamar função original de contribuição
        df[idx, :contribuicao_mensal] = Contribuicao(idade, vinculo_dep, novo_salario)
    end
end


"""
    verificar_conversoes_pensionista(df::DataFrame)

Função auxiliar para verificar e visualizar os casos de conversão no DataFrame.
Útil para debug e validação após executar o pós-processamento.

# Argumentos
- `df::DataFrame`: DataFrame consolidado após pós-processamento

# Retorna
- `DataFrame`: Tabela resumo com informações sobre pensionistas identificados

# Exemplo
```julia
resumo = verificar_conversoes_pensionista(df_all_completo)
display("Total de pensionistas: ", nrow(resumo))
```
"""
function verificar_conversoes_pensionista(df::DataFrame)
    display("\n🔍 VERIFICANDO CONVERSÕES NO DATAFRAME...")

    # Filtrar pensionistas que são titulares (conversões realizadas)
    pensionistas = filter(row -> row.situacao_titular == "Pensionista" &&
                                  row.tipo_td == "T", df)

    if nrow(pensionistas) == 0
        display("   ℹ️  Nenhum pensionista encontrado no DataFrame")
        return DataFrame()
    end

    # Agrupar por matrícula para criar resumo
    resumo = combine(
        groupby(pensionistas, :matricula),
        :AnoMes => minimum => :primeiro_mes_pensao,
        :AnoMes => maximum => :ultimo_mes_pensao,
        :salario_base => first => :salario_pensao,
        :idade => first => :idade_primeira_ocorrencia,
        nrow => :total_registros
    )

    display("   ✓ Encontrados $(nrow(resumo)) pensionistas únicos")
    display("   ✓ Total de registros de pensionistas: $(nrow(pensionistas))")

    return resumo
end


"""
    remover_dependentes_orfaos!(df::DataFrame; idade_limite::Int=24)

Remove do DataFrame dependentes órfãos (filhos >= idade_limite anos sem titular vivo).

# Regra de Negócio
Quando um titular morre e NÃO há outro titular na família, dependentes >= idade_limite
perdem o direito à cobertura, EXCETO cônjuges (que se tornam pensionistas).

**Critérios para remoção:**
1. `tipo_td == "D"` (é dependente)
2. `idade >= idade_limite` (idade mínima para perda de cobertura)
3. `vinculo != "Cônjuge"` (cônjuges são protegidos)
4. NÃO existe titular vivo (`tipo_td == "T"` com `qtd_segurados > 0`) na mesma matrícula/mês

**IMPORTANTE:** Esta função deve ser executada APÓS `processar_conversao_pensionista!()`,
para garantir que cônjuges já foram convertidos para titulares pensionistas.

# Argumentos
- `df::DataFrame`: DataFrame consolidado (df_all_completo)
- `idade_limite::Int`: Idade mínima para perda de cobertura sem titular (padrão: 24)

# Retorna
- `DataFrame`: DataFrame filtrado (SEM os órfãos removidos)
- `Dict`: Relatório com estatísticas
  - `:total_removidos` - Número de registros removidos
  - `:beneficiarios_unicos` - Número de beneficiários únicos removidos
  - `:familias_afetadas` - Vector com matrículas afetadas
  - `:detalhes` - Vector com detalhes das remoções

# Exemplo
```julia
include("pos_processamento.jl")
df_filtrado, relatorio = remover_dependentes_orfaos!(df_all_completo)
display("Registros removidos: ", relatorio[:total_removidos])
```
"""
function remover_dependentes_orfaos!(df::DataFrame; idade_limite::Int=24)

    display("\n" * "="^70)
    display("🗑️  PÓS-PROCESSAMENTO: REMOÇÃO DE DEPENDENTES ÓRFÃOS")
    display("="^70)
    display("📊 Idade limite: $idade_limite anos")
    display("📋 Critério: Dependentes >= $idade_limite anos SEM titular vivo na família")

    # Verificar colunas necessárias
    colunas_necessarias = [:matricula, :AnoMes, :tipo_td, :idade, :vinculo,
                           :qtd_segurados, :ordem]

    for col in colunas_necessarias
        if !(col in propertynames(df))
            error("❌ Coluna $col não encontrada no DataFrame!")
        end
    end

    n_original = nrow(df)
    display("   📊 Registros originais: $(n_original)")

    # Estatísticas
    orfaos_para_remover = Set{Tuple{Int, Int, Int}}()  # (matricula, ordem, AnoMes)
    detalhes_remocoes = []
    familias_afetadas = Set{Int}()

    display("\n🔍 FASE 1/2: Identificando dependentes órfãos...")

    tempo_fase1 = @elapsed begin
        # Agrupar por (matricula, AnoMes) para analisar cada família em cada mês
        grupos = groupby(df, [:matricula, :AnoMes])

        for grupo in grupos
            matricula = first(grupo.matricula)
            anomes = first(grupo.AnoMes)

            # Verificar se existe pelo menos 1 titular VIVO neste mês
            tem_titular_vivo = any((grupo.tipo_td .== "T") .& (grupo.qtd_segurados .> 0))

            # Se NÃO tem titular vivo, identificar dependentes órfãos
            if !tem_titular_vivo
                # Dependentes >= idade_limite (exceto cônjuges)
                for row in eachrow(grupo)
                    # Normalizar vínculos (pode ter "Conjuge" ou "Cônjuge")
                    vinculo_normalizado = lowercase(strip(row.vinculo))
                    e_conjuge = vinculo_normalizado in ["cônjuge", "conjuge"]

                    if row.tipo_td == "D" &&
                       row.idade >= idade_limite &&
                       !e_conjuge &&
                       row.qtd_segurados > 0  # Apenas se ainda está vivo

                        # Marcar para remoção
                        push!(orfaos_para_remover, (matricula, row.ordem, anomes))
                        push!(familias_afetadas, matricula)

                        # Adicionar aos detalhes (apenas primeira ocorrência por beneficiário)
                        if !any(d -> d.matricula == matricula && d.ordem == row.ordem, detalhes_remocoes)
                            push!(detalhes_remocoes, (
                                matricula = matricula,
                                ordem = row.ordem,
                                primeiro_mes_orfao = anomes,
                                idade = row.idade,
                                vinculo = row.vinculo
                            ))
                        end
                    end
                end
            end
        end
    end

    total_registros_remover = length(orfaos_para_remover)
    beneficiarios_unicos = length(detalhes_remocoes)
    familias_unicas = length(familias_afetadas)

    display("   ⏱️  Tempo: $(round(tempo_fase1, digits=2))s")
    display("   ✓ Registros para remover: $total_registros_remover")
    display("   ✓ Beneficiários únicos órfãos: $beneficiarios_unicos")
    display("   ✓ Famílias afetadas: $familias_unicas")

    # ==============================================
    # FASE 2: FILTRAR DATAFRAME
    # ==============================================
    if total_registros_remover > 0
        display("\n⚡ FASE 2/2: Removendo órfãos do DataFrame...")

        tempo_fase2 = @elapsed begin
            # Criar máscara booleana: TRUE para MANTER, FALSE para REMOVER
            mask_manter = trues(nrow(df))

            for i in 1:nrow(df)
                chave = (df[i, :matricula], df[i, :ordem], df[i, :AnoMes])
                if chave in orfaos_para_remover
                    mask_manter[i] = false
                end
            end

            # Filtrar DataFrame
            df_filtrado = df[mask_manter, :]
        end

        n_final = nrow(df_filtrado)
        percentual = round((n_original - n_final) / n_original * 100, digits=2)

        display("   ⏱️  Tempo: $(round(tempo_fase2, digits=2))s")
        display("   ✓ Registros finais: $n_final")
        display("   ✓ Redução: $(n_original - n_final) registros ($percentual%)")

    else
        display("\nℹ️  Nenhum dependente órfão identificado (nada a remover)")
        df_filtrado = df
    end

    # Relatório
    display("\n" * "="^70)
    display("✅ REMOÇÃO DE ÓRFÃOS CONCLUÍDA")
    display("="^70)
    display("📊 Total de registros removidos: $total_registros_remover")
    display("👤 Beneficiários únicos removidos: $beneficiarios_unicos")
    display("👨‍👩‍👧‍👦 Famílias afetadas: $familias_unicas")
    display("⏱️  Tempo total: $(round(tempo_fase1 + (total_registros_remover > 0 ? tempo_fase2 : 0.0), digits=2))s")

    if beneficiarios_unicos > 0
        display("\n📋 AMOSTRA DOS ÓRFÃOS REMOVIDOS (primeiros 10):")
        display("-"^70)

        for (i, det) in enumerate(detalhes_remocoes[1:min(10, length(detalhes_remocoes))])
            display("  $i. Matrícula $(det.matricula) - Ordem $(det.ordem)")
            display("     Vínculo: $(det.vinculo)")
            display("     Idade: $(det.idade) anos")
            display("     Primeiro mês órfão: $(det.primeiro_mes_orfao)")
            println()
        end

        if length(detalhes_remocoes) > 10
            display("  ... e mais $(length(detalhes_remocoes) - 10) beneficiários")
        end
    end

    display("="^70)

    # Retornar DataFrame filtrado + relatório
    relatorio = Dict(
        :total_removidos => total_registros_remover,
        :beneficiarios_unicos => beneficiarios_unicos,
        :familias_afetadas => collect(familias_afetadas),
        :detalhes => detalhes_remocoes
    )

    return df_filtrado, relatorio
end


"""
    verificar_orfaos_removidos(df_antes::DataFrame, df_depois::DataFrame)

Função auxiliar para verificar e comparar o DataFrame antes e depois da remoção de órfãos.
Útil para debug e validação.

# Argumentos
- `df_antes::DataFrame`: DataFrame consolidado ANTES da remoção
- `df_depois::DataFrame`: DataFrame consolidado DEPOIS da remoção

# Retorna
- `Dict`: Dicionário com estatísticas comparativas

# Exemplo
```julia
verificacao = verificar_orfaos_removidos(df_all_completo, df_filtrado)
display(verificacao)
```
"""
function verificar_orfaos_removidos(df_antes::DataFrame, df_depois::DataFrame)
    display("\n🔍 VERIFICANDO REMOÇÃO DE ÓRFÃOS...")

    n_antes = nrow(df_antes)
    n_depois = nrow(df_depois)
    n_removidos = n_antes - n_depois
    percentual = round(n_removidos / n_antes * 100, digits=2)

    display("   📊 Registros antes: $n_antes")
    display("   📊 Registros depois: $n_depois")
    display("   📊 Removidos: $n_removidos ($percentual%)")

    # Contar beneficiários únicos
    ben_antes = nrow(unique(df_antes, [:matricula, :ordem]))
    ben_depois = nrow(unique(df_depois, [:matricula, :ordem]))

    display("   👤 Beneficiários únicos antes: $ben_antes")
    display("   👤 Beneficiários únicos depois: $ben_depois")
    display("   👤 Beneficiários removidos: $(ben_antes - ben_depois)")

    return Dict(
        :registros_antes => n_antes,
        :registros_depois => n_depois,
        :registros_removidos => n_removidos,
        :percentual_reducao => percentual,
        :beneficiarios_antes => ben_antes,
        :beneficiarios_depois => ben_depois,
        :beneficiarios_removidos => ben_antes - ben_depois
    )
end


"""
    processar_dependentes_sem_titular!(df::DataFrame; idade_limite::Int=21)

Processa dependentes que ficaram sem titular vivo na família.

**IMPORTANTE:** Esta função deve ser executada APÓS `processar_conversao_pensionista!()`,
para garantir que cônjuges já foram convertidos para titulares pensionistas.

# Regras de Negócio
Quando não existe titular vivo (tipo_td="T" com qtd_segurados>0) na família/mês:

1. **Dependentes < idade_limite (21 anos):** Assumem como titular (tipo_td: "D" → "T")
   - Mantêm qtd_segurados > 0 (continuam no plano)
   - Representam "titular menor" que herda a posição

2. **Dependentes >= idade_limite (21 anos):** Perdem cobertura (qtd_segurados → 0)
   - Serão removidos posteriormente pela função de limpeza
   - Não têm direito a continuar sem titular

3. **Cônjuges:** Ignorados (já tratados por processar_conversao_pensionista!)

# Argumentos
- `df::DataFrame`: DataFrame consolidado (df_all_completo)
- `idade_limite::Int`: Idade limite para virar titular (padrão: 21)

# Retorna
- `Dict`: Relatório com estatísticas do processamento
  - `:total_viraram_titular` - Dependentes < 21 que viraram titular
  - `:total_perderam_cobertura` - Dependentes >= 21 que perderam cobertura
  - `:familias_afetadas` - Vector com matrículas afetadas
  - `:detalhes` - Vector com detalhes de cada processamento

# Modificações no DataFrame
- `tipo_td`: "D" → "T" (para dependentes < idade_limite sem titular)
- `qtd_segurados`: → 0 (para dependentes >= idade_limite sem titular)

# Exemplo
```julia
include("pos_processamento.jl")

# Primeiro processar cônjuges
processar_conversao_pensionista!(df_all_completo)

# Depois processar dependentes sem titular
relatorio = processar_dependentes_sem_titular!(df_all_completo)
display("Viraram titular: ", relatorio[:total_viraram_titular])
display("Perderam cobertura: ", relatorio[:total_perderam_cobertura])
```
"""
function zerar_uso_bloqueado!(df::DataFrame)
    mask = df.uso_bloq .== "S"
    n = sum(mask)
    if n > 0
        df[mask, :custo_mensal] .= 0.0
        df[mask, :contribuicao_mensal] .= 0.0
        display("✓ UsoBloq: $n registros zerados (custo_mensal e contribuicao_mensal)")
    else
        display("ℹ️  UsoBloq: nenhum registro com uso_bloq='S'")
    end
    return n
end

"""
    zerar_contribuicao_isento!(df::DataFrame)

Zera a contribuição mensal de beneficiários isentos (isento == "S").
Diferente de uso_bloq, aqui apenas a contribuição é zerada — o custo assistencial permanece.
"""
function zerar_contribuicao_isento!(df::DataFrame)
    mask = df.isento .== "S"
    n = sum(mask)
    if n > 0
        df[mask, :contribuicao_mensal] .= 0.0
        display("✓ Isentos: $n registros com contribuicao_mensal zerada")
    else
        display("ℹ️  Isentos: nenhum registro com isento='S'")
    end
    return n
end


function processar_dependentes_sem_titular!(df::DataFrame; idade_limite::Int=21)

    display("\n" * "="^70)
    display("🔄 PÓS-PROCESSAMENTO: DEPENDENTES SEM TITULAR")
    display("="^70)
    display("📊 Idade limite: $idade_limite anos")
    display("   → Dependentes < $idade_limite anos: viram titular (tipo_td = 'T')")
    display("   → Dependentes >= $idade_limite anos: perdem cobertura (qtd_segurados = 0)")

    # Verificar colunas necessárias
    colunas_necessarias = [:matricula, :ordem, :AnoMes, :tipo_td, :idade,
                           :vinculo, :qtd_segurados]

    for col in colunas_necessarias
        if !(col in propertynames(df))
            error("❌ Coluna $col não encontrada no DataFrame!")
        end
    end

    # Estatísticas
    total_viraram_titular = 0
    total_perderam_cobertura = 0
    familias_afetadas = Set{Int}()
    detalhes = []

    display("\n🔍 FASE 1/2: Identificando famílias sem titular vivo...")

    tempo_fase1 = @elapsed begin
        # Agrupar por (matricula, AnoMes) para analisar cada família em cada mês
        grupos = groupby(df, [:matricula, :AnoMes])

        # Primeiro, identificar todas as combinações (matricula, AnoMes) sem titular vivo
        familias_sem_titular = Set{Tuple{Int, Int}}()

        for grupo in grupos
            matricula = first(grupo.matricula)
            anomes = first(grupo.AnoMes)

            # Verificar se existe pelo menos 1 titular VIVO neste mês
            tem_titular_vivo = any((grupo.tipo_td .== "T") .& (grupo.qtd_segurados .> 0))

            if !tem_titular_vivo
                push!(familias_sem_titular, (matricula, anomes))
            end
        end
    end

    n_familias_sem_titular = length(familias_sem_titular)
    display("   ⏱️  Tempo: $(round(tempo_fase1, digits=2))s")
    display("   ✓ Encontradas $n_familias_sem_titular combinações família/mês sem titular vivo")

    if n_familias_sem_titular == 0
        display("\nℹ️  Nenhuma família sem titular vivo encontrada")
        display("="^70)
        return Dict(
            :total_viraram_titular => 0,
            :total_perderam_cobertura => 0,
            :familias_afetadas => Int[],
            :detalhes => []
        )
    end

    # ==============================================
    # FASE 2: PROCESSAR DEPENDENTES
    # ==============================================
    display("\n⚡ FASE 2/2: Processando dependentes...")

    tempo_fase2 = @elapsed begin
        for i in 1:nrow(df)
            matricula = df[i, :matricula]
            anomes = df[i, :AnoMes]

            # Pular se esta família/mês tem titular vivo
            if !((matricula, anomes) in familias_sem_titular)
                continue
            end

            # Pular se não é dependente vivo
            if df[i, :tipo_td] != "D" || df[i, :qtd_segurados] <= 0
                continue
            end

            # Normalizar vínculo para verificar cônjuge
            vinculo_normalizado = lowercase(strip(string(df[i, :vinculo])))
            e_conjuge = vinculo_normalizado in ["cônjuge", "conjuge"]

            # Pular cônjuges (já tratados por processar_conversao_pensionista!)
            if e_conjuge
                continue
            end

            idade = df[i, :idade]
            ordem = df[i, :ordem]

            push!(familias_afetadas, matricula)

            if idade < idade_limite
                # Dependente < 21 anos: vira titular
                df[i, :tipo_td] = "T"
                total_viraram_titular += 1

                push!(detalhes, (
                    matricula = matricula,
                    ordem = ordem,
                    anomes = anomes,
                    idade = idade,
                    vinculo = df[i, :vinculo],
                    acao = "virou_titular"
                ))
            else
                # Dependente >= 21 anos: perde cobertura
                df[i, :qtd_segurados] = 0
                total_perderam_cobertura += 1

                push!(detalhes, (
                    matricula = matricula,
                    ordem = ordem,
                    anomes = anomes,
                    idade = idade,
                    vinculo = df[i, :vinculo],
                    acao = "perdeu_cobertura"
                ))
            end
        end
    end

    display("   ⏱️  Tempo: $(round(tempo_fase2, digits=2))s")
    display("   ✓ Dependentes que viraram titular: $total_viraram_titular")
    display("   ✓ Dependentes que perderam cobertura: $total_perderam_cobertura")

    # Relatório final
    display("\n" * "="^70)
    display("✅ PROCESSAMENTO DE DEPENDENTES CONCLUÍDO")
    display("="^70)
    display("📊 Total de dependentes < $idade_limite anos → Titular: $total_viraram_titular")
    display("📊 Total de dependentes >= $idade_limite anos → Sem cobertura: $total_perderam_cobertura")
    display("👨‍👩‍👧‍👦 Famílias afetadas: $(length(familias_afetadas))")
    display("⏱️  Tempo total: $(round(tempo_fase1 + tempo_fase2, digits=2))s")

    if length(detalhes) > 0
        display("\n📋 AMOSTRA DAS ALTERAÇÕES (primeiras 10):")
        display("-"^70)

        for (i, det) in enumerate(detalhes[1:min(10, length(detalhes))])
            acao_texto = det.acao == "virou_titular" ? "→ VIROU TITULAR" : "→ PERDEU COBERTURA"
            display("  $i. Matrícula $(det.matricula) - Ordem $(det.ordem) - Mês $(det.anomes)")
            display("     Vínculo: $(det.vinculo) | Idade: $(det.idade) anos $acao_texto")
            println()
        end

        if length(detalhes) > 10
            display("  ... e mais $(length(detalhes) - 10) alterações")
        end
    end

    display("="^70)

    return Dict(
        :total_viraram_titular => total_viraram_titular,
        :total_perderam_cobertura => total_perderam_cobertura,
        :familias_afetadas => collect(familias_afetadas),
        :detalhes => detalhes
    )
end
