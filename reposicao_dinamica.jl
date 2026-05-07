# =============================================
# REPOSIÇÃO DINÂMICA DE BENEFICIÁRIOS
# =============================================
# Sistema modular para adicionar famílias quando há déficit de titulares ativos
# =============================================

# =============================================
# FASE 1: INICIALIZAÇÃO
# =============================================
"""
    inicializar_reposicao(dict_tit_ativos, dict_metas, AnoMes1, df_futuros)

Inicializa estruturas necessárias para o processo de reposição.

# Retorna
- dict_tit_ativos_atualizado: Cópia do dicionário original
- matriculas_disponiveis: Lista de matrículas únicas disponíveis (ordem original da base)
- meta_mensal: Meta padrão para o primeiro mês
- indice_atual: Índice para seleção sequencial (inicializado em 1)
"""
function inicializar_reposicao(dict_tit_ativos, dict_metas, AnoMes1, df_futuros)
    println("\n" * "="^60)
    println("📊 INICIALIZANDO SISTEMA DE REPOSIÇÃO DINÂMICA")
    println("="^60)

    # Criar cópia do dicionário de titulares ativos
    dict_tit_ativos_atualizado = copy(dict_tit_ativos)

    # Obter lista de matrículas disponíveis (mantém ordem original da base de dados)
    matriculas_disponiveis = unique(df_futuros.Matricula)

    # Obter meta mensal padrão
    meta_mensal = get(dict_metas, AnoMes1, 12)

    # Inicializar índice para seleção sequencial
    indice_atual = 1

    println("   ✓ Matrículas disponíveis: $(length(matriculas_disponiveis))")
    println("   ✓ Meta mensal padrão: $meta_mensal titulares")
    println("   ✓ Períodos a analisar: $(length(dict_tit_ativos)) meses")
    println("   ⚙️  MODO: Seleção SEQUENCIAL (ordem original da base, sem repetição)")

    return dict_tit_ativos_atualizado, matriculas_disponiveis, meta_mensal, indice_atual
end


# =============================================
# FASE 2: ANÁLISE DE DÉFICIT
# =============================================
"""
    analisar_deficit(anomes, dict_tit_ativos_atualizado, dict_metas, meta_mensal; meta_constante=nothing, dict_modos=nothing)

Verifica se há déficit em um mês específico. Suporta dois modos por mês:

- Modo "M" (meta/estoque): o valor na planilha é o total desejado de titulares ativos.
  Déficit = meta - total_atual. Repõe se total_atual < meta.
- Modo "I" (ingresso/fluxo): o valor na planilha é a quantidade de novos titulares a ingressar.
  Déficit = valor informado (independente do total atual).

# Parâmetros
- anomes: Mês a analisar (formato YYYYMM)
- dict_tit_ativos_atualizado: Dicionário com contagem atual de titulares
- dict_metas: Dicionário com metas/ingressos lidos do Excel (ignorado se meta_constante != nothing)
- meta_mensal: Meta padrão (ignorado se meta_constante != nothing)
- meta_constante: (Opcional) Se fornecido, usa este valor fixo como meta (modo M) para todos os meses
- dict_modos: (Opcional) Dicionário AnoMes => "I" ou "M". Se não fornecido, assume "M" para todos.
- ingressos_ja_adicionados: (Opcional) Quantos titulares já foram adicionados neste mês no modo ingresso.
  Usado internamente para controlar o while loop no modo "I".

# Retorna
- tem_deficit: Boolean indicando se há déficit
- total_atual: Total de titulares ativos no mês
- meta_ou_ingresso: Meta (modo M) ou quantidade de ingressos (modo I)
- deficit: Quantidade de titulares faltando (modo M) ou ingressos restantes (modo I)
- modo: "M" ou "I" — o modo usado para este mês
"""
function analisar_deficit(anomes, dict_tit_ativos_atualizado, dict_metas, meta_mensal; meta_constante=nothing, dict_modos=nothing, ingressos_ja_adicionados=0)
    total_atual = get(dict_tit_ativos_atualizado, anomes, 0)

    # Determinar modo do mês
    if meta_constante !== nothing
        modo = "M"
    elseif dict_modos !== nothing
        modo = get(dict_modos, anomes, "M")
    else
        modo = "M"
    end

    # Calcular meta/ingresso
    if meta_constante !== nothing
        valor = meta_constante
    else
        valor = get(dict_metas, anomes, modo == "M" ? meta_mensal : 0)
    end

    if modo == "I"
        # Modo Ingresso: déficit é a quantidade de ingressos pedidos menos os já adicionados
        deficit = valor - ingressos_ja_adicionados
        tem_deficit = deficit > 0
    else
        # Modo Meta (estoque): déficit = meta - total_atual
        deficit = valor - total_atual
        tem_deficit = total_atual < valor
    end

    return tem_deficit, total_atual, valor, deficit, modo
end


# =============================================
# FASE 3: SELEÇÃO DE FAMÍLIA (VERSÃO SEQUENCIAL)
# =============================================
"""
    selecionar_familia_sequencial(matriculas_disponiveis, df_futuros, indice_atual)

Seleciona uma família SEQUENCIALMENTE do pool de futuros (sem repetição).

# Parâmetros
- matriculas_disponiveis: Lista ordenada de matrículas disponíveis
- df_futuros: DataFrame com pool de beneficiários futuros
- indice_atual: Índice atual na lista (1-based)

# Retorna
- matricula: Matrícula selecionada
- df_familia: DataFrame com todos os membros da família
- n_membros: Número de membros na família
- n_titulares_ativos: Número de titulares ativos na família
- indice_proximo: Próximo índice a ser usado
- esgotado: Boolean indicando se a base foi esgotada
"""
function selecionar_familia_sequencial(matriculas_disponiveis, df_futuros, indice_atual)
    # Verificar se ainda há matrículas disponíveis
    if indice_atual > length(matriculas_disponiveis)
        # Base esgotada!
        return nothing, DataFrame(), 0, 0, indice_atual, true
    end

    # Selecionar matrícula sequencialmente (SEM repetição)
    matricula = matriculas_disponiveis[indice_atual]

    # Filtrar todos os membros da família
    familia_indices = findall(x -> x == matricula, df_futuros.Matricula)
    df_familia = df_futuros[familia_indices, :]

    # Contar membros
    n_membros = nrow(df_familia)

    # Contar titulares ativos
    n_titulares_ativos = count(row -> row.TipoTD == "T" && row.SituacaoTitular == "Ativo", eachrow(df_familia))

    # Avançar para próxima matrícula
    indice_proximo = indice_atual + 1

    # Verificar se vai esgotar na próxima iteração
    esgotado = (indice_proximo > length(matriculas_disponiveis))

    return matricula, df_familia, n_membros, n_titulares_ativos, indice_proximo, esgotado
end


# =============================================
# COMPATIBILIDADE: Manter função antiga como wrapper
# =============================================
"""
    selecionar_familia(matriculas_disponiveis, df_futuros)

[DEPRECIADA] Mantida para compatibilidade. Use selecionar_familia_sequencial().
"""
function selecionar_familia(matriculas_disponiveis, df_futuros)
    # Selecionar primeira matrícula disponível
    if isempty(matriculas_disponiveis)
        return nothing, DataFrame(), 0, 0
    end

    matricula = matriculas_disponiveis[1]
    familia_indices = findall(x -> x == matricula, df_futuros.Matricula)
    df_familia = df_futuros[familia_indices, :]
    n_membros = nrow(df_familia)
    n_titulares_ativos = count(row -> row.TipoTD == "T" && row.SituacaoTitular == "Ativo", eachrow(df_familia))

    return matricula, df_familia, n_membros, n_titulares_ativos
end


# =============================================
# FASE 4: PROJEÇÃO DA FAMÍLIA
# =============================================
"""
    projetar_familia(df_familia, mes_entrada, dict_crescimento, dict_crescimento_beneficio, dict_crescimento_carreira)

Projeta todos os membros de uma família a partir do mês de entrada.

# Parâmetros
- df_familia: DataFrame com os membros da família
- mes_entrada: Mês de entrada na projeção (0-based)
- dict_crescimento: Dicionário de crescimento monetário (indexado por AnoMes)
- dict_crescimento_beneficio: Dicionário de crescimento de benefício regular (indexado por AnoMes)
- dict_crescimento_carreira: Dicionário de crescimento de carreira (indexado por mês desde entrada)

# Retorna
- resultados: Array com os resultados da projeção para cada membro
"""
function projetar_familia(df_familia, mes_entrada, dict_crescimento, dict_crescimento_beneficio=Dict{Int,Float64}(), dict_crescimento_carreira=Dict{Int,Float64}())
    n_membros = nrow(df_familia)
    resultados = []

    for i in 1:n_membros
        row = df_familia[i, :]

        # Verifica se campo ReajPosEmpr existe, senão usa valor padrão
        reaj_pos_empr_valor = hasproperty(row, :ReajPosEmpr) ? row.ReajPosEmpr : ""

        # Projetar este membro com DUAS camadas de crescimento
        resultado = ProjecaodeMassaFutura(
            row.Matricula,
            row.Ordem,
            row.DtNascimento,
            row.Sexo,
            row.Salario,
            row.SalarioBPO,
            row.DataApos,
            row.TipoTD,
            row.VinculoDependente,
            row.Vinculo,
            ismissing(row.SituacaoTitular) ? "" : row.SituacaoTitular,
            dict_crescimento,
            dict_crescimento_beneficio,  # Reajuste de benefício regular
            row.TemVinculo,  # tem_vinculo
            mes_entrada,  # mês de entrada (Int)
            row.DtAdesao,  # dt_adesao (Date ou missing)
            row.Plano,  # plano
            row.Cargo,  # cargo
            row.Isento,  # isento
            row.UsoBloq,  # uso_bloq
            dict_crescimento_carreira,  # NOVO: crescimento de carreira
            reaj_pos_empr_valor  # reaj_pos_empr (com verificação)
        )

        push!(resultados, resultado)
    end

    return resultados
end


# =============================================
# FASE 5: ATUALIZAÇÃO DE TOTAIS (VERSÃO CORRIGIDA)
# =============================================
"""
    atualizar_totais_com_projecao!(dict_tit_ativos_atualizado, resultados_familia)

VERSÃO CORRIGIDA: Atualiza o dicionário de titulares ativos baseando-se nos
resultados REAIS da projeção, considerando apenas os períodos onde status_ativo == 1.

Esta função substitui atualizar_totais_futuros!() que assumia imortalidade.

# Argumentos
- dict_tit_ativos_atualizado: Dicionário a ser atualizado (modificado in-place)
- resultados_familia: Array de DataFrames com as projeções de cada membro da família

# Retorna
- n_titulares_adicionados: Número de titulares ativos efetivamente adicionados

# Nota
Esta função modifica dict_tit_ativos_atualizado in-place (!)
"""
function atualizar_totais_com_projecao!(dict_tit_ativos_atualizado, resultados_familia)
    n_titulares_adicionados = 0

    # Para cada resultado (cada membro da família)
    for resultado in resultados_familia
        # Verificar se é titular ativo (olhando a primeira linha)
        if nrow(resultado) > 0
            primeira_linha = resultado[1, :]

            # Se for titular ativo, contar apenas os meses onde realmente fica ativo
            if primeira_linha.tipo_td == "T" && primeira_linha.situacao_titular == "Ativo"
                titulares_contados = false

                for row in eachrow(resultado)
                    # Adicionar apenas se status_ativo == 1
                    if row.status_ativo == 1
                        anomes = row.AnoMes
                        dict_tit_ativos_atualizado[anomes] = get(dict_tit_ativos_atualizado, anomes, 0) + 1

                        if !titulares_contados
                            n_titulares_adicionados += 1
                            titulares_contados = true
                        end
                    end
                end
            end
        end
    end

    return n_titulares_adicionados
end


# =============================================
# NOTA: Função legada atualizar_totais_futuros!() foi removida
# Esta função assumia imortalidade e gerava contagens incorretas.
# Use atualizar_totais_com_projecao!() que considera mortalidade corretamente.
# =============================================


# =============================================
# FASE 6: CONSOLIDAÇÃO DOS RESULTADOS
# =============================================
"""
    consolidar_resultados(todos_resultados)

Consolida todos os resultados de projeções em um único DataFrame.

# Retorna
- df_all_futura: DataFrame consolidado com todas as projeções
"""
function consolidar_resultados(todos_resultados)
    if isempty(todos_resultados)
        return DataFrame()
    end

    return vcat(todos_resultados...)
end


# =============================================
# FASE 7: FUNÇÃO PRINCIPAL (ORQUESTRA TODAS AS FASES)
# =============================================
"""
    executar_reposicao_dinamica(dict_tit_ativos, dict_metas, AnoMes1, T, df_futuros, dict_crescimento, dict_crescimento_carreira; meta_constante=nothing, dict_modos=nothing)

Executa o processo completo de reposição dinâmica.

# Parâmetros
- dict_tit_ativos: Dicionário com contagem de titulares ativos por mês
- dict_metas: Dicionário com metas/ingressos de reposição por mês (ignorado se meta_constante != nothing)
- AnoMes1: Mês inicial da projeção
- T: Número de períodos
- df_futuros: DataFrame com pool de beneficiários futuros
- dict_crescimento: Crescimento monetário (indexado por AnoMes)
- dict_crescimento_carreira: Crescimento de carreira (indexado por mês desde entrada)
- meta_constante: (Opcional) Se fornecido, usa este valor fixo como meta (modo M) para todos os meses
- dict_modos: (Opcional) Dicionário AnoMes => "I" ou "M". Permite misturar modos por mês.
  - "I" (ingresso): o valor é a quantidade de novos titulares a entrar naquele mês
  - "M" (meta): o valor é o total desejado de titulares ativos (comportamento original)
  Se não fornecido, assume "M" para todos os meses.

# Retorna
- df_all_futura: DataFrame consolidado com todas as projeções da geração futura
- df_futuros_proc: DataFrame com todas as famílias processadas (dados originais)
- relatorio: Dicionário com estatísticas do processo
"""
function executar_reposicao_dinamica(dict_tit_ativos, dict_metas, AnoMes1, T, df_futuros, dict_crescimento, dict_crescimento_beneficio=Dict{Int,Float64}(), dict_crescimento_carreira=Dict{Int,Float64}(); meta_constante=nothing, dict_modos=nothing)

    # FASE 1: Inicialização
    dict_tit_ativos_atualizado, matriculas_disponiveis, meta_mensal, indice_atual = inicializar_reposicao(
        dict_tit_ativos, dict_metas, AnoMes1, df_futuros
    )

    # Exibir informação sobre modo de operação
    if meta_constante !== nothing
        println("\n⚙️  MODO: Meta Constante Ativado")
        println("   🎯 Meta fixa para todos os meses: $meta_constante titulares")
        println("   ℹ️  Arquivo MetasReposicao.xlsx será IGNORADO")
    elseif dict_modos !== nothing
        n_ingresso = count(v -> v == "I", values(dict_modos))
        n_meta = count(v -> v == "M", values(dict_modos))
        println("\n⚙️  MODO: Misto (Ingresso + Meta) do Excel")
        println("   📊 Meses com modo Ingresso (I): $n_ingresso")
        println("   📊 Meses com modo Meta (M): $n_meta")
    else
        println("\n⚙️  MODO: Metas do Excel")
        println("   📊 Usando metas variáveis do arquivo MetasReposicao.xlsx")
    end

    # Estruturas para armazenar resultados
    todas_familias_processadas = []
    todos_resultados_futuros = []
    familias_adicionadas = 0

    # FASE 2: Loop pelos meses
    println("\n1️⃣ ANALISANDO DÉFICITS E ADICIONANDO FAMÍLIAS:")

    for mes in 0:(T-1)
        anomes = evoluir_anomes(AnoMes1, mes)

        # Contador de ingressos já adicionados neste mês (para modo "I")
        ingressos_no_mes = 0

        # Análise de déficit
        tem_deficit, total_atual, valor, deficit, modo = analisar_deficit(
            anomes, dict_tit_ativos_atualizado, dict_metas, meta_mensal,
            meta_constante=meta_constante, dict_modos=dict_modos,
            ingressos_ja_adicionados=ingressos_no_mes
        )

        # Mostrar primeiros 10 meses e meses com déficit
        if mes < 10 || tem_deficit
            modo_label = modo == "I" ? "Ingresso" : "Meta"
            println("   Mês $(mes+1) ($anomes) [$modo_label]: Total=$total_atual, Valor=$valor, Déficit=$deficit")
        end

        # Adicionar famílias enquanto houver déficit
        while tem_deficit
            # FASE 3: Selecionar família SEQUENCIALMENTE
            matricula, df_familia, n_membros, n_titulares_ativos, indice_proximo, base_esgotada = selecionar_familia_sequencial(
                matriculas_disponiveis, df_futuros, indice_atual
            )

            # Verificar se a base foi esgotada
            if base_esgotada || matricula === nothing
                println("\n" * "="^60)
                println("⚠️  BASE DE FUTUROS ESGOTADA!")
                println("="^60)
                println("   • Total de famílias disponíveis: $(length(matriculas_disponiveis))")
                println("   • Total de famílias utilizadas: $familias_adicionadas")
                println("   • Mês atual: $(mes+1) ($anomes)")
                println("   • Déficit restante: $deficit titulares")
                println("\n❌ NÃO FOI POSSÍVEL ATINGIR A META!")
                println("   Encerrando processo de reposição...")
                println("="^60)
                break  # Sair do loop while
            end

            familias_adicionadas += 1

            modo_label = modo == "I" ? "INGRESSO" : "DÉFICIT"
            println("\n   🎯 $modo_label NO MÊS $(mes+1) ($anomes)!")
            println("      Adicionando família #$familias_adicionadas")
            println("      Matrícula: $matricula (índice: $indice_atual/$(length(matriculas_disponiveis)))")
            println("      Membros: $n_membros ($n_titulares_ativos titular(es) ativo(s))")

            # Atualizar índice para próxima seleção
            indice_atual = indice_proximo

            # FASE 4: Projetar família com DUAS camadas de crescimento
            resultados_familia = projetar_familia(df_familia, mes, dict_crescimento, dict_crescimento_beneficio, dict_crescimento_carreira)

            # Adicionar resultados ao array principal
            append!(todos_resultados_futuros, resultados_familia)

            # FASE 5: Atualizar totais futuros COM BASE NA PROJEÇÃO REAL (CORRIGIDO!)
            n_tit_adicionados = atualizar_totais_com_projecao!(
                dict_tit_ativos_atualizado, resultados_familia
            )

            println("      ✅ Titulares efetivamente adicionados (considerando mortalidade): $n_tit_adicionados")

            # Registrar família processada
            push!(todas_familias_processadas, (
                mes = mes,
                matricula = matricula,
                membros = n_membros,
                titulares_ativos = n_titulares_ativos,
                df_familia = df_familia
            ))

            # Atualizar contador de ingressos no mês (para modo "I")
            ingressos_no_mes += n_tit_adicionados

            # Recalcular déficit
            tem_deficit, total_atual, valor, deficit, modo = analisar_deficit(
                anomes, dict_tit_ativos_atualizado, dict_metas, meta_mensal,
                meta_constante=meta_constante, dict_modos=dict_modos,
                ingressos_ja_adicionados=ingressos_no_mes
            )
        end

        # Se a base foi esgotada, interromper o loop de meses também
        if indice_atual > length(matriculas_disponiveis)
            println("\n⚠️  Interrompendo processamento: base de futuros esgotada")
            break  # Sair do loop for (meses)
        end
    end

    # FASE 6: Criar DataFrame com dados originais das famílias processadas
    println("\n2️⃣ CRIANDO DATAFRAME DE FAMÍLIAS PROCESSADAS:")
    df_futuros_proc = DataFrame()
    for fam in todas_familias_processadas
        append!(df_futuros_proc, fam.df_familia)
    end
    println("   ✓ Total de registros (dados originais): $(nrow(df_futuros_proc))")

    # FASE 6: Consolidar projeções em um único DataFrame
    println("\n3️⃣ CONSOLIDANDO PROJEÇÕES DA GERAÇÃO FUTURA:")
    df_all_futura = consolidar_resultados(todos_resultados_futuros)
    println("   ✓ Total de linhas de projeção: $(nrow(df_all_futura))")
    println("   ✓ Total de beneficiários projetados: $(length(todos_resultados_futuros))")

    # Criar relatório
    relatorio = Dict(
        "familias_adicionadas" => familias_adicionadas,
        "total_membros" => length(todos_resultados_futuros),
        "total_linhas_projecao" => nrow(df_all_futura),
        "familias_processadas" => todas_familias_processadas
    )

    # Mostrar resumo final
    mostrar_resumo_reposicao(relatorio, AnoMes1)

    return df_all_futura, df_futuros_proc, relatorio
end


# =============================================
# FUNÇÃO AUXILIAR: MOSTRAR RESUMO
# =============================================
"""
    mostrar_resumo_reposicao(relatorio, AnoMes1)

Exibe resumo detalhado do processo de reposição.
"""
function mostrar_resumo_reposicao(relatorio, AnoMes1)
    println("\n" * "="^60)
    println("📊 RESUMO DA REPOSIÇÃO DINÂMICA:")
    println("="^60)
    println("   • Total de famílias adicionadas: $(relatorio["familias_adicionadas"])")
    println("   • Total de beneficiários projetados: $(relatorio["total_membros"])")
    println("   • Total de linhas de projeção: $(relatorio["total_linhas_projecao"])")

    familias_processadas = relatorio["familias_processadas"]

    if length(familias_processadas) > 0
        println("\n   Primeiras famílias adicionadas:")
        for (i, fam) in enumerate(familias_processadas)
            if i <= 5
                anomes_entrada = evoluir_anomes(AnoMes1, fam.mes)
                println("   $i. Mês $(fam.mes+1) ($anomes_entrada): Matrícula $(fam.matricula) ($(fam.membros) membros, $(fam.titulares_ativos) titular(es) ativo(s))")
            end
        end

        if length(familias_processadas) > 5
            println("   ... e mais $(length(familias_processadas) - 5) famílias")
        end

        # Verificar matrículas únicas (para confirmar que não há repetição)
        matriculas_unicas = length(unique([fam.matricula for fam in familias_processadas]))

        if matriculas_unicas == length(familias_processadas)
            println("\n   ✅ Seleção sequencial: TODAS as famílias são únicas (sem repetição)")
        else
            println("\n   ⚠️ Atenção: $(length(familias_processadas) - matriculas_unicas) famílias foram selecionadas mais de uma vez")
        end
    end

    println("\n✅ PROCESSAMENTO DINÂMICO CONCLUÍDO!")
    println("="^60)
end


# =============================================
# REPOSIÇÃO POR CARGO
# =============================================
# Sistema de reposição com filas separadas por cargo (Procurador, Auditor, Tecnico)
# Cada cargo tem sua própria base de futuros, metas e modo (I/M)
# =============================================

"""
    inicializar_reposicao_por_cargo(dict_tit_ativos_por_cargo, dict_metas_por_cargo, AnoMes1, dict_df_futuros, cargos)

Inicializa estruturas para reposição por cargo, com filas separadas.

# Parâmetros
- dict_tit_ativos_por_cargo: Dict{String, Dict{Int,Float64}} — titulares ativos por cargo
- dict_metas_por_cargo: Dict{String, Dict{Int,Int}} — metas por cargo
- AnoMes1: Mês inicial
- dict_df_futuros: Dict{String, DataFrame} — bases de futuros por cargo
- cargos: Vetor com nomes dos cargos

# Retorna
- dict_ativos_atualizado: Dict por cargo com contagens atualizáveis
- matriculas_por_cargo: Dict por cargo com listas de matrículas
- indices_por_cargo: Dict por cargo com índice sequencial atual
"""
function inicializar_reposicao_por_cargo(dict_tit_ativos_por_cargo, dict_metas_por_cargo, AnoMes1, dict_df_futuros, cargos)
    println("\n" * "="^60)
    println("📊 INICIALIZANDO SISTEMA DE REPOSIÇÃO POR CARGO")
    println("="^60)

    # Copiar dicionários de titulares ativos por cargo
    dict_ativos_atualizado = Dict{String, Any}()
    for cargo in cargos
        original = get(dict_tit_ativos_por_cargo, cargo, Dict{Int,Float64}())
        dict_ativos_atualizado[cargo] = Dict{Int,Float64}(k => Float64(v) for (k,v) in original)
    end

    # Criar listas de matrículas por cargo (ordem original de cada base)
    matriculas_por_cargo = Dict{String, Any}()
    indices_por_cargo = Dict{String, Int}()

    for cargo in cargos
        df_cargo = get(dict_df_futuros, cargo, DataFrame())
        if nrow(df_cargo) > 0
            matriculas_por_cargo[cargo] = unique(df_cargo.Matricula)
        else
            matriculas_por_cargo[cargo] = []
        end
        indices_por_cargo[cargo] = 1

        meta_inicial = get(get(dict_metas_por_cargo, cargo, Dict()), AnoMes1, 0)
        println("   ✓ $cargo: $(length(matriculas_por_cargo[cargo])) famílias disponíveis, meta inicial: $meta_inicial")
    end

    println("   ⚙️  MODO: Seleção SEQUENCIAL por cargo (filas independentes)")

    return dict_ativos_atualizado, matriculas_por_cargo, indices_por_cargo
end


"""
    calcular_metas_por_cargo_modo_m(deficit_total, dict_percentuais_cargo, anomes, cargos)

Para modo M, distribui o déficit total entre os cargos usando percentuais.
O arredondamento residual vai para o grupo Tecnico.

# Retorna
- Dict{String, Int} — quantidade de titulares a repor por cargo
"""
function calcular_metas_por_cargo_modo_m(deficit_total, dict_percentuais_cargo, anomes, cargos)
    metas = Dict{String, Int}()
    total_distribuido = 0

    # Obter percentuais para este mês
    for cargo in cargos
        perc = get(get(dict_percentuais_cargo, cargo, Dict()), anomes, 0.0)
        if cargo == "Tecnico"
            continue  # Tecnico recebe o resíduo
        end
        metas[cargo] = floor(Int, deficit_total * perc)
        total_distribuido += metas[cargo]
    end

    # Resíduo vai para Tecnico
    metas["Tecnico"] = deficit_total - total_distribuido

    return metas
end


"""
    executar_reposicao_dinamica_por_cargo(...)

Executa reposição dinâmica com filas separadas por cargo.

Cada cargo (Procurador, Auditor, Tecnico) tem:
- Sua própria base de futuros (BD_SAUDE_FUTUROS-Cargo.csv)
- Sua própria fila sequencial

# Modos:
- Modo "I": colunas D/E/F definem a quantidade EXATA de novos titulares por cargo
- Modo "M": coluna B define o TOTAL desejado de titulares ativos (todos os cargos somados).
  Quando há déficit (total atual < meta), o déficit é distribuído entre os cargos
  usando os percentuais das colunas D/E/F. Arredondamento vai para Tecnico.

# Redistribuição:
Se a base de um cargo esgotar, o déficit restante é redistribuído para os outros cargos.

# Parâmetros
- dict_tit_ativos_por_cargo: Dict{String, Dict{Int,Float64}} — titulares ativos por cargo (geração atual)
- dict_metas_por_cargo: Dict{String, Dict{Int,Int}} — para modo I: qtd exata por cargo
- dict_modos: Dict{Int,String} — modo por mês ("I" ou "M")
- dict_metas_total: Dict{Int,Int} — para modo M: meta TOTAL (coluna B)
- dict_percentuais_cargo: Dict{String, Dict{Int,Float64}} — para modo M: percentuais por cargo
- cargos: ["Procurador", "Auditor", "Tecnico"]

# Retorna
- df_all_futura: DataFrame consolidado
- df_futuros_proc: DataFrame com famílias processadas (dados originais)
- relatorio: Dicionário com estatísticas
"""
function executar_reposicao_dinamica_por_cargo(
    dict_tit_ativos_por_cargo,   # Dict{String, Dict{Int,Float64}}
    dict_metas_por_cargo,        # Dict{String, Dict{Int,Int}} — valores por cargo (modo I)
    dict_modos,                  # Dict{Int,String} — modo por mês
    dict_metas_total,            # Dict{Int,Int} — meta total (modo M, coluna B)
    dict_percentuais_cargo,      # Dict{String, Dict{Int,Float64}} — percentuais para modo M
    cargos,                      # ["Procurador", "Auditor", "Tecnico"]
    AnoMes1, T,
    dict_df_futuros,             # Dict{String, DataFrame} — bases separadas
    dict_crescimento,
    dict_crescimento_beneficio=Dict{Int,Float64}(),
    dict_crescimento_carreira=Dict{Int,Float64}();
    meta_constante=nothing
)
    # FASE 1: Inicialização por cargo
    dict_ativos_atualizado, matriculas_por_cargo, indices_por_cargo = inicializar_reposicao_por_cargo(
        dict_tit_ativos_por_cargo, dict_metas_por_cargo, AnoMes1, dict_df_futuros, cargos
    )

    # Estruturas para armazenar resultados
    todas_familias_processadas = []
    todos_resultados_futuros = []
    familias_adicionadas = 0
    familias_por_cargo = Dict(c => 0 for c in cargos)
    cargos_esgotados = Set{String}()

    println("\n1️⃣ ANALISANDO DÉFICITS E ADICIONANDO FAMÍLIAS POR CARGO:")

    for mes in 0:(T-1)
        anomes = evoluir_anomes(AnoMes1, mes)

        # Determinar modo do mês
        modo = get(dict_modos, anomes, "M")

        if modo == "I"
            # ===== MODO INGRESSO: cada cargo tem quantidade exata =====
            for cargo in cargos
                if cargo in cargos_esgotados
                    continue
                end

                valor_cargo = get(get(dict_metas_por_cargo, cargo, Dict{Int,Int}()), anomes, 0)
                if valor_cargo <= 0
                    continue
                end

                df_futuros_cargo = get(dict_df_futuros, cargo, DataFrame())
                ingressos_no_mes = 0

                if mes < 10 || valor_cargo > 0
                    println("   Mês $(mes+1) ($anomes) [$cargo/Ingresso]: Alvo=$valor_cargo")
                end

                while ingressos_no_mes < valor_cargo
                    matricula, df_familia, n_membros, n_titulares_ativos, indice_proximo, base_esgotada = selecionar_familia_sequencial(
                        matriculas_por_cargo[cargo], df_futuros_cargo, indices_por_cargo[cargo]
                    )

                    if base_esgotada || matricula === nothing
                        println("\n   ⚠️  Base de $cargo ESGOTADA! (modo I)")
                        println("      Famílias utilizadas: $(familias_por_cargo[cargo])")
                        println("      Ingressos faltantes: $(valor_cargo - ingressos_no_mes)")
                        push!(cargos_esgotados, cargo)

                        # Redistribuir ingressos restantes
                        faltantes = valor_cargo - ingressos_no_mes
                        if faltantes > 0
                            cargos_disponiveis = [c for c in cargos if !(c in cargos_esgotados)]
                            if !isempty(cargos_disponiveis)
                                println("      🔄 Redistribuindo $faltantes ingressos para: $(join(cargos_disponiveis, ", "))")
                                redistribuido = dividir_deficit_redistribuicao(faltantes, cargos_disponiveis)
                                for (c_red, qtd_red) in redistribuido
                                    if qtd_red > 0
                                        current_val = get(get(dict_metas_por_cargo, c_red, Dict{Int,Int}()), anomes, 0)
                                        dict_metas_por_cargo[c_red][anomes] = current_val + qtd_red
                                        println("         → $c_red: +$qtd_red titulares")
                                    end
                                end
                            end
                        end
                        break
                    end

                    familias_adicionadas += 1
                    familias_por_cargo[cargo] += 1
                    indices_por_cargo[cargo] = indice_proximo

                    println("\n   🎯 INGRESSO [$cargo] MÊS $(mes+1) ($anomes)!")
                    println("      Família #$(familias_por_cargo[cargo]) do cargo (total geral: #$familias_adicionadas)")
                    println("      Matrícula: $matricula (índice: $(indices_por_cargo[cargo]-1)/$(length(matriculas_por_cargo[cargo])))")
                    println("      Membros: $n_membros ($n_titulares_ativos titular(es) ativo(s))")

                    resultados_familia = projetar_familia(df_familia, mes, dict_crescimento, dict_crescimento_beneficio, dict_crescimento_carreira)
                    append!(todos_resultados_futuros, resultados_familia)

                    n_tit_adicionados = atualizar_totais_com_projecao!(dict_ativos_atualizado[cargo], resultados_familia)
                    println("      ✅ Titulares adicionados: $n_tit_adicionados")

                    push!(todas_familias_processadas, (
                        mes = mes, matricula = matricula, membros = n_membros,
                        titulares_ativos = n_titulares_ativos, cargo = cargo, df_familia = df_familia
                    ))

                    ingressos_no_mes += n_tit_adicionados
                end
            end

        elseif modo == "M"
            # ===== MODO META: verificar TOTAL GERAL contra meta da coluna B =====
            # Loop com redistribuição: quando um pool esgota, o déficit restante
            # é redistribuído para os cargos que ainda têm famílias disponíveis.
            # O loop repete até atingir a meta ou todos os pools esgotarem.
            meta_total = meta_constante !== nothing ? meta_constante : get(dict_metas_total, anomes, 0)

            if meta_total <= 0
                continue
            end

            rodada_meta = 0
            while true
                rodada_meta += 1

                # Calcular total atual SOMANDO TODOS OS CARGOS
                total_atual_geral = sum(get(dict_ativos_atualizado[c], anomes, 0) for c in cargos)

                if total_atual_geral >= meta_total
                    if rodada_meta == 1 && mes < 10
                        println("   Mês $(mes+1) ($anomes) [Meta]: Total=$(Int(total_atual_geral)), Meta=$meta_total → Sem déficit")
                    end
                    break
                end

                # Verificar se há cargos com pool disponível
                cargos_ativos = [c for c in cargos if !(c in cargos_esgotados)]
                if isempty(cargos_ativos)
                    if rodada_meta == 1
                        println("   Mês $(mes+1) ($anomes) [Meta]: Total=$(Int(total_atual_geral)), Meta=$meta_total → Todas as bases esgotadas!")
                    end
                    break
                end

                deficit_total = Int(meta_total - total_atual_geral)

                if rodada_meta == 1
                    println("   Mês $(mes+1) ($anomes) [Meta]: Total=$(Int(total_atual_geral)), Meta=$meta_total, Déficit=$deficit_total")
                end

                # Distribuir déficit: na 1ª rodada usa percentuais; nas seguintes distribui apenas entre cargos ativos
                if rodada_meta == 1
                    metas_deficit = calcular_metas_por_cargo_modo_m(deficit_total, dict_percentuais_cargo, anomes, cargos)
                    # Zerar cargos esgotados e redistribuir suas cotas para os ativos
                    cota_esgotados = isempty(cargos_esgotados) ? 0 : sum(get(metas_deficit, c, 0) for c in cargos if c in cargos_esgotados)
                    if cota_esgotados > 0
                        redistribuido = dividir_deficit_redistribuicao(cota_esgotados, cargos_ativos)
                        for c in cargos
                            if c in cargos_esgotados
                                metas_deficit[c] = 0
                            end
                        end
                        for (c_red, qtd_red) in redistribuido
                            metas_deficit[c_red] = get(metas_deficit, c_red, 0) + qtd_red
                        end
                    end
                else
                    # Rodadas seguintes: distribuir igualmente entre cargos ativos (resíduo → Tecnico)
                    metas_deficit = dividir_deficit_redistribuicao(deficit_total, cargos_ativos)
                    println("      Redistribuição (rodada $rodada_meta): $(join(["$c=$(get(metas_deficit, c, 0))" for c in cargos_ativos], ", "))")
                end

                if rodada_meta == 1
                    println("      Distribuição: $(join(["$c=$(get(metas_deficit, c, 0))" for c in cargos_ativos], ", "))")
                end

                # Adicionar famílias para cada cargo ativo
                algum_adicionou = false
                houve_esgotamento = false

                for cargo in cargos_ativos
                    qtd_alvo = get(metas_deficit, cargo, 0)
                    if qtd_alvo <= 0
                        continue
                    end

                    df_futuros_cargo = get(dict_df_futuros, cargo, DataFrame())
                    adicionados_cargo = 0

                    while adicionados_cargo < qtd_alvo
                        matricula, df_familia, n_membros, n_titulares_ativos, indice_proximo, base_esgotada = selecionar_familia_sequencial(
                            matriculas_por_cargo[cargo], df_futuros_cargo, indices_por_cargo[cargo]
                        )

                        if base_esgotada || matricula === nothing
                            println("\n   ⚠️  Base de $cargo ESGOTADA! (modo M, rodada $rodada_meta)")
                            println("      Famílias utilizadas: $(familias_por_cargo[cargo])")
                            println("      Faltam: $(qtd_alvo - adicionados_cargo) titulares deste cargo")
                            push!(cargos_esgotados, cargo)
                            houve_esgotamento = true
                            break
                        end

                        familias_adicionadas += 1
                        familias_por_cargo[cargo] += 1
                        indices_por_cargo[cargo] = indice_proximo
                        algum_adicionou = true

                        println("\n   🎯 DÉFICIT [$cargo] MÊS $(mes+1) ($anomes)!")
                        println("      Família #$(familias_por_cargo[cargo]) do cargo (total geral: #$familias_adicionadas)")
                        println("      Matrícula: $matricula (índice: $(indices_por_cargo[cargo]-1)/$(length(matriculas_por_cargo[cargo])))")
                        println("      Membros: $n_membros ($n_titulares_ativos titular(es) ativo(s))")

                        resultados_familia = projetar_familia(df_familia, mes, dict_crescimento, dict_crescimento_beneficio, dict_crescimento_carreira)
                        append!(todos_resultados_futuros, resultados_familia)

                        n_tit_adicionados = atualizar_totais_com_projecao!(dict_ativos_atualizado[cargo], resultados_familia)
                        println("      ✅ Titulares adicionados [$cargo]: $n_tit_adicionados")

                        push!(todas_familias_processadas, (
                            mes = mes, matricula = matricula, membros = n_membros,
                            titulares_ativos = n_titulares_ativos, cargo = cargo, df_familia = df_familia
                        ))

                        adicionados_cargo += n_tit_adicionados
                    end
                end

                # Se houve esgotamento, tentar nova rodada com cargos restantes
                if houve_esgotamento
                    continue  # Volta para o while, recalcula deficit e redistribui
                end

                # Se ninguém foi adicionado, parar (evita loop infinito)
                if !algum_adicionou
                    break
                end

                # Limitar rodadas para evitar loop infinito
                if rodada_meta >= 5
                    println("      ⚠️ Máximo de rodadas de redistribuição atingido.")
                    break
                end

                # Se não houve esgotamento e todos foram adicionados, o deficit foi preenchido
                break
            end
        end

        # Se todos os cargos esgotados, parar
        if length(cargos_esgotados) == length(cargos)
            println("\n⚠️  Todas as bases esgotadas. Encerrando.")
            break
        end
    end

    # Consolidação
    println("\n2️⃣ CRIANDO DATAFRAME DE FAMÍLIAS PROCESSADAS:")
    df_futuros_proc = DataFrame()
    for fam in todas_familias_processadas
        append!(df_futuros_proc, fam.df_familia)
    end
    println("   ✓ Total de registros (dados originais): $(nrow(df_futuros_proc))")

    println("\n3️⃣ CONSOLIDANDO PROJEÇÕES DA GERAÇÃO FUTURA:")
    df_all_futura = consolidar_resultados(todos_resultados_futuros)
    println("   ✓ Total de linhas de projeção: $(nrow(df_all_futura))")
    println("   ✓ Total de beneficiários projetados: $(length(todos_resultados_futuros))")

    # Relatório
    relatorio = Dict(
        "familias_adicionadas" => familias_adicionadas,
        "total_membros" => length(todos_resultados_futuros),
        "total_linhas_projecao" => nrow(df_all_futura),
        "familias_processadas" => todas_familias_processadas,
        "por_cargo" => Dict(c => familias_por_cargo[c] for c in cargos)
    )

    # Resumo
    mostrar_resumo_reposicao_por_cargo(relatorio, AnoMes1, cargos)

    return df_all_futura, df_futuros_proc, relatorio
end


"""
    dividir_deficit_redistribuicao(deficit, cargos_disponiveis)

Divide o déficit de redistribuição entre os cargos disponíveis.
Resíduo vai para Tecnico (se disponível) ou para o primeiro cargo.
"""
function dividir_deficit_redistribuicao(deficit::Int, cargos_disponiveis::Vector{String})
    n = length(cargos_disponiveis)
    por_cargo = div(deficit, n)
    residuo = deficit - por_cargo * n

    resultado = Dict{String, Int}()
    for c in cargos_disponiveis
        resultado[c] = por_cargo
    end

    # Resíduo vai para Tecnico se disponível, senão para o primeiro
    cargo_residuo = "Tecnico" in cargos_disponiveis ? "Tecnico" : cargos_disponiveis[1]
    resultado[cargo_residuo] += residuo

    return resultado
end


"""
    mostrar_resumo_reposicao_por_cargo(relatorio, AnoMes1, cargos)

Exibe resumo detalhado da reposição por cargo.
"""
function mostrar_resumo_reposicao_por_cargo(relatorio, AnoMes1, cargos)
    println("\n" * "="^60)
    println("📊 RESUMO DA REPOSIÇÃO POR CARGO:")
    println("="^60)
    println("   • Total de famílias adicionadas: $(relatorio["familias_adicionadas"])")
    println("   • Total de beneficiários projetados: $(relatorio["total_membros"])")
    println("   • Total de linhas de projeção: $(relatorio["total_linhas_projecao"])")

    por_cargo = relatorio["por_cargo"]
    println("\n   Por cargo:")
    for cargo in cargos
        println("      $cargo: $(get(por_cargo, cargo, 0)) famílias")
    end

    familias_processadas = relatorio["familias_processadas"]
    if length(familias_processadas) > 0
        println("\n   Primeiras famílias adicionadas:")
        for (i, fam) in enumerate(familias_processadas)
            if i <= 8
                anomes_entrada = evoluir_anomes(AnoMes1, fam.mes)
                cargo_label = hasproperty(fam, :cargo) ? " [$(fam.cargo)]" : ""
                println("   $i. Mês $(fam.mes+1) ($anomes_entrada):$cargo_label Matrícula $(fam.matricula) ($(fam.membros) membros)")
            end
        end
        if length(familias_processadas) > 8
            println("   ... e mais $(length(familias_processadas) - 8) famílias")
        end

        matriculas_unicas = length(unique([fam.matricula for fam in familias_processadas]))
        if matriculas_unicas == length(familias_processadas)
            println("\n   ✅ Todas as famílias são únicas (sem repetição)")
        else
            println("\n   ⚠️ $(length(familias_processadas) - matriculas_unicas) famílias repetidas")
        end
    end

    println("\n✅ PROCESSAMENTO POR CARGO CONCLUÍDO!")
    println("="^60)
end


# Exportar funções
export inicializar_reposicao
export analisar_deficit
export selecionar_familia  # Mantida para compatibilidade
export selecionar_familia_sequencial  # Nova função principal
export projetar_familia
export atualizar_totais_com_projecao!
export consolidar_resultados
export executar_reposicao_dinamica
export mostrar_resumo_reposicao
export inicializar_reposicao_por_cargo
export executar_reposicao_dinamica_por_cargo
export calcular_metas_por_cargo_modo_m
export dividir_deficit_redistribuicao
export mostrar_resumo_reposicao_por_cargo
