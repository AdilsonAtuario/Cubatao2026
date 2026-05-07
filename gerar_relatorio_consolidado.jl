# =============================================
# CALCULAR TOTAIS DE TITULARES ATIVOS
# =============================================
# Função simplificada para calcular apenas o total de titulares ativos por mês
# Usada pelo sistema de reposição dinâmica
#
# Parâmetros necessários:
#   - df_all: DataFrame com todas as projeções
#
# Retorna:
#   - dict_tit_ativos: Dicionário com total de titulares ativos por AnoMes
# =============================================

"""
    calcular_totais_titulares_ativos(df_all)

Calcula o total de titulares ativos por mês a partir do DataFrame de projeções.

Titulares ativos são aqueles que atendem TODAS as condições:
- tipo_td == "T" (é titular)
- situacao_titular == "Ativo" (não é aposentado nem pensionista)
- status_ativo == 1 (confirmação de status ativo na projeção)

# Retorna
Dicionário onde:
- Chave: AnoMes (Int) - período em formato YYYYMM
- Valor: Float64 - total de segurados ativos no período
"""
function calcular_totais_titulares_ativos(df_all::DataFrame)
    println("\n📊 Calculando totais de titulares ativos por mês...")

    # Filtrar apenas titulares ativos
    tit_ativos = filter(
        r -> r.tipo_td == "T" &&
             r.situacao_titular == "Ativo" &&
             r.status_ativo == 1,
        df_all
    )

    println("   ✓ Titulares ativos filtrados: $(nrow(tit_ativos)) registros")

    # Agrupar por AnoMes e somar qtd_segurados
    grouped = groupby(tit_ativos, :AnoMes)
    resumo = combine(grouped, :qtd_segurados => sum => :Total_Segurados)

    # Criar dicionário AnoMes => Total
    dict_tit_ativos = Dict(row.AnoMes => row.Total_Segurados for row in eachrow(resumo))

    println("   ✓ Períodos calculados: $(length(dict_tit_ativos))")
    println("✅ Cálculo concluído!\n")

    return dict_tit_ativos
end


"""
    calcular_totais_titulares_ativos_por_cargo(df_all, cargos)

Calcula o total de titulares ativos por mês, separado por cargo.

# Parâmetros
- df_all: DataFrame com todas as projeções
- cargos: Vetor de strings com os cargos (ex: ["Procurador", "Auditor", "Tecnico"])

# Retorna
Dicionário onde:
- Chave: String (cargo)
- Valor: Dict{Int, Float64} - total de segurados ativos por AnoMes para aquele cargo
"""
function calcular_totais_titulares_ativos_por_cargo(df_all::DataFrame, cargos::Vector{String})
    println("\n📊 Calculando totais de titulares ativos por mês e cargo...")

    # Filtrar apenas titulares ativos
    tit_ativos = filter(
        r -> r.tipo_td == "T" &&
             r.situacao_titular == "Ativo" &&
             r.status_ativo == 1,
        df_all
    )

    result = Dict{String, Any}()
    for cargo_nome in cargos
        cargo_filter = filter(r -> r.cargo == cargo_nome, tit_ativos)
        if nrow(cargo_filter) > 0
            grouped = groupby(cargo_filter, :AnoMes)
            resumo = combine(grouped, :qtd_segurados => sum => :Total_Segurados)
            result[cargo_nome] = Dict{Int, Float64}(row.AnoMes => Float64(row.Total_Segurados) for row in eachrow(resumo))
        else
            result[cargo_nome] = Dict{Int, Float64}()
        end
        println("   ✓ $cargo_nome: $(length(get(result, cargo_nome, Dict()))) períodos")
    end

    # Titulares com cargos não-mapeados (ex: ServicosGerais, (Ex)Diretor)
    # Descontar do grupo de maior número para não inflar o déficit
    nao_mapeados = filter(r -> !(r.cargo in cargos), tit_ativos)
    if nrow(nao_mapeados) > 0
        # Identificar o cargo com maior número de titulares (pelo total geral)
        totais_por_cargo = Dict(c => sum(values(result[c])) for c in cargos if !isempty(result[c]))
        cargo_maior = first(sort(collect(totais_por_cargo), by=x->x[2], rev=true))[1]

        grouped_nm = groupby(nao_mapeados, :AnoMes)
        resumo_nm = combine(grouped_nm, :qtd_segurados => sum => :Total_Segurados)
        total_nm = Int(sum(resumo_nm.Total_Segurados))

        # Somar ao grupo de maior número
        for row in eachrow(resumo_nm)
            anomes = row.AnoMes
            result[cargo_maior][anomes] = get(result[cargo_maior], anomes, 0.0) + Float64(row.Total_Segurados)
        end

        # Listar cargos não-mapeados
        cargos_nm = unique(nao_mapeados.cargo)
        println("   ⚠️ Cargos não-mapeados encontrados: $(join(cargos_nm, ", "))")
        println("      $total_nm titulares atribuídos ao grupo $cargo_maior")
    end

    println("✅ Cálculo por cargo concluído!\n")
    return result
end


# Exportar funções
export calcular_totais_titulares_ativos
export calcular_totais_titulares_ativos_por_cargo
