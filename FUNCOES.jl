# =============================================
# FUNÇÕES ATUARIAIS PARA PROJEÇÃO DE SAÚDE
# Sistema de projeção atuarial BACEN 2025
# Versão organizada e otimizada
# =============================================

using CSV, Dates, DataFrames, XLSX, Formatting, Random

# Constantes do sistema
const MaiorIdade = 24  # Idade limite para dependentes filhos
const SEPARADOR_LINHA = 9999999999.0  # Valor usado para separar blocos de dados nas exportações
const MAX_IDADE_FILHO_DEPENDENTE = 25  # Idade máxima para filho(a) manter vínculo como dependente presumido
const MESES_POR_ANO = 12  # Número de meses em um ano
const PERIODOS_PROJECAO_PADRAO = 240  # 20 anos × 12 meses
const CASAS_DECIMAIS_PADRAO = 2  # Precisão padrão para conversões numéricas

# Helper function para conversão segura para Float64
"""
    parseFloat64(x) -> Float64

Converte valor para Float64 de forma segura.
- Bool: true → 1.0, false → 0.0
- Numérico: converte diretamente
- String: parse para número
"""
function parseFloat64(x)
    if isa(x, Bool)
        return Float64(x)
    elseif isa(x, Number)
        return Float64(x)
    elseif isa(x, AbstractString)
        return parse(Float64, x)
    else
        return Float64(x)
    end
end

# =============================================
# 1. FUNÇÕES DE REPOSIÇÃO DE BENEFICIÁRIOS
# =============================================

# Carrega base de candidatos futuros
function carregar_bd_futuros(arquivo::String)
    try
        # Verificação de arquivo
        caminho = joinpath("..", "BASE", arquivo)
        if !isfile(caminho)
            println("⚠ Arquivo $arquivo não encontrado em BASE/")
            return DataFrame()
        end

        # Estrutura esperada (mesma do BD_SAUDE.csv)
        nameCols = ["Matricula", "Ordem", "DtNascimento", "Sexo", "Salario", "DataApos", "SalarioBPO", "TipoTD", "VinculoDependente", "Vinculo", "DtAdesao", "SituacaoTitular", "TemVinculo", "Plano"]
        typesCols = [String, String, Date, String, Float64, Date, Float64, String, String, String, Date, String, String, String]

        println("📂 Carregando $arquivo...")

        df_futuros = CSV.read(caminho,
            header = nameCols,
            types = typesCols,
            skipto = 2,
            delim = ';',
            decimal = ',',
            dateformat = "dd/mm/yyyy",
            DataFrame)

        println("✓ Base futura carregada: $(nrow(df_futuros)) beneficiários")

        # Validação básica
        if nrow(df_futuros) == 0
            println("⚠ Base futura está vazia")
            return DataFrame()
        end

        # Valida campos essenciais
        campos_obrigatorios = ["Matricula", "DtNascimento", "Sexo", "TipoTD", "DtAdesao"]
        for campo in campos_obrigatorios
            if sum(ismissing.(df_futuros[!, campo])) > 0
                println("⚠ Campo $campo tem valores missing na base futura")
            end
        end

        # Estatísticas básicas
        total_familias = length(unique(df_futuros.Matricula))
        total_titulares = count(x -> x == "T", df_futuros.TipoTD)

        println("  - Total de famílias: $total_familias")
        println("  - Total de titulares: $total_titulares")
        println("  - Beneficiários por família: $(round(nrow(df_futuros)/total_familias, digits=1))")

        return df_futuros

    catch e
        println("❌ Erro ao carregar base futura: $e")
        return DataFrame()
    end
end

# Carrega arquivo de metas anuais de reposição
function carregar_metas_reposicao(arquivo::String)
    try
        caminho = joinpath("..", "Tables", arquivo)
        if !isfile(caminho)
            println("⚠ Arquivo $arquivo não encontrado em Tables/")
            return Dict{Int, Int}()
        end

        println("📊 Carregando metas de reposição...")

        # Lê arquivo Excel
        df_metas = DataFrame(XLSX.readtable(caminho, "Sheet1", header=true))

        # Converte para dicionário Ano => Meta
        metas_dict = Dict{Int, Int}()

        for row in eachrow(df_metas)
            ano = Int(row.Ano)
            meta = Int(row.Meta_Titulares_Ativos)
            metas_dict[ano] = meta
        end

        # Validação de cobertura (20 anos)
        ano_inicial = parse(Int, string(AnoMes1)[1:4])
        anos_necessarios = ano_inicial:(ano_inicial+19)

        anos_faltando = []
        for ano in anos_necessarios
            if !haskey(metas_dict, ano)
                push!(anos_faltando, ano)
            end
        end

        if !isempty(anos_faltando)
            println("⚠ Anos sem meta definida: $(join(anos_faltando, ", "))")
            # Usa meta do último ano disponível para anos faltando
            if !isempty(metas_dict)
                ultima_meta = maximum(values(metas_dict))
                for ano in anos_faltando
                    metas_dict[ano] = ultima_meta
                end
                println("  - Preenchido com meta padrão: $ultima_meta")
            end
        end

        println("✓ Metas carregadas para $(length(metas_dict)) anos")

        # Mostra amostra
        anos_ordenados = sort(collect(keys(metas_dict)))
        println("  Amostra: $(anos_ordenados[1])=$(metas_dict[anos_ordenados[1]]) ... $(anos_ordenados[end])=$(metas_dict[anos_ordenados[end]])")

        return metas_dict

    catch e
        println("❌ Erro ao carregar metas: $e")
        return Dict{Int, Int}()
    end
end

# Verifica necessidade de reposição comparando com meta anual
function verificar_necessidade_reposicao(titulares_ativos_atual::Int, ano_projecao::Int, metas_dict::Dict{Int, Int})
    meta_ano = get(metas_dict, ano_projecao, 0)

    if meta_ano == 0
        return 0  # Sem meta definida = sem reposição
    end

    deficit = max(0, meta_ano - titulares_ativos_atual)
    return deficit
end

# =============================================
# 2. FUNÇÕES DE DATA E TEMPO
# =============================================

# Converte YYYYMM para objeto Date (último dia do mês)
function inteiro_para_data(numero::Int)
    ano = div(numero, 100)
    mes = mod(numero, 100)

    if mes < 1 || mes > 12
        error("Mês inválido: $mes. Deve estar entre 1 e 12.")
    end

    return lastdayofmonth(Date(ano, mes, 1))
end

# Calcula idade em anos completos a partir de YYYYMM e data nascimento
function calcular_idade_anomes(anomes::Int, data_nascimento::Date)
    data_referencia = inteiro_para_data(anomes)
    idade = year(data_referencia) - year(data_nascimento)
    
    # Ajusta se ainda não fez aniversário
    if month(data_referencia) < month(data_nascimento) || 
       (month(data_referencia) == month(data_nascimento) && day(data_referencia) < day(data_nascimento))
        idade -= 1
    end
    
    return idade
end

# Adiciona meses ao formato YYYYMM
function evoluir_anomes(anomes::Int, meses::Int=1)
    ano = div(anomes, 100)
    mes = mod(anomes, 100)
    mes += meses

    while mes > MESES_POR_ANO
        mes -= MESES_POR_ANO
        ano += 1
    end

    while mes < 1
        mes += MESES_POR_ANO
        ano -= 1
    end
    
    return ano * 100 + mes
end

# =============================================
# 3. FUNÇÕES DE TÁBUA ATUARIAL E CARREGAMENTO DE DADOS
# =============================================

# Função genérica para carregar CSV com configurações brasileiras
function carregar_csv_brasileiro(caminho::String; types_dict=nothing, header=nothing, skipto=1)
    """
    Carrega CSV com padrão brasileiro (separador ; e decimal ,)

    Parâmetros:
    - caminho: Caminho do arquivo (relativo ou absoluto)
    - types_dict: Dicionário de tipos das colunas (opcional)
    - header: Nomes das colunas (opcional)
    - skipto: Linha inicial (padrão 1)
    """
    params = Dict(
        :delim => ';',
        :decimal => ',',
        :skipto => skipto
    )

    # Se header não for especificado, deixa o CSV detectar automaticamente
    if !isnothing(header)
        params[:header] = header
    end

    # Se types_dict for especificado, adiciona ao params
    if !isnothing(types_dict)
        params[:types] = types_dict
    end

    return CSV.read(caminho, DataFrame; params...)
end

# =============================================
# NOTA: Funções legadas removidas nesta seção:
# - carregar_base_segurados_futuros() - usar carregar_bd_futuros() em vez disso
# - carregar_base_combinada() - não utilizada no workflow principal
# - gerar_resultados_individuais_adicionais() - não utilizada no workflow principal
# =============================================

# Carrega tábua atuarial do CSV
function carregar_tabua_atuarial(caminho_tabela)
    # Se já tem o caminho completo, usa direto. Senão, constrói o caminho
    if contains(caminho_tabela, "Tables")
        caminho_completo = caminho_tabela
    else
        caminho_completo = joinpath("..", "Tables", caminho_tabela)
    end

    # Primeiro lê sem especificar tipos para ver os nomes das colunas
    df_temp = CSV.read(caminho_completo,
                      delim=';',
                      decimal=',',
                      DataFrame,
                      limit=1)

    # Pega os nomes reais das colunas (pode incluir BOM)
    col_names = names(df_temp)

    # Encontra o nome correto da primeira coluna (pode ter BOM)
    age_col = col_names[1]  # Pode ser "age" ou "﻿age"

    # Define tipos usando os nomes corretos
    types_dict = Dict(
        age_col => Int,
        "qxM_d" => Float64,
        "qxM_w" => Float64,
        "qxM_i" => Float64,
        "qxF_d" => Float64,
        "qxF_w" => Float64,
        "qxF_i" => Float64,
        "qx_di" => Float64
    )

    # Lê o arquivo completo com os tipos corretos
    actuarial_table = CSV.read(caminho_completo,
                               delim=';',
                               decimal=',',
                               types=types_dict,
                               DataFrame)

    # Renomeia a primeira coluna para "age" se necessário
    if age_col != "age"
        rename!(actuarial_table, age_col => :age)
    end

    return actuarial_table
end

# Cria estrutura vazia da tábua de serviço
function empty_service_table(W)
    ServiceTable = DataFrame()
    ServiceTable[!,:x] = 1:W
    
    # Probabilidades brutas da tábua original
    ServiceTable[!,:qxMdLinha] = zeros(W)
    ServiceTable[!,:qxMwLinha] = zeros(W) 
    ServiceTable[!,:qxMiLinha] = zeros(W)
    ServiceTable[!,:qxFdLinha] = zeros(W)
    ServiceTable[!,:qxFWLinha] = zeros(W)
    ServiceTable[!,:qxFiLinha] = zeros(W)
    ServiceTable[!,:qxdiLinha] = zeros(W)
    
    # Probabilidades líquidas (ajustadas para múltiplos decrementos)
    ServiceTable[!,:qxMd] = zeros(W)    # Morte masculina
    ServiceTable[!,:qxMw] = zeros(W)    # Rotatividade masculina
    ServiceTable[!,:qxMi] = zeros(W)    # Invalidez masculina
    ServiceTable[!,:qxMT] = zeros(W)    # Total saídas masculinas
    ServiceTable[!,:qxMTi] = zeros(W)   # Total saídas masculinas (invalidez como morte)
    ServiceTable[!,:pxMT] = zeros(W)    # Permanência masculina
    ServiceTable[!,:pxMTi] = zeros(W)   # Permanência masculina (invalidez como morte)
    
    ServiceTable[!,:qxFd] = zeros(W)    # Morte feminina
    ServiceTable[!,:qxFw] = zeros(W)    # Rotatividade feminina
    ServiceTable[!,:qxFi] = zeros(W)    # Invalidez feminina
    ServiceTable[!,:qxFT] = zeros(W)    # Total saídas femininas
    ServiceTable[!,:qxFTi] = zeros(W)   # Total saídas femininas (invalidez como morte)
    ServiceTable[!,:pxFT] = zeros(W)    # Permanência feminina
    ServiceTable[!,:pxFTi] = zeros(W)   # Permanência feminina (invalidez como morte)
    
    ServiceTable[!,:qxdi] = zeros(W)    # Morte por invalidez (ambos sexos)
    
    return ServiceTable
end

# Constrói tábua de serviço com ajustes para múltiplos decrementos
function load_service_table(actuarial_table)
    # Se for string, carrega do arquivo
    if isa(actuarial_table, String)
        actuarial_table = carregar_tabua_atuarial(actuarial_table)
    end

    W = size(actuarial_table, 1)
    ServiceTable = empty_service_table(W)
    
    # Copia valores brutos da tábua original
    ServiceTable[!,:qxMdLinha] = actuarial_table[!,:qxM_d]
    ServiceTable[!,:qxMwLinha] = actuarial_table[!,:qxM_w]
    ServiceTable[!,:qxMiLinha] = actuarial_table[!,:qxM_i]
    ServiceTable[!,:qxFdLinha] = actuarial_table[!,:qxF_d]
    ServiceTable[!,:qxFwLinha] = actuarial_table[!,:qxF_w]
    ServiceTable[!,:qxFiLinha] = actuarial_table[!,:qxF_i]
    ServiceTable[!,:qxdiLinha] = actuarial_table[!,:qx_di]
    
    # Calcula probabilidades líquidas com fórmula de múltiplos decrementos
    for i in 1:W
        ServiceTable[i,:qxdi] = ServiceTable[i,:qxdiLinha]
        
        # Masculino: qx_líquido = qx_bruto * (1 - 0.5*outras_causas)
        ServiceTable[i,:qxMd] = ServiceTable[i,:qxMdLinha] * (1 - 0.5*ServiceTable[i,:qxMwLinha]) * (1 - 0.5*ServiceTable[i,:qxMiLinha])
        ServiceTable[i,:qxMw] = ServiceTable[i,:qxMwLinha] * (1 - 0.5*ServiceTable[i,:qxMdLinha]) * (1 - 0.5*ServiceTable[i,:qxMiLinha])
        ServiceTable[i,:qxMi] = ServiceTable[i,:qxMiLinha] * (1 - 0.5*ServiceTable[i,:qxMdLinha]) * (1 - 0.5*ServiceTable[i,:qxMwLinha])
        
        ServiceTable[i,:qxMT] = ServiceTable[i,:qxMd] + ServiceTable[i,:qxMw] + ServiceTable[i,:qxMi]
        ServiceTable[i,:qxMTi] = ServiceTable[i,:qxdi] + ServiceTable[i,:qxMw] + ServiceTable[i,:qxMi]
        ServiceTable[i,:pxMT] = 1 - ServiceTable[i,:qxMT]
        ServiceTable[i,:pxMTi] = 1 - ServiceTable[i,:qxMTi]
        
        # Feminino
        ServiceTable[i,:qxFd] = ServiceTable[i,:qxFdLinha] * (1 - 0.5*ServiceTable[i,:qxFwLinha]) * (1 - 0.5*ServiceTable[i,:qxFiLinha])
        ServiceTable[i,:qxFw] = ServiceTable[i,:qxFwLinha] * (1 - 0.5*ServiceTable[i,:qxFdLinha]) * (1 - 0.5*ServiceTable[i,:qxFiLinha])
        ServiceTable[i,:qxFi] = ServiceTable[i,:qxFiLinha] * (1 - 0.5*ServiceTable[i,:qxFdLinha]) * (1 - 0.5*ServiceTable[i,:qxFwLinha])
        
        ServiceTable[i,:qxFT] = ServiceTable[i,:qxFd] + ServiceTable[i,:qxFw] + ServiceTable[i,:qxFi]
        ServiceTable[i,:qxFTi] = ServiceTable[i,:qxdi] + ServiceTable[i,:qxFw] + ServiceTable[i,:qxFi]
        ServiceTable[i,:pxFT] = 1 - ServiceTable[i,:qxFT]
        ServiceTable[i,:pxFTi] = 1 - ServiceTable[i,:qxFTi]
    end
    
    return ServiceTable 
end

# Cache global para probabilidades (otimização para 30k registros)
const PROB_CACHE = Dict{Tuple{Int, String, String}, Float64}()

# Obtém probabilidade específica da tábua de serviço (com cache)
function qx(idade, sexo, evento)
    # Verifica cache primeiro
    cache_key = (idade, sexo, evento)
    if haskey(PROB_CACHE, cache_key)
        return PROB_CACHE[cache_key]
    end
    
    idade_tabela = idade + 1  # Ajuste de indexação
    
    # Validação rápida de idade
    if idade_tabela < 1 || idade_tabela > size(ServiceTable, 1)
        error("Idade $idade fora do intervalo válido")
    end
    
    # Mapeamento direto usando símbolos
    campo = if evento == "Morte"
        sexo == "M" ? :qxMd : :qxFd
    elseif evento == "Invalidez"
        sexo == "M" ? :qxMi : :qxFi
    elseif evento == "Rotatividade"
        sexo == "M" ? :qxMw : :qxFw
    elseif evento == "Sairqqcausa"
        sexo == "M" ? :qxMT : :qxFT
    elseif evento == "Ficarqqcausa"
        sexo == "M" ? :pxMT : :pxFT
    elseif evento == "Ficarqqcausai"
        sexo == "M" ? :pxMTi : :pxFTi
    elseif evento == "MorteInv"
        :qxdi
    else
        error("Combinação de evento '$evento' e sexo '$sexo' não reconhecida")
    end
    
    # Acesso direto por índice (mais rápido que findfirst)
    valor = ServiceTable[idade_tabela, campo]
    
    # Armazena no cache
    PROB_CACHE[cache_key] = valor
    
    return valor
end

# Limpa o cache de probabilidades (usar quando trocar de tábua)
function limpar_cache_probabilidades()
    empty!(PROB_CACHE)
end

# Obtém probabilidade mensal (conversão matemática correta)
function qx_mensal(idade, sexo, evento, periodo::Int=12)
    prob_anual = qx(idade, sexo, evento)
    
    # Para probabilidades de permanência (px), usa raiz: px_mensal = px_anual^(1/12)
    # Para probabilidades de saída (qx), usa: qx_mensal = 1 - (1-qx_anual)^(1/12)
    if evento in ["Ficarqqcausa", "Ficarqqcausai"]
        # Probabilidade de permanência: usa raiz
        return prob_anual^(1/periodo)
    else
        # Probabilidade de saída: usa complemento
        return 1 - (1 - prob_anual)^(1/periodo)
    end
end

# =============================================
# 4. FUNÇÕES DE CUSTOS ASSISTENCIAIS
# =============================================

# Carrega tabelas de custos assistenciais dos arquivos CSV por sexo
function carregar_tabelas_custo_assistencial()
    tabelas = Dict{String, DataFrame}()
    
    # Lista de arquivos para carregar
    arquivos = Dict(
        "M" => "CustoAssistencialMale.csv",
        "F" => "CustoAssistencialFemale.csv"
    )
    
    for (sexo, nome_arquivo) in arquivos
        try
            caminho_arquivo = joinpath("..", "Tables", nome_arquivo)
            
            if !isfile(caminho_arquivo)
                println("⚠ Arquivo $nome_arquivo não encontrado em Tables/")
                tabelas[sexo] = DataFrame()
                continue
            end
            
            # Carrega CSV com cabeçalho detectado automaticamente
            tabela = CSV.read(caminho_arquivo,
                             delim=';',
                             decimal=',',
                             header=true,  # Força detecção do cabeçalho
                             DataFrame)
            
            tabelas[sexo] = tabela
            println("✓ $nome_arquivo carregado com sucesso")
            
        catch e
            println("❌ Erro ao carregar $nome_arquivo:")
            println("  Tipo do erro: $(typeof(e))")
            println("  Mensagem: $e")
            println("  Caminho: $caminho_arquivo")
            println("  Arquivo existe? $(isfile(caminho_arquivo))")
            tabelas[sexo] = DataFrame()
        end
    end
    
    return tabelas
end

# Função wrapper que carrega e cria o dicionário com distinção por sexo
function criar_dict_custo_assistencial()
    tabelas = carregar_tabelas_custo_assistencial()
    
    # Cria dicionário com chave (idade, anomes, sexo) -> valor
    dict_custo = Dict{Tuple{Int, Int, String}, Float64}()
    
    for (sexo, tabela) in tabelas
        if !isempty(tabela)
            # Processa cada tabela e adiciona ao dicionário principal
            dict_temp = criar_dict_custo_assistencial_from_table(tabela)
            
            # Adiciona sexo como terceira dimensão da chave
            for ((idade, anomes), valor) in dict_temp
                dict_custo[(idade, anomes, sexo)] = valor
            end
        end
    end
    
    if isempty(dict_custo)
        println("⚠ Nenhuma tabela de custo carregada - retornando dicionário vazio")
        println("  Debug - Tabelas carregadas:")
        for (sexo, tabela) in tabelas
            println("    $sexo: $(nrow(tabela)) linhas, $(ncol(tabela)) colunas")
            if nrow(tabela) > 0
                println("    Primeiras colunas: $(names(tabela)[1:min(3, ncol(tabela))])")
            end
        end
    else
        println("✓ Dicionário de custos criado com $(length(dict_custo)) entradas")
    end
    
    return dict_custo
end

# Cria dicionário unificado de custos (M e F usam mesma tabela)
function criar_dict_custo_assistencial_from_table(tabela_custo)
    dict_custo = Dict{Tuple{Int, Int}, Float64}()
    colunas = names(tabela_custo)

    println("  Debug - Processando tabela com $(nrow(tabela_custo)) linhas e $(length(colunas)) colunas")
    println("  Debug - Primeiras 5 colunas: $(colunas[1:min(5, length(colunas))])")

    # Pre-allocate for better performance
    sizehint!(dict_custo, nrow(tabela_custo) * (length(colunas) - 1))

    # Se as colunas são nomeadas genericamente (Column1, Column2),
    # assume que a primeira linha contém os nomes reais
    if startswith(string(colunas[1]), "Column")
        println("  Debug - Detectado nomes genéricos de colunas, usando primeira linha como cabeçalho")

        # Pega os nomes reais da primeira linha
        nomes_reais = []
        for j in 1:length(colunas)
            nome_real = tabela_custo[1, j]
            push!(nomes_reais, string(nome_real))
        end

        println("  Debug - Nomes reais detectados: $(nomes_reais[1:min(5, length(nomes_reais))])")

        # Processa os dados a partir da segunda linha
        for i in 2:nrow(tabela_custo)
            # A primeira coluna contém a idade
            idade_val = tabela_custo[i, 1]

            # Tenta converter para inteiro - se falhar, pula esta linha
            idade = try
                if isa(idade_val, Integer)
                    Int(idade_val)
                elseif isa(idade_val, Real)
                    Int(round(idade_val))
                elseif isa(idade_val, AbstractString)
                    parse(Int, strip(string(idade_val)))
                else
                    continue
                end
            catch
                continue
            end

            for j in 2:length(colunas)
                # Usa o nome real da coluna
                col_name = nomes_reais[j]

                # Tenta converter para inteiro (formato YYYYMM)
                ano_mes = try
                    parse(Int, col_name)
                catch
                    continue
                end

                # Obtém o valor e converte para Float64
                valor_raw = tabela_custo[i, j]
                valor = try
                    if isa(valor_raw, Real)
                        Float64(valor_raw)
                    elseif isa(valor_raw, AbstractString)
                        parse(Float64, replace(string(valor_raw), "," => "."))
                    elseif ismissing(valor_raw)
                        0.0
                    else
                        0.0
                    end
                catch
                    0.0
                end

                dict_custo[(idade, ano_mes)] = valor
            end
        end
    else
        # Código original para quando os nomes das colunas estão corretos
        for i in 1:nrow(tabela_custo)
            idade_val = tabela_custo[i, 1]

            idade = try
                if isa(idade_val, Integer)
                    Int(idade_val)
                elseif isa(idade_val, Real)
                    Int(round(idade_val))
                elseif isa(idade_val, AbstractString)
                    idade_str = strip(string(idade_val))
                    if occursin("idade", lowercase(idade_str)) || occursin("/", idade_str)
                        continue
                    end
                    parse(Int, idade_str)
                else
                    continue
                end
            catch
                continue
            end

            for j in 2:length(colunas)
                col_name = String(Symbol(colunas[j]))

                ano_mes = try
                    parse(Int, col_name)
                catch
                    continue
                end

                valor_raw = tabela_custo[i, j]
                valor = try
                    if isa(valor_raw, Real)
                        Float64(valor_raw)
                    elseif isa(valor_raw, AbstractString)
                        parse(Float64, replace(string(valor_raw), "," => "."))
                    elseif ismissing(valor_raw)
                        0.0
                    else
                        0.0
                    end
                catch
                    0.0
                end

                dict_custo[(idade, ano_mes)] = valor
            end
        end
    end

    println("  Debug - Dicionário criado com $(length(dict_custo)) entradas")
    return dict_custo
end

# Obtém custo assistencial por idade, mês e sexo
function obter_custo_assistencial(dict_custo::Dict, idade::Int, ano_mes::Int, sexo::String="M")
    # Tenta primeiro com a chave de 3 elementos (novo formato)
    chave_3 = (idade, ano_mes, sexo)
    if haskey(dict_custo, chave_3)
        return dict_custo[chave_3]
    end
    
    # Fallback para chave de 2 elementos (compatibilidade com formato antigo)
    chave_2 = (idade, ano_mes)
    if haskey(dict_custo, chave_2)
        return dict_custo[chave_2]
    end
    
    return 0.0
end

# =============================================
# 5. FUNÇÕES DE FORMATAÇÃO
# =============================================

# Formata números para padrão brasileiro com precisão configurável
function convertReal(x, precision::Int=2)
    replace(replace(replace(format(x, commas=true, precision=precision, stripzeros=true),
            ","=>"_"), "."=>","), "_"=>".")
end

# Mantém funções antigas para compatibilidade
convertReal2(x) = convertReal(x, 2)
convertReal6(x) = convertReal(x, 6)

# =============================================
# 6. FUNÇÕES DE EXPORTAÇÃO EXCEL
# =============================================

# Calcula endereços de células Excel para exportação
function Ref(df, Reference, jumpDown, jumpRight)
    cn = XLSX.CellRef(Reference)
    numLinInicial = XLSX.row_number(cn) + jumpDown
    numColInicial = XLSX.column_number(cn) + jumpRight  
    numLinAdd = size(df)[1] - 1
    numColAdd = size(df)[2] - 1
    numlinFinal = numLinInicial + numLinAdd
    numcolFinal = numColInicial + numColAdd
    LetterI = XLSX.encode_column_number(numColInicial)
    LetterF = XLSX.encode_column_number(numcolFinal)
    
    if size(df)[2] == 1 
        adress1 = Reference
    else     
        adress1 = LetterI*string(numLinInicial)*":"*LetterF*string(numLinInicial)
    end
    adress2 = LetterI*string(numLinInicial + 1)*":"*LetterF*string(numlinFinal+1)
    
    return adress1, adress2 
end

# Exporta DataFrame para planilha Excel
function PrintingData(data, filename, sheetname, Reference, jump1, jump2, Label, xf)
    if size(data,1) == 0 
        return nothing
    end

    dataTemp = Matrix(data)
    adress1, adress2 = Ref(dataTemp, Reference, jump1, jump2)

    sheet = xf[sheetname]
    sheet[Reference] = Label
    sheet[adress1] = permutedims(string.(names(data)))
    sheet[adress2] = dataTemp
end

# =============================================
# 7. FUNÇÕES DE CONTRIBUIÇÃO
# =============================================

# Percentuais de contribuição para participantes e dependentes por faixa etária
PercPartDep(idade) = (
    idade in 0:17 ? 1 :
    idade in 18:29 ? 1.2 :
    idade in 30:39 ? 1.44 :
    idade in 40:49 ? 1.73 :
    idade in 50:59 ? 2.08 :
    idade in 60:69 ? 2.5 : 3
)

# Pisos de contribuição para participantes e dependentes por faixa etária
PisoPartDep(idade) = (
    idade in 0:17 ? 30 :
    idade in 18:29 ? 40 :
    idade in 30:39 ? 50 :
    idade in 40:49 ? 60 :
    idade in 50:59 ? 80 :
    idade in 60:69 ? 100 : 120
)

# Percentuais de contribuição para agregados por faixa etária
PercAgregado(idade) = (
    idade in 0:17 ? 1.1 :
    idade in 18:29 ? 1.42 :
    idade in 30:39 ? 1.82 :
    idade in 40:49 ? 2.34 :
    idade in 50:59 ? 3.02 :
    idade in 60:69 ? 3.88 : 5
)

# Pisos de contribuição para agregados por faixa etária
PisoAgregado(idade) = (
    idade in 0:17 ? 40 :
    idade in 18:29 ? 50 :
    idade in 30:39 ? 60 :
    idade in 40:49 ? 70 :
    idade in 50:59 ? 90 :
    idade in 60:69 ? 120 : 150
)

# Calcula percentual de contribuição da tabela (retorna o percentual fixo da faixa etária)
function PercentualContribuicao(idade, VinculoDependente, salario)
    if VinculoDependente == "Pre"
        return PercPartDep(idade)
    else
        return PercAgregado(idade)
    end
end

# Calcula contribuição baseada na idade, vínculo e salário
function Contribuicao(idade, VinculoDependente, salario)
    if VinculoDependente == "Pre"
        ContribuicaoTemp = max(PercPartDep(idade)/100 * salario, PisoPartDep(idade))
    else
        ContribuicaoTemp = max(PercAgregado(idade)/100 * salario, PisoAgregado(idade))
    end
    return ContribuicaoTemp
end

# =============================================
# 8. FUNÇÕES DE OTIMIZAÇÃO PARA ALTO VOLUME
# =============================================

# Pré-calcula tabela de probabilidades mensais para todas as idades
function criar_tabela_probabilidades_mensais(service_table, periodo=12)
    max_idade = maximum(service_table.x) - 1
    
    # Cria dicionário para acesso O(1)
    prob_mensal = Dict{Tuple{Int, String, String}, Float64}()
    
    eventos = ["Morte", "Invalidez", "Rotatividade", "Sairqqcausa", "Ficarqqcausa"]
    sexos = ["M", "F"]
    
    for idade in 0:max_idade, evento in eventos, sexo in sexos
        prob_anual = qx(idade, sexo, evento)
        prob_mensal[(idade, sexo, evento)] = if evento in ["Ficarqqcausa", "Ficarqqcausai"]
            prob_anual^(1/periodo)
        else
            1 - (1 - prob_anual)^(1/periodo)
        end
    end
    
    return prob_mensal
end

# Versão otimizada de qx_mensal usando cache
function qx_mensal_otimizado(idade, sexo, evento, tabela_prob_mensal)
    return get(tabela_prob_mensal, (idade, sexo, evento), 0.0)
end

# =============================================
# 9. FUNÇÕES DE CRESCIMENTO SALARIAL
# =============================================

# Carrega dados de crescimento salarial do arquivo Excel
function carregar_crescimento_salarial()
    dict_crescimento = Dict{Int, Float64}()

    try
        # Usa caminho relativo
        caminho_arquivo = joinpath("..", "Tables", "CrescimentoSalarial.xlsx")

        if !isfile(caminho_arquivo)
            println("⚠ Arquivo CrescimentoSalarial.xlsx não encontrado em Tables/")
            return dict_crescimento
        end

        # Lê o arquivo Excel
        xf = XLSX.readxlsx(caminho_arquivo)

        # Verifica se existe a planilha correta
        sheet_names = XLSX.sheetnames(xf)
        sheet_name = "Projeçao_Salario" in sheet_names ? "Projeçao_Salario" :
                     "Projecao_Salario" in sheet_names ? "Projecao_Salario" :
                     first(sheet_names)

        sheet = xf[sheet_name]

        # Lê os dados da planilha
        data_matrix = sheet[:]

        if size(data_matrix, 1) < 2 || size(data_matrix, 2) < 2
            println("⚠ Planilha CrescimentoSalarial.xlsx está vazia ou mal formatada")
            return dict_crescimento
        end

        # Detecta o formato dos dados
        # Formato 1: Transposto (linha 2 = AnoMes, linha 3 = Ajuste)
        if size(data_matrix, 1) >= 3 && size(data_matrix, 2) >= 2
            # Verifica se a primeira coluna contém "AnoMes" e "Ajuste"
            col1_val1 = data_matrix[2, 1]
            col1_val2 = data_matrix[3, 1]

            if !ismissing(col1_val1) && !ismissing(col1_val2)
                if (isa(col1_val1, String) && occursin("AnoMes", string(col1_val1))) ||
                   (isa(col1_val2, String) && occursin("Ajuste", string(col1_val2)))
                    # Formato transposto detectado
                    println("  - Formato transposto detectado")

                    # Processa as colunas (cada coluna é um mês)
                    for j in 2:size(data_matrix, 2)
                        try
                            anomes_val = data_matrix[2, j]  # Linha 2 = AnoMes
                            ajuste_val = data_matrix[3, j]  # Linha 3 = Ajuste

                            if !ismissing(anomes_val) && !ismissing(ajuste_val)
                                anomes = isa(anomes_val, Number) ? Int(anomes_val) : parse(Int, string(anomes_val))
                                ajuste = isa(ajuste_val, Number) ? Float64(ajuste_val) : parse(Float64, replace(string(ajuste_val), ","=>"."))

                                # O ajuste já está em formato decimal (0.04 = 4%)
                                dict_crescimento[anomes] = ajuste
                            end
                        catch
                            continue
                        end
                    end

                    println("  - Meses carregados: $(length(dict_crescimento))")
                    return dict_crescimento
                end
            end
        end

        # Formato 2: Normal (coluna 1 = AnoMes, coluna 2 = percentual)
        println("  - Tentando formato normal (colunas)")
        for i in 1:size(data_matrix, 1)
            if !ismissing(data_matrix[i, 1]) && size(data_matrix, 2) >= 2 && !ismissing(data_matrix[i, 2])
                try
                    val1 = data_matrix[i, 1]
                    val2 = data_matrix[i, 2]

                    # Pula cabeçalhos
                    if isa(val1, String) && occursin("AnoMes", string(val1))
                        continue
                    end

                    anomes = isa(val1, Number) ? Int(val1) : parse(Int, string(val1))
                    percentual = isa(val2, Number) ? Float64(val2) : parse(Float64, replace(string(val2), ","=>"."))

                    if anomes >= 190001 && anomes <= 210012
                        dict_crescimento[anomes] = percentual / 100.0
                    end
                catch
                    continue
                end
            end
        end

        println("✓ Crescimento salarial carregado")
        println("  - Total de meses: $(length(dict_crescimento))")

        if !isempty(dict_crescimento)
            println("  - Período: $(minimum(keys(dict_crescimento))) a $(maximum(keys(dict_crescimento)))")

            # Mostra primeiros ajustes
            anomes_ordenados = sort(collect(keys(dict_crescimento)))
            println("  - Primeiros ajustes:")
            for i in 1:min(5, length(anomes_ordenados))
                anomes = anomes_ordenados[i]
                ajuste = dict_crescimento[anomes]
                println("    • $anomes: $(round(ajuste*100, digits=1))%")
            end
        end

    catch e
        println("⚠ Erro ao carregar crescimento salarial: $e")
    end

    return dict_crescimento
end

# Carrega dados de crescimento salarial de carreira do arquivo Excel
# Usado apenas para geração futura - crescimento baseado no tempo de carreira
function carregar_crescimento_carreira()
    dict_crescimento_carreira = Dict{Int, Float64}()

    try
        # Usa caminho relativo
        caminho_arquivo = joinpath("..", "Tables", "CrescimentoSalarialCarreira.xlsx")

        if !isfile(caminho_arquivo)
            println("⚠ Arquivo CrescimentoSalarialCarreira.xlsx não encontrado em Tables/")
            return dict_crescimento_carreira
        end

        # Lê o arquivo Excel
        xf = XLSX.readxlsx(caminho_arquivo)

        # Verifica se existe a planilha correta
        sheet_names = XLSX.sheetnames(xf)
        sheet_name = "Projeçao_Salario" in sheet_names ? "Projeçao_Salario" : first(sheet_names)

        sheet = xf[sheet_name]

        # Lê os dados da planilha
        data_matrix = sheet[:]

        if size(data_matrix, 1) < 2 || size(data_matrix, 2) < 2
            println("⚠ Planilha CrescimentoSalarialCarreira.xlsx está vazia ou mal formatada")
            return dict_crescimento_carreira
        end

        # Formato HORIZONTAL: Linha 3 contém os ajustes, começando da coluna 2
        # Linha 1: ["Campo", "Mês 1", "Mês 2", ..., "Mês 240"]
        # Linha 2: ["AnoMes", 202508, 202509, ...]
        # Linha 3: ["Ajuste", 0.0, 0.109, ...]
        println("  - Carregando crescimento de carreira (formato horizontal)")

        # Procura a linha que contém "Ajuste" na primeira coluna
        linha_ajuste = 0
        for i in 1:size(data_matrix, 1)
            if !ismissing(data_matrix[i, 1])
                val = string(data_matrix[i, 1])
                if occursin("Ajuste", val) || occursin("ajuste", val)
                    linha_ajuste = i
                    break
                end
            end
        end

        if linha_ajuste == 0
            println("⚠ Linha 'Ajuste' não encontrada na planilha")
            return dict_crescimento_carreira
        end

        # Lê os ajustes da linha encontrada (começando da coluna 2)
        # Cada coluna representa um mês de carreira (1, 2, 3, ..., 240)
        # IMPORTANTE: Usa posição da coluna, NÃO o valor de AnoMes!
        for col in 2:size(data_matrix, 2)
            if !ismissing(data_matrix[linha_ajuste, col])
                try
                    mes_carreira = col - 1  # Coluna 2 = Mês 1, Coluna 3 = Mês 2, etc.

                    # Lê o valor de ajuste
                    val = data_matrix[linha_ajuste, col]

                    # Se é uma string com %, remove o % e converte
                    if isa(val, String)
                        val_str = replace(val, "%"=>"", ","=>".")
                        ajuste = parse(Float64, val_str) / 100.0  # Converte porcentagem para decimal
                    elseif isa(val, Number)
                        # Se já é número, verifica se está em formato decimal ou percentual
                        # Assume que valores > 1 estão em formato percentual (ex: 3.25 = 3.25%)
                        # e valores <= 1 estão em formato decimal (ex: 0.0325 = 3.25%)
                        if abs(Float64(val)) > 1.0
                            ajuste = Float64(val) / 100.0
                        else
                            ajuste = Float64(val)
                        end
                    else
                        continue
                    end

                    # Valida que mês de carreira está no intervalo esperado (1 a 240)
                    if mes_carreira >= 1 && mes_carreira <= 240
                        dict_crescimento_carreira[mes_carreira] = ajuste
                    end
                catch e
                    # Debug: mostra erros de conversão
                    println("⚠ Erro ao processar coluna $col: $e")
                    continue
                end
            end
        end

        println("✓ Crescimento de carreira carregado")
        println("  - Total de meses: $(length(dict_crescimento_carreira))")

        if !isempty(dict_crescimento_carreira)
            meses_ordenados = sort(collect(keys(dict_crescimento_carreira)))
            println("  - Período: Mês $(minimum(meses_ordenados)) a Mês $(maximum(meses_ordenados)) de carreira")

            # Mostra primeiros ajustes - AMPLIADO PARA DEBUG
            println("  - Primeiros ajustes:")
            for i in 1:min(30, length(meses_ordenados))
                mes = meses_ordenados[i]
                ajuste = dict_crescimento_carreira[mes]
                println("    • Mês $mes: $(round(ajuste*100, digits=4))%")
            end
        else
            println("⚠️  AVISO: dict_crescimento_carreira está VAZIO!")
        end

    catch e
        println("⚠ Erro ao carregar crescimento de carreira: $e")
    end

    return dict_crescimento_carreira
end

# Carrega dados de crescimento de benefícios regulares (para aposentados/pensionistas sem paridade)
# Usado para beneficiários com ReajPosEmpr != "Paridade"
function carregar_crescimento_beneficio()
    dict_crescimento_beneficio = Dict{Int, Float64}()

    try
        # Usa caminho relativo
        caminho_arquivo = joinpath("..", "Tables", "CrescimentoBeneficioRegular.xlsx")

        if !isfile(caminho_arquivo)
            println("⚠ Arquivo CrescimentoBeneficioRegular.xlsx não encontrado em Tables/")
            return dict_crescimento_beneficio
        end

        # Lê o arquivo Excel
        xf = XLSX.readxlsx(caminho_arquivo)

        # Verifica se existe a planilha correta
        sheet_names = XLSX.sheetnames(xf)
        sheet_name = "Projeçao_Salario" in sheet_names ? "Projeçao_Salario" :
                     "Projecao_Salario" in sheet_names ? "Projecao_Salario" :
                     first(sheet_names)

        sheet = xf[sheet_name]

        # Lê os dados da planilha
        data_matrix = sheet[:]

        if size(data_matrix, 1) < 2 || size(data_matrix, 2) < 2
            println("⚠ Planilha CrescimentoBeneficioRegular.xlsx está vazia ou mal formatada")
            return dict_crescimento_beneficio
        end

        # Detecta o formato dos dados
        # Formato 1: Transposto (linha 2 = AnoMes, linha 3 = Ajuste)
        if size(data_matrix, 1) >= 3 && size(data_matrix, 2) >= 2
            # Verifica se a primeira coluna contém "AnoMes" e "Ajuste"
            col1_val1 = data_matrix[2, 1]
            col1_val2 = data_matrix[3, 1]

            if !ismissing(col1_val1) && !ismissing(col1_val2)
                if (isa(col1_val1, String) && occursin("AnoMes", string(col1_val1))) ||
                   (isa(col1_val2, String) && occursin("Ajuste", string(col1_val2)))
                    # Formato transposto detectado
                    println("  - Formato transposto detectado")

                    # Processa as colunas (cada coluna é um mês)
                    for j in 2:size(data_matrix, 2)
                        try
                            anomes_val = data_matrix[2, j]  # Linha 2 = AnoMes
                            ajuste_val = data_matrix[3, j]  # Linha 3 = Ajuste

                            if !ismissing(anomes_val) && !ismissing(ajuste_val)
                                anomes = isa(anomes_val, Number) ? Int(anomes_val) : parse(Int, string(anomes_val))
                                ajuste = isa(ajuste_val, Number) ? Float64(ajuste_val) : parse(Float64, replace(string(ajuste_val), ","=>"."))

                                # O ajuste já está em formato decimal (0.04 = 4%)
                                dict_crescimento_beneficio[anomes] = ajuste
                            end
                        catch
                            continue
                        end
                    end

                    println("  - Meses carregados: $(length(dict_crescimento_beneficio))")
                    return dict_crescimento_beneficio
                end
            end
        end

        # Formato 2: Normal (coluna 1 = AnoMes, coluna 2 = percentual)
        println("  - Tentando formato normal (colunas)")
        for i in 1:size(data_matrix, 1)
            if !ismissing(data_matrix[i, 1]) && size(data_matrix, 2) >= 2 && !ismissing(data_matrix[i, 2])
                try
                    val1 = data_matrix[i, 1]
                    val2 = data_matrix[i, 2]

                    # Pula cabeçalhos
                    if isa(val1, String) && occursin("AnoMes", string(val1))
                        continue
                    end

                    anomes = isa(val1, Number) ? Int(val1) : parse(Int, string(val1))
                    percentual = isa(val2, Number) ? Float64(val2) : parse(Float64, replace(string(val2), ","=>"."))

                    if anomes >= 190001 && anomes <= 210012
                        dict_crescimento_beneficio[anomes] = percentual / 100.0
                    end
                catch
                    continue
                end
            end
        end

        println("✓ Crescimento de benefício regular carregado")
        println("  - Total de meses: $(length(dict_crescimento_beneficio))")

        if !isempty(dict_crescimento_beneficio)
            println("  - Período: $(minimum(keys(dict_crescimento_beneficio))) a $(maximum(keys(dict_crescimento_beneficio)))")

            # Mostra primeiros ajustes
            anomes_ordenados = sort(collect(keys(dict_crescimento_beneficio)))
            println("  - Primeiros ajustes:")
            for i in 1:min(5, length(anomes_ordenados))
                anomes = anomes_ordenados[i]
                ajuste = dict_crescimento_beneficio[anomes]
                println("    • $anomes: $(round(ajuste*100, digits=1))%")
            end
        end

    catch e
        println("⚠ Erro ao carregar crescimento de benefício: $e")
    end

    return dict_crescimento_beneficio
end

# =============================================
# 10. PROCESSAMENTO EM LOTE
# =============================================

# Processamento em lote para múltiplos segurados
function processar_lote_segurados(df_lote, dict_custo, tabela_prob_mensal, AnoMes1, T, tem_vinculo=false, dict_crescimento=Dict{Int,Float64}())
    n_segurados = nrow(df_lote)

    # Pré-aloca arrays para todos os resultados
    resultados = zeros(Float64, T, n_segurados, 11)  # 11 campos por registro (adicionado contribuicao_mensal)

    # Arrays para armazenar informações fixas
    matriculas = df_lote.Matricula
    datas_nasc = df_lote.DtNascimento
    sexos = df_lote.Sexo
    salarios = df_lote.Salario
    salarios_bpo = df_lote.SalarioBPO
    datas_apos = df_lote.DataApos
    tipos_td = df_lote.TipoTD
    vinculos = tem_vinculo ? df_lote.VinculoDependente : fill("Npr", n_segurados)
    planos = hasproperty(df_lote, :Plano) ? df_lote.Plano : fill("NACIONAL", n_segurados)

    # Processa cada segurado
    Threads.@threads for i in 1:n_segurados
        processar_segurado_otimizado!(
            view(resultados, :, i, :),
            matriculas[i], datas_nasc[i], sexos[i],
            salarios[i], salarios_bpo[i], datas_apos[i], tipos_td[i], vinculos[i],
            dict_custo, tabela_prob_mensal, AnoMes1, T
        )
    end

    return resultados
end

# =============================================
# FUNÇÃO DE REPOSIÇÃO DINÂMICA DE FAMÍLIAS
# =============================================
# Sistema que monitora déficit mês a mês e ativa famílias conforme necessário

"""
    processar_reposicao_dinamica(df_futuros, resumo_titulares_base, meta_mensal, dict_crescimento, dict_custo, T)

Processa reposição dinâmica de famílias mês a mês para manter número de titulares ativos próximo à meta.

# Argumentos
- `df_futuros`: DataFrame com beneficiários futuros disponíveis
- `resumo_titulares_base`: DataFrame com resumo mensal dos titulares ativos da base principal
- `meta_mensal`: Meta de titulares ativos a manter
- `dict_crescimento`: Dicionário de crescimento salarial
- `dict_custo`: Dicionário de custos assistenciais
- `T`: Número de meses de projeção (padrão: 240)

# Retorna
- `resultados_futuros`: Array com projeções de todos os beneficiários futuros
- `familias_ativadas`: Dict com matrícula => mês de entrada
- `resumo_reposicao`: DataFrame com estatísticas da reposição
"""
function processar_reposicao_dinamica(
    df_futuros::DataFrame,
    resumo_titulares_base::DataFrame,
    meta_mensal::Int,
    dict_crescimento::Dict,
    dict_custo::Dict,
    T::Int = 240;
    AnoMes1::Int = 202508,
    verbose::Bool = true
)
    if verbose
        println("\n" * "="^70)
        println("PROCESSAMENTO DE REPOSIÇÃO DINÂMICA DE FAMÍLIAS")
        println("="^70)
    end

    # 1. EXTRAIR TOTAIS DE TITULARES ATIVOS DA BASE PRINCIPAL
    titulares_base_mes = Float64[]

    # O resumo_titulares_base tem formato de linhas (cada linha = um mês)
    # com colunas: AnoMes, total_segurados, custo_total, etc.
    if nrow(resumo_titulares_base) >= T
        # Extrair da coluna total_segurados
        for mes in 1:T
            if mes <= nrow(resumo_titulares_base)
                valor = resumo_titulares_base[mes, :total_segurados]
                push!(titulares_base_mes, Float64(valor))
            else
                push!(titulares_base_mes, 0.0)
            end
        end
    else
        # Se não tem dados suficientes, preencher com zeros
        for mes in 1:T
            if mes <= nrow(resumo_titulares_base)
                valor = resumo_titulares_base[mes, :total_segurados]
                push!(titulares_base_mes, Float64(valor))
            else
                push!(titulares_base_mes, 0.0)
            end
        end
    end

    # Debug: mostrar primeiros valores extraídos
    if verbose && length(titulares_base_mes) >= 3
        println("\n📊 Titulares ativos da base principal:")
        println("   Primeiros 5 meses: $(titulares_base_mes[1:min(5, length(titulares_base_mes))])")
    end

    # 2. IDENTIFICAR FAMÍLIAS DISPONÍVEIS
    matriculas_unicas = unique(df_futuros.Matricula)
    n_familias_disponiveis = length(matriculas_unicas)

    if verbose
        println("\n📊 CONFIGURAÇÃO INICIAL:")
        println("  • Famílias disponíveis: $n_familias_disponiveis")
        println("  • Meta mensal: $meta_mensal titulares ativos")
        println("  • Período: $T meses")
    end

    # 3. ESTRUTURAS PARA CONTROLE
    familias_ativadas = Dict()  # matricula => mês de entrada (genérico para aceitar Int ou String)
    resultados_futuros = []  # array para armazenar todas as projeções

    # Contadores de titulares ativos (base + futuros já ativados)
    titulares_total_mes = copy(titulares_base_mes)

    # 4. ANÁLISE MÊS A MÊS - DETECTAR DÉFICIT
    if verbose
        println("\n📈 ANÁLISE DE DÉFICIT MÊS A MÊS:")
        println(repeat("-", 50))
    end

    deficit_por_mes = Int[]
    for mes in 1:T
        deficit = max(0, meta_mensal - Int(floor(titulares_total_mes[mes])))
        push!(deficit_por_mes, deficit)
    end

    # Mostrar preview dos primeiros meses
    if verbose
        println("\nPrimeiros 12 meses:")
        for mes in 1:min(12, T)
            total = Int(floor(titulares_total_mes[mes]))
            deficit = deficit_por_mes[mes]
            anomes = evoluir_anomes(AnoMes1, mes - 1)
            status = deficit > 0 ? "❌ Déficit: $deficit" : "✓ OK"
            println("  Mês $mes ($anomes): Total=$total, Meta=$meta_mensal → $status")
        end
    end

    # 5. SELEÇÃO E ATIVAÇÃO DINÂMICA DE FAMÍLIAS
    if verbose
        println("\n🎯 SELEÇÃO DE FAMÍLIAS PARA REPOSIÇÃO:")
        println(repeat("-", 50))
    end

    # Rastrear famílias já usadas e titulares futuros ativos
    titulares_futuros_mes = zeros(T)
    familias_ativadas_por_mes = zeros(Int, T)

    # Criar uma lista de famílias que têm titular ativo
    familias_com_titular_ativo = []  # Array genérico para aceitar qualquer tipo
    for matricula in matriculas_unicas
        familia_indices = findall(x -> x == matricula, df_futuros.Matricula)
        df_familia = df_futuros[familia_indices, :]

        # Verificar se tem titular ativo
        tem_titular = any(row -> row.TipoTD == "T" &&
                                 get(row, :SituacaoTitular, "Ativo") == "Ativo",
                         eachrow(df_familia))
        if tem_titular
            push!(familias_com_titular_ativo, matricula)
        end
    end

    n_familias_com_titular = length(familias_com_titular_ativo)

    if verbose
        println("  • Famílias com titular ativo disponíveis: $n_familias_com_titular")
    end

    # NOVA ABORDAGEM: Processar famílias iterativamente com reajuste dinâmico
    # As famílias serão projetadas apenas quando ativadas, com mes_entrada correto
    projecoes_familias = Dict()  # id_unico => projeção completa

    # Processar mês a mês com ajuste dinâmico
    titulares_futuros_real_mes = zeros(T)  # Rastreamento real considerando saídas

    # Sistema simplificado: permitir seleção aleatória infinita das famílias disponíveis
    Random.seed!(42)  # Seed para reprodutibilidade
    familias_ja_usadas = Set{Any}()  # Rastrear quais famílias já foram usadas

    for mes in 1:T
        # Calcular titulares futuros ativos REAIS neste mês
        titulares_futuros_real = 0.0

        # Verificar famílias ativas
        for (matricula, mes_ativacao) in familias_ativadas
            if mes >= mes_ativacao && haskey(projecoes_familias, matricula)
                projecao = projecoes_familias[matricula]

                # Filtrar apenas titulares (tipo_td == "T") deste mês
                # Como projecao tem múltiplas linhas (todos os membros da família),
                # precisamos filtrar apenas os titulares
                linhas_mes = filter(row -> row.AnoMes == evoluir_anomes(AnoMes1, mes - 1) &&
                                            row.tipo_td == "T" &&
                                            row.qtd_segurados > 0 &&
                                            row.status_ativo == 1,
                                     projecao)

                # Somar a quantidade de titulares ativos
                if nrow(linhas_mes) > 0
                    titulares_futuros_real += sum(linhas_mes.qtd_segurados)
                end
            end
        end
        titulares_futuros_real_mes[mes] = titulares_futuros_real

        # Calcular déficit real
        total_atual = titulares_base_mes[mes] + titulares_futuros_real
        deficit_atual = max(0, meta_mensal - round(total_atual))  # Usar round em vez de floor para melhor precisão

        if deficit_atual > 0
            # Ativar famílias para cobrir déficit
            familias_ativadas_este_mes = 0
            tentativas_sem_sucesso = 0
            max_tentativas = deficit_atual * 50  # Máximo de tentativas

            while deficit_atual > 0 && tentativas_sem_sucesso < max_tentativas
                # Selecionar aleatoriamente uma família das disponíveis
                # Permitir repetição - sempre há famílias disponíveis
                matricula_ativar = rand(familias_com_titular_ativo)

                # Gerar um ID único para esta instância da família
                # (para permitir múltiplas instâncias da mesma família)
                id_unico = "$(matricula_ativar)_mes$(mes)_inst$(familias_ativadas_este_mes + 1)"

                # Se esta instância específica já não foi usada
                if !(id_unico in familias_ja_usadas)
                    push!(familias_ja_usadas, id_unico)
                    tentativas_sem_sucesso = 0  # Reset contador ao encontrar nova família

                    # Processar a família selecionada (se ainda não foi processada neste mês)
                    if !haskey(projecoes_familias, id_unico)
                        familia_indices = findall(x -> x == matricula_ativar, df_futuros.Matricula)
                        df_familia = df_futuros[familia_indices, :]

                        resultado = DataFrame()
                        for row in eachrow(df_familia)
                            # Usar ProjecaodeMassaFutura com mes_entrada para que a família entre no mês correto
                            projecao = ProjecaodeMassaFutura(
                                row.Matricula,
                                row.DtNascimento,
                                row.Sexo,
                                Float64(row.Salario),
                                Float64(get(row, :SalarioBPO, row.Salario)),
                                row.DataApos,
                                row.TipoTD,
                                row.VinculoDependente,
                                row.Vinculo,
                                get(row, :SituacaoTitular, "Ativo"),
                                dict_crescimento,
                                get(row, :TemVinculo, "Não"),
                                mes - 1,  # mes_entrada (0-based: mes=1 -> entrada no mês 0)
                                missing,  # dt_adesao
                                get(row, :Plano, "NACIONAL")
                            )
                            resultado = vcat(resultado, projecao)
                        end
                        projecoes_familias[id_unico] = resultado
                    end

                    # Marcar família como ativada neste mês
                    familias_ativadas[id_unico] = mes
                    familias_ativadas_este_mes += 1

                    # Recalcular déficit considerando a nova família
                    if haskey(projecoes_familias, id_unico)
                        projecao = projecoes_familias[id_unico]
                        # Verificar se o titular está ativo e presente no mês de ativação
                        # Filtrar apenas titulares (tipo_td == "T") deste mês
                        linhas_titular = filter(row -> row.AnoMes == evoluir_anomes(AnoMes1, mes - 1) &&
                                                       row.tipo_td == "T" &&
                                                       row.qtd_segurados > 0 &&
                                                       row.status_ativo == 1,
                                               projecao)

                        if nrow(linhas_titular) > 0
                            deficit_atual -= 1
                        else
                            # Família ativada mas titular não está presente neste mês
                            # (pode ter saído na simulação estocástica)
                            tentativas_sem_sucesso += 1
                        end
                    end
                else
                    # ID já foi usado - tentar outro
                    tentativas_sem_sucesso += 1
                end
            end

            # Aviso se não conseguiu cobrir todo o déficit
            if deficit_atual > 0 && verbose
                println("    ⚠️  Mês $mes: Não foi possível cobrir déficit de $deficit_atual após $max_tentativas tentativas")
            end

            # Recalcular total de futuros APÓS ativar novas famílias
            if familias_ativadas_este_mes > 0
                titulares_futuros_real = 0.0
                for (matricula, mes_ativacao) in familias_ativadas
                    if mes >= mes_ativacao && haskey(projecoes_familias, matricula)
                        projecao = projecoes_familias[matricula]
                        linhas_mes = filter(row -> row.AnoMes == evoluir_anomes(AnoMes1, mes - 1) &&
                                                    row.tipo_td == "T" &&
                                                    row.qtd_segurados > 0 &&
                                                    row.status_ativo == 1,
                                             projecao)
                        if nrow(linhas_mes) > 0
                            titulares_futuros_real += sum(linhas_mes.qtd_segurados)
                        end
                    end
                end
                titulares_futuros_real_mes[mes] = titulares_futuros_real
            end

            familias_ativadas_por_mes[mes] = familias_ativadas_este_mes

            if verbose && (familias_ativadas_este_mes > 0 || mes in [25, 26, 27, 28, 29, 30, 33, 34, 35, 36, 37, 38, 39, 40, 41])
                anomes = evoluir_anomes(AnoMes1, mes - 1)
                # Recalcular total após ativações usando mesma lógica de filter
                titulares_futuros_real_novo = 0.0
                for (matricula, mes_ativacao) in familias_ativadas
                    if mes >= mes_ativacao && haskey(projecoes_familias, matricula)
                        projecao = projecoes_familias[matricula]
                        # Usar filter() para pegar apenas titulares ativos deste mês
                        linhas_mes = filter(row -> row.AnoMes == evoluir_anomes(AnoMes1, mes - 1) &&
                                                    row.tipo_td == "T" &&
                                                    row.qtd_segurados > 0 &&
                                                    row.status_ativo == 1,
                                             projecao)
                        if nrow(linhas_mes) > 0
                            titulares_futuros_real_novo += sum(linhas_mes.qtd_segurados)
                        end
                    end
                end

                total_novo = titulares_base_mes[mes] + titulares_futuros_real_novo

                if familias_ativadas_este_mes > 0
                    println("  Mês $mes ($anomes): ✓ REPOSIÇÃO")
                    println("    - Déficit inicial: $deficit_atual")
                    println("    - Famílias ativadas: $familias_ativadas_este_mes")
                    println("    - Total após reposição: $(Int(floor(total_novo))) / Meta: $meta_mensal")
                elseif deficit_atual > 0
                    println("  Mês $mes ($anomes): ⚠ DÉFICIT NÃO CORRIGIDO")
                    println("    - Base: $(Int(floor(titulares_base_mes[mes])))")
                    println("    - Futuros: $(Int(floor(titulares_futuros_real)))")
                    println("    - Total: $(Int(floor(total_atual))) / Meta: $meta_mensal")
                    println("    - Déficit: $deficit_atual")
                    println("    - Famílias disponíveis: $n_familias_com_titular")
                end
            end
        else
            # Déficit mas sem condições de ativar famílias
            if deficit_atual > 0 && verbose && mes in [33, 34, 35, 36, 37, 38, 39, 40, 41]
                anomes = evoluir_anomes(AnoMes1, mes - 1)
                println("  Mês $mes ($anomes): ❌ DÉFICIT SEM REPOSIÇÃO")
                println("    - Base: $(titulares_base_mes[mes])")
                println("    - Futuros ativos: $(titulares_futuros_real)")
                println("    - Total: $(total_atual) / Meta: $meta_mensal")
                println("    - Déficit: $deficit_atual")
                println("    - Total de famílias disponíveis: $n_familias_com_titular")
            end
        end
    end

    # Atualizar array de titulares futuros com valores reais
    titulares_futuros_mes = titulares_futuros_real_mes

    if verbose
        println("\n📊 RESUMO DA SELEÇÃO:")
        println("  • Total de famílias ativadas: $(length(familias_ativadas))")
        println("  • Meses com ativação: $(sum(familias_ativadas_por_mes .> 0))")

        # Mostrar primeiros meses com reposição
        println("\n  Primeiros 10 meses após reposição:")
        println("  Mês | Base | Futuros | Total | Meta | Status")
        println("  ----|------|---------|-------|------|--------")
        for mes in 1:min(10, T)
            base = Int(floor(titulares_base_mes[mes]))
            fut = Int(floor(titulares_futuros_mes[mes]))
            total = base + fut
            status = total >= meta_mensal ? "✓" : "✗"
            println("   $(lpad(mes, 2)) | $(lpad(base, 4)) | $(lpad(fut, 7)) | $(lpad(total, 5)) | $(lpad(meta_mensal, 4)) | $status")
        end
    end

    # Criar DataFrame de resumo atualizado com déficit recalculado
    deficit_real_por_mes = Int[]
    for mes in 1:T
        total = titulares_base_mes[mes] + titulares_futuros_mes[mes]
        deficit_real = max(0, meta_mensal - Int(floor(total)))
        push!(deficit_real_por_mes, deficit_real)
    end

    resumo_reposicao = DataFrame(
        mes = 1:T,
        titulares_base = titulares_base_mes,
        titulares_futuros = titulares_futuros_mes,
        titulares_total = titulares_base_mes .+ titulares_futuros_mes,
        meta = fill(meta_mensal, T),
        deficit_residual = deficit_real_por_mes,
        familias_ativadas_mes = familias_ativadas_por_mes
    )

    # 6. PROCESSAR PROJEÇÕES DAS FAMÍLIAS SELECIONADAS (PARTE 1 - BÁSICO)
    if verbose
        println("\n📋 PROCESSANDO PROJEÇÕES DAS FAMÍLIAS SELECIONADAS:")
        println(repeat("-", 50))
    end

    # Processar apenas se há famílias ativadas
    if length(familias_ativadas) > 0
        if verbose
            println("  • Famílias a processar: $(length(familias_ativadas))")
        end

        contador_processadas = 0

        for (id_unico, mes_entrada) in familias_ativadas
            # Extrair a matrícula original do ID único
            # Formato do ID: "matricula_mesX_instY"
            matricula = split(id_unico, "_")[1]

            if verbose && contador_processadas < 3  # Mostrar detalhes das primeiras 3 famílias
                anomes_entrada = evoluir_anomes(AnoMes1, mes_entrada - 1)
                println("\n  Família $(contador_processadas + 1): ID $id_unico")
                println("    - Matrícula original: $matricula")
                println("    - Entrada: Mês $mes_entrada ($anomes_entrada)")
            end

            # Usar as projeções já criadas em projecoes_familias
            if haskey(projecoes_familias, id_unico)
                # Pegar todas as projeções desta família (todos os membros já foram projetados juntos)
                resultado_familia = projecoes_familias[id_unico]

                # Adicionar informação do mês de entrada se não existir
                if !(:mes_entrada in names(resultado_familia))
                    resultado_familia[!, :mes_entrada] .= mes_entrada
                end

                # Adicionar ao array de resultados
                push!(resultados_futuros, resultado_familia)
            else
                if verbose
                    println("    ⚠️ Projeção não encontrada para $id_unico")
                end
            end

            contador_processadas += 1
        end

        if verbose
            total_beneficiarios = length(resultados_futuros)
            println("\n  ✓ Processamento concluído:")
            println("    • Famílias processadas: $contador_processadas")
            println("    • Total de beneficiários: $total_beneficiarios")
        end
    else
        if verbose
            println("  • Nenhuma família foi ativada (meta já atingida)")
        end
    end

    if verbose
        println("\n✅ Análise de déficit e processamento concluídos")
        println("  • Meses com déficit: $(sum(deficit_por_mes .> 0))")
        println("  • Déficit total acumulado: $(sum(deficit_por_mes)) titulares-mês")
        println("  • Projeções geradas: $(length(resultados_futuros))")
    end

    # Retornar tupla (resultados, famílias ativadas, resumo)
    return resultados_futuros, familias_ativadas, resumo_reposicao
end

# =============================================
# PARTE 3: CONSOLIDAÇÃO DE RESULTADOS FUTUROS
# =============================================

function consolidar_resultados_futuros_horizontal(resultados_futuros::Vector, df_futuros::DataFrame,
                                                  resumo_base::DataFrame, meta_mensal::Int, T::Int)
    """
    Consolida resultados das famílias futuras em formato horizontal para Excel.
    Formato idêntico ao da planilha Projecao_Base_Simplificada.

    IMPORTANTE: O parâmetro resumo_base deve conter APENAS os titulares ativos da base principal
    (use resumo_1a, que já filtra por status_ativo == 1), NÃO o resumo geral com todos os beneficiários.
    """

    # Se não há resultados, retornar DataFrame vazio
    if isempty(resultados_futuros)
        return DataFrame()
    end

    # 1. CRIAR CABEÇALHO COM TOTAIS E METAS
    header_rows = []

    # Linha 1: Total de titulares ativos da base principal (8 colunas vazias antes do texto)
    row1 = Any["", "", "", "", "", "", "", "", "TOTAL TITULARES ATIVOS (BASE PRINCIPAL):"]
    for mes in 1:T
        if mes <= nrow(resumo_base)
            # CORREÇÃO: Priorizar campos específicos de titulares ativos
            # 1º: total_tit_ativos (específico para titulares ativos)
            # 2º: total_segurados (assume que resumo_base já foi filtrado para titulares ativos)
            if hasproperty(resumo_base, :total_tit_ativos)
                valor = resumo_base[mes, :total_tit_ativos]
            elseif hasproperty(resumo_base, :total_segurados)
                # AVISO: Se usando total_segurados, certifique-se que resumo_base contém APENAS titulares ativos
                valor = resumo_base[mes, :total_segurados]
            else
                @warn "resumo_base não contém campo total_tit_ativos nem total_segurados. Usando 0.0"
                valor = 0.0
            end
            push!(row1, valor)
        else
            push!(row1, 0.0)
        end
    end
    push!(header_rows, row1)

    # Linha 2: Calcular total de titulares futuros ativos por mês
    row2 = Any["", "", "", "", "", "", "", "", "TITULARES FUTUROS ATIVOS:"]
    titulares_futuros_mes = zeros(T)

    # Contar titulares futuros ativos em cada mês
    for resultado in resultados_futuros
        # Cada resultado contém todos os membros da família (titular + dependentes)
        # Filtrar apenas titulares ativos
        titulares_resultado = filter(row -> row.tipo_td == "T" && row.situacao_titular == "Ativo", resultado)

        if nrow(titulares_resultado) > 0
            for mes in 1:T
                # Filtrar linhas do mês atual que estão ativas
                linhas_mes = filter(row -> row.AnoMes == evoluir_anomes(AnoMes1, mes - 1) &&
                                           row.qtd_segurados > 0 &&
                                           row.status_ativo == 1,
                                    titulares_resultado)

                if nrow(linhas_mes) > 0
                    titulares_futuros_mes[mes] += sum(linhas_mes.qtd_segurados)
                end
            end
        end
    end

    for mes in 1:T
        push!(row2, titulares_futuros_mes[mes])
    end
    push!(header_rows, row2)

    # Linha 3: Total geral (base + futuros)
    row3 = Any["", "", "", "", "", "", "", "", "TOTAL GERAL (BASE + FUTUROS):"]
    for mes in 1:T
        total_base = mes <= nrow(resumo_base) ? resumo_base[mes, :total_segurados] : 0.0
        total_geral = total_base + titulares_futuros_mes[mes]
        push!(row3, total_geral)
    end
    push!(header_rows, row3)

    # Linha 4: Meta de reposição mensal
    row4 = Any["", "", "", "", "", "", "", "", "META DE REPOSIÇÃO MENSAL:"]
    for mes in 1:T
        push!(row4, float(meta_mensal))
    end
    push!(header_rows, row4)

    # Linha 5: Déficit/Superávit
    row5 = Any["", "", "", "", "", "", "", "", "DÉFICIT (-) / SUPERÁVIT (+):"]
    for mes in 1:T
        total_base = mes <= nrow(resumo_base) ? resumo_base[mes, :total_segurados] : 0.0
        total_geral = total_base + titulares_futuros_mes[mes]
        diferenca = total_geral - float(meta_mensal)
        push!(row5, diferenca)
    end
    push!(header_rows, row5)

    # Linha 6: Vazia para separação
    row6 = Any["", "", "", "", "", "", "", "", ""]
    for mes in 1:T
        push!(row6, "")
    end
    push!(header_rows, row6)

    # Linha 7: Cabeçalhos das colunas
    row7 = Any["Matricula", "Parentesco", "Tipo", "Vinculo", "Sexo", "TemVinculo", "Campo"]
    for mes in 1:T
        push!(row7, "Mês $mes")
    end
    push!(header_rows, row7)

    # 2. PROCESSAR BENEFICIÁRIOS FUTUROS NO FORMATO CORRETO
    beneficiarios_rows = []

    # Campos que serão exportados (na ordem exata)
    campos_export = [
        "idade",
        "status_ativo",
        "qtd_segurados",
        "salario_base",
        "salario_ajustado",
        "custo_mensal",
        "contribuicao_mensal",
        "vinculo_dependente_tipo",
        "SEPARADOR"
    ]

    # ORDENAR resultados_futuros por mês de entrada
    # Assim as famílias que entram primeiro aparecem no topo da planilha
    if !isempty(resultados_futuros) && :mes_entrada in propertynames(resultados_futuros[1])
        # Extrair mês de entrada de cada resultado
        resultados_com_entrada = [(r[1, :mes_entrada], i, r) for (i, r) in enumerate(resultados_futuros)]

        # Ordenar por mês de entrada
        sort!(resultados_com_entrada, by=x->x[1])

        # Recriar array de resultados ordenados
        resultados_futuros_ordenados = [x[3] for x in resultados_com_entrada]
    else
        # Se não tiver mes_entrada, manter ordem original
        resultados_futuros_ordenados = resultados_futuros
    end

    # Mapear resultados para seus beneficiários correspondentes
    # Assumindo que resultados estão na mesma ordem que df_futuros processados
    df_futuros_processados = DataFrame()
    matriculas_processadas = []

    for resultado in resultados_futuros_ordenados
        matricula = resultado[1, :matricula]
        if !(matricula in matriculas_processadas)
            push!(matriculas_processadas, matricula)
            # Adicionar todos os membros desta família
            indices_familia = findall(x -> x == matricula, df_futuros.Matricula)
            append!(df_futuros_processados, df_futuros[indices_familia, :])
        end
    end

    # Processar cada resultado individualmente
    for (i, resultado) in enumerate(resultados_futuros_ordenados)
        matricula = resultado[1, :matricula]

        # Buscar o beneficiário correspondente no df_futuros_processados
        if i <= nrow(df_futuros_processados)
            df_membro = df_futuros_processados[i, :]
        else
            # Se não encontrar correspondência, tentar buscar pelo matricula
            idx_futuros = findfirst(x -> x == matricula, df_futuros.Matricula)
            if isnothing(idx_futuros)
                continue  # Pular se não encontrar
            end
            df_membro = df_futuros[idx_futuros, :]
        end

        # Determinar parentesco baseado no TipoTD e Vinculo
        if df_membro.TipoTD == "T"
            parentesco = "Titular"
        else
            # Usar o campo Vinculo para determinar o parentesco dos dependentes
            vinculo_str = get(df_membro, :Vinculo, "")
            if vinculo_str == "Cônjuge" || vinculo_str == "Conjuge"
                parentesco = "Cônjuge"
            elseif occursin("Filho", vinculo_str) || occursin("filho", vinculo_str)
                parentesco = "Filho(a)"
            elseif vinculo_str == "Pais" || vinculo_str == "Pai" || vinculo_str == "Mãe"
                parentesco = "Pais"
            else
                parentesco = vinculo_str != "" ? vinculo_str : "Outros"
            end
        end

        tipo = df_membro.TipoTD
        vinculo = get(df_membro, :Vinculo, parentesco)
        sexo = df_membro.Sexo
        tem_vinculo = hasproperty(df_membro, :TemVinculo) ? df_membro.TemVinculo : "Não"

        # Criar uma linha para cada campo
        for campo in campos_export
            row = Any[string(matricula), parentesco, tipo, vinculo, sexo, tem_vinculo, campo]

            # Adicionar valores para cada mês
            for mes in 1:T
                if campo == "SEPARADOR"
                    push!(row, SEPARADOR_LINHA)
                elseif campo == "vinculo_dependente_tipo"
                    # Determinar valor baseado no VinculoDependente
                    vdep = get(df_membro, :VinculoDependente, "")
                    if vdep == "Pre"
                        push!(row, 2)
                    elseif vdep == "Npr"
                        push!(row, 3)
                    else
                        push!(row, 1)  # Titular ou sem especificação
                    end
                else
                    # Buscar o valor do campo no resultado
                    campo_sym = Symbol(campo)
                    if mes <= nrow(resultado) && campo_sym in propertynames(resultado)
                        valor = resultado[mes, campo_sym]

                        # Manter todos os valores como estão - a lógica de entrada
                        # já foi tratada em processar_reposicao_dinamica
                        # Os salários devem aparecer sempre para mostrar a evolução

                        push!(row, valor)
                    else
                        push!(row, 0.0)
                    end
                end
            end

            push!(beneficiarios_rows, row)
        end
    end

    # 3. COMBINAR CABEÇALHO E DADOS
    all_rows = vcat(header_rows, beneficiarios_rows)

    # 4. CRIAR DATAFRAME COM NOMES DE COLUNAS CORRETOS
    col_names = ["Matricula", "Parentesco", "Tipo", "Vinculo", "Sexo", "Campo"]

    # Adicionar colunas de meses
    for mes in 1:T
        push!(col_names, "Mês $mes")
    end

    # Criar DataFrame vazio
    df_resultado = DataFrame()

    # Adicionar cada coluna
    for (col_idx, col_name) in enumerate(col_names)
        valores = []
        for row in all_rows
            if col_idx <= length(row)
                push!(valores, row[col_idx])
            else
                push!(valores, missing)
            end
        end
        df_resultado[!, Symbol(col_name)] = valores
    end

    return df_resultado
end

# =============================================
# FUNÇÕES PARA RESULTADOS INDIVIDUAIS HORIZONTAIS
# =============================================

# Função auxiliar para determinar parentesco
function obter_parentesco(ordem)
    ordem_num = tryparse(Int, string(ordem))
    if isnothing(ordem_num)
        return "Outros"
    elseif ordem_num == 0
        return "Titular"
    elseif ordem_num == 1
        return "Cônjuge"
    elseif ordem_num >= 2
        return "Filho(a) $ordem_num"
    else
        return "Outros"
    end
end

# Cria resultado horizontal para um beneficiário
function criar_resultado_horizontal(df_beneficiario::DataFrame, matricula, parentesco::AbstractString, tipo::AbstractString, vinculo::AbstractString, sexo::AbstractString, tem_vinculo::AbstractString="Não", plano::AbstractString="NACIONAL")
    # Campos a exportar (removido AnoMes pois será mostrado apenas uma vez no topo)
    campos = ["idade", "status_ativo", "qtd_segurados",
              "salario_base", "salario_ajustado", "custo_mensal", "contribuicao_mensal",
              "vinculo_dependente_tipo"]  # Adicionado novo campo

    n_meses = nrow(df_beneficiario)

    # Pré-aloca matriz para os resultados
    n_linhas = length(campos) + 1  # +1 para SEPARADOR
    n_colunas = 8 + n_meses  # 8 colunas fixas (Matrícula, Parentesco, Tipo, Vínculo, Sexo, TemVinculo, Plano, Campo) + meses

    # Cria arrays para cada coluna
    matriculas = String[]
    parentescos = String[]
    tipos = String[]
    vinculos = String[]
    sexos = String[]
    tem_vinculos = String[]
    planos = String[]
    campos_col = String[]
    meses_data = [Float64[] for _ in 1:n_meses]

    # Processa cada campo
    for campo in campos
        push!(matriculas, string(matricula))
        push!(parentescos, parentesco)
        push!(tipos, tipo)
        push!(vinculos, vinculo)
        push!(sexos, sexo)
        push!(tem_vinculos, tem_vinculo)
        push!(planos, plano)
        push!(campos_col, campo)

        # Adiciona valores para cada mês
        for i in 1:n_meses
            if campo == "idade"
                push!(meses_data[i], Float64(df_beneficiario[i, :idade]))
            elseif campo == "status_ativo"
                push!(meses_data[i], Float64(df_beneficiario[i, :status_ativo]))
            elseif campo == "qtd_segurados"
                push!(meses_data[i], Float64(df_beneficiario[i, :qtd_segurados]))
            elseif campo == "salario_base"
                push!(meses_data[i], Float64(df_beneficiario[i, :salario_base]))
            elseif campo == "salario_ajustado"
                push!(meses_data[i], Float64(df_beneficiario[i, :salario_ajustado]))
            elseif campo == "custo_mensal"
                push!(meses_data[i], Float64(df_beneficiario[i, :custo_mensal]))
            elseif campo == "contribuicao_mensal"
                push!(meses_data[i], Float64(df_beneficiario[i, :contribuicao_mensal]))
            elseif campo == "vinculo_dependente_tipo"
                # Se o campo existe, usa o valor, senão usa 0
                if hasproperty(df_beneficiario, :vinculo_dependente_tipo)
                    push!(meses_data[i], Float64(df_beneficiario[i, :vinculo_dependente_tipo]))
                else
                    push!(meses_data[i], 0.0)
                end
            else
                push!(meses_data[i], 0.0)
            end
        end
    end

    # Adiciona linha separadora
    push!(matriculas, string(matricula))
    push!(parentescos, parentesco)
    push!(tipos, tipo)
    push!(vinculos, vinculo)
    push!(sexos, sexo)
    push!(tem_vinculos, tem_vinculo)
    push!(planos, plano)
    push!(campos_col, "SEPARADOR")

    for i in 1:n_meses
        push!(meses_data[i], SEPARADOR_LINHA)
    end

    # Cria DataFrame final
    resultado = DataFrame(
        Matricula = matriculas,
        Parentesco = parentescos,
        Tipo = tipos,
        Vinculo = vinculos,
        Sexo = sexos,
        TemVinculo = tem_vinculos,
        Plano = planos,
        Campo = campos_col
    )

    # Adiciona colunas dos meses
    for i in 1:n_meses
        resultado[!, Symbol("Mês $i")] = meses_data[i]
    end

    return resultado
end

# Consolida todos os resultados individuais horizontais
function consolidar_resultados_horizontais(resultado_completo::DataFrame, df_original::DataFrame, T::Int)
    # Preparando resultados individuais horizontais

    # Processa cada beneficiário individualmente (não agrupa por matrícula)
    resultados_horizontais = DataFrame()

    for idx in 1:nrow(df_original)
        matricula = df_original[idx, :Matricula]
        ordem = hasproperty(df_original, :Ordem) ? df_original[idx, :Ordem] : 0
        tipo = df_original[idx, :TipoTD]
        parentesco = obter_parentesco(ordem)
        vinculo = hasproperty(df_original, :Vinculo) ? df_original[idx, :Vinculo] : "N/A"
        sexo = df_original[idx, :Sexo]
        tem_vinculo = hasproperty(df_original, :TemVinculo) ? df_original[idx, :TemVinculo] : "Não"
        plano = hasproperty(df_original, :Plano) ? df_original[idx, :Plano] : "NACIONAL"

        # Filtra dados deste beneficiário específico pela matrícula E posição na lista
        # Como resultado_completo tem todos os meses para cada beneficiário em sequência
        inicio_idx = (idx - 1) * T + 1
        fim_idx = idx * T

        if fim_idx <= nrow(resultado_completo)
            df_beneficiario = resultado_completo[inicio_idx:fim_idx, :]

            # Cria resultado horizontal para este beneficiário
            resultado_h = criar_resultado_horizontal(
                df_beneficiario,
                matricula,
                parentesco,
                tipo,
                vinculo,
                sexo,
                tem_vinculo,
                plano
            )

            # Adiciona ao resultado consolidado
            append!(resultados_horizontais, resultado_h)

            # Processado beneficiário
        else
            # Dados insuficientes para beneficiário $idx: $matricula
        end
    end

    # Resultados preparados

    return resultados_horizontais
end

# Exporta resultados horizontais para Excel
function exportar_resultados_horizontais(resultados_horizontais::DataFrame, xf, T::Int, AnoMes1::Int)
    # Exportando resultados individuais

    # Cria nova planilha
    XLSX.addsheet!(xf, "Resultados_Individuais")
    sheet = xf["Resultados_Individuais"]

    # Escreve cabeçalho
    sheet["A1"] = "RESULTADOS INDIVIDUAIS - FORMATO HORIZONTAL"
    sheet["A2"] = "Projeção de $T meses"
    sheet["A3"] = "Gerado em: $(Dates.format(now(), "dd/mm/yyyy HH:MM:SS"))"

    if nrow(resultados_horizontais) > 0
        # ===== LINHA DE ANOMÊS NO TOPO (APENAS UMA VEZ) =====
        linha_anomês = 5

        # Cabeçalhos das colunas fixas
        sheet[XLSX.CellRef(linha_anomês, 1)] = "Matricula"
        sheet[XLSX.CellRef(linha_anomês, 2)] = "Parentesco"
        sheet[XLSX.CellRef(linha_anomês, 3)] = "Tipo"
        sheet[XLSX.CellRef(linha_anomês, 4)] = "Vinculo"
        sheet[XLSX.CellRef(linha_anomês, 5)] = "Sexo"
        sheet[XLSX.CellRef(linha_anomês, 6)] = "TemVinculo"
        sheet[XLSX.CellRef(linha_anomês, 7)] = "Plano"
        sheet[XLSX.CellRef(linha_anomês, 8)] = "Campo"

        # Valores dos meses para a linha AnoMes
        for mes in 1:T
            ano_mes_valor = evoluir_anomes(AnoMes1, mes - 1)
            sheet[XLSX.CellRef(linha_anomês, 8 + mes)] = string("Mês $mes")
        end

        # Linha dos valores de AnoMes
        linha_valores_anomês = 6
        sheet[XLSX.CellRef(linha_valores_anomês, 1)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 2)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 3)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 4)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 5)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 6)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 7)] = "---"
        sheet[XLSX.CellRef(linha_valores_anomês, 8)] = "AnoMes"

        for mes in 1:T
            ano_mes_valor = evoluir_anomes(AnoMes1, mes - 1)
            sheet[XLSX.CellRef(linha_valores_anomês, 8 + mes)] = ano_mes_valor
        end

        # ===== DADOS DOS BENEFICIÁRIOS =====
        linha_inicio_dados = 8

        for row in 1:nrow(resultados_horizontais)
            for col in 1:ncol(resultados_horizontais)
                valor = resultados_horizontais[row, col]

                # Formata custos e contribuições com vírgula decimal
                if col > 8 && (resultados_horizontais[row, :Campo] == "custo_mensal" || resultados_horizontais[row, :Campo] == "contribuicao_mensal")
                    if isa(valor, Number)
                        sheet[XLSX.CellRef(row + linha_inicio_dados - 1, col)] = valor
                    end
                else
                    sheet[XLSX.CellRef(row + linha_inicio_dados - 1, col)] = valor
                end
            end
        end

        println("✅ Planilha 'Resultados_Individuais' criada com $(nrow(resultados_horizontais)) linhas")

    else
        sheet["A4"] = "Sem dados para exportar"
        # Sem dados para exportar
    end
end

# Processamento otimizado de um segurado (modifica array in-place)
function processar_segurado_otimizado!(resultado, matricula, data_nasc, sexo, 
                                      salario, salario_bpo, data_apos, tipo_td, vinculo_dependente,
                                      dict_custo, tabela_prob_mensal, AnoMes1, T)
    
    # Calcula idade inicial uma vez
    idade_inicial = calcular_idade_anomes(AnoMes1, data_nasc)
    data_inicio = inteiro_para_data(AnoMes1)
    
    # Estado inicial
    qtd_segurado = 1.0
    anomes_atual = AnoMes1
    
    for t in 1:T
        idade = calcular_idade_anomes(anomes_atual, data_nasc)
        
        # Verifica status ativo/aposentado
        data_mes = inteiro_para_data(anomes_atual)
        esta_ativo = data_apos > data_mes
        
        # Aplica crescimento salarial se ativo e disponível
        if esta_ativo && !isempty(dict_crescimento)
            crescimento = get(dict_crescimento, anomes_atual, 0.0)
            salario_base = salario * (1.0 + crescimento)
        else
            salario_base = esta_ativo ? salario : salario_bpo
        end
        
        # Aplica modelo estocástico (apenas se ainda vivo)
        if t > 1 && qtd_segurado > 0
            sorteio = rand()
            prob_perm = qx_mensal_otimizado(idade - 1, sexo, "Ficarqqcausa", tabela_prob_mensal)
            qtd_segurado = sorteio <= prob_perm ? 1.0 : 0.0
        end
        
        # Armazena resultados no array
        resultado[t, 1] = anomes_atual  # AnoMes
        resultado[t, 2] = idade         # idade
        resultado[t, 3] = esta_ativo ? 1.0 : 0.0  # status_ativo
        resultado[t, 4] = qtd_segurado  # qtd_segurados
        resultado[t, 5] = salario_base  # salario_base
        resultado[t, 6] = salario_base * qtd_segurado  # salario_ajustado
        
        # Custo assistencial
        custo_unit = obter_custo_assistencial(dict_custo, idade, anomes_atual, sexo)
        resultado[t, 7] = custo_unit * qtd_segurado  # custo_mensal
        resultado[t, 8] = parseFloat64(tipo_td == "T")  # 1 se titular, 0 se dependente
        resultado[t, 9] = parseFloat64(matricula)  # matricula como número
        resultado[t, 10] = parseFloat64(vinculo_dependente == "Pre")  # 1 se pré-existente, 0 se não
        
        # Contribuição mensal
        resultado[t, 11] = Contribuicao(idade, vinculo_dependente, salario_base) * qtd_segurado
        
        # Evolui para próximo mês
        anomes_atual = evoluir_anomes(anomes_atual, 1)
    end
end

# =============================================
# FUNÇÕES AUXILIARES DE PROJEÇÃO
# =============================================

"""
    calcular_vinculo_dep_tipo(idade::Int, vinculo_dep_original::String,
                              vinculo_familiar::String, tipo_td::String) -> Int

Calcula o código do vínculo de dependente baseado em idade e tipo.

# Regras
- Retorna 0 se não é "Pre" (presumido) originalmente
- Retorna 0 se é filho(a) dependente com idade > 25 (perde status "Pre")
- Retorna 1 se mantém status "Pre" válido

# Argumentos
- `idade`: Idade atual do beneficiário
- `vinculo_dep_original`: Tipo de vínculo original ("Pre" ou "Npr")
- `vinculo_familiar`: Relação familiar (ex: "Filho(a)", "Cônjuge")
- `tipo_td`: Tipo "T" (titular) ou "D" (dependente)

# Retorna
- 1 se mantém vínculo presumido válido
- 0 caso contrário
"""
function calcular_vinculo_dep_tipo(idade::Int, vinculo_dep_original::String,
                                   vinculo_familiar::String, tipo_td::String)
    # Se não é "Pre" originalmente, sempre retorna 0
    if vinculo_dep_original != "Pre"
        return 0
    end

    # Se é "Pre" mas é filho dependente que atingiu idade >= MAX_IDADE_FILHO_DEPENDENTE,
    # passa a Npr (retorna 0)
    if vinculo_familiar == "Filho(a)" && tipo_td == "D" && idade >= MAX_IDADE_FILHO_DEPENDENTE
        return 0  # Muda de Pre para Npr
    end

    # Caso contrário, mantém como "Pre" (valor 1)
    return 1
end

# =============================================
# FUNÇÕES AUXILIARES DE PROJEÇÃO (COMPARTILHADAS)
# =============================================

"""
    _inicializar_cache_probabilidades_global()

Inicializa cache global de probabilidades mensais se ainda não existir.
OTIMIZAÇÃO: Evita recálculo em cada chamada de projeção.
"""
function _inicializar_cache_probabilidades_global()
    if !@isdefined(tabela_prob_mensal_global)
        global tabela_prob_mensal_global = criar_tabela_probabilidades_mensais(ServiceTable, MESES_POR_ANO)
    end
end

"""
    _criar_dataframe_projecao_base(T, matricula, ordem, sexo, tipo_td, situacao_titular_array,
                                    vinculo_dependente, vinculo, tem_vinculo, plano, cargo, isento, uso_bloq)

Cria DataFrame base para projeção com campos comuns.
NOTA: situacao_titular_array deve ser um vetor de T elementos (situação pode mudar de "Ativo" para "Aposentado")
"""
function _criar_dataframe_projecao_base(anomes_array, T, matricula, ordem, sexo, idades_array,
                                        tipo_td, situacao_titular_array, vinculo_dependente, vinculo,
                                        tem_vinculo, plano, cargo, isento, uso_bloq, reaj_pos_empr)
    return DataFrame(
        AnoMes = anomes_array,
        matricula = fill(matricula, T),
        ordem = fill(ordem, T),
        sexo = fill(sexo, T),
        idade = idades_array,
        tipo_td = fill(tipo_td, T),
        situacao_titular = situacao_titular_array,  # Agora aceita array (situação pode mudar ao longo do tempo)
        vinculo_dependente = fill(vinculo_dependente, T),
        vinculo_dependente_tipo = zeros(Int, T),
        vinculo = fill(vinculo, T),
        tem_vinculo = fill(tem_vinculo, T),
        plano = fill(plano, T),
        cargo = fill(cargo, T),
        isento = fill(isento, T),
        uso_bloq = fill(uso_bloq, T),
        reaj_pos_empr = fill(reaj_pos_empr, T),
        status_ativo = zeros(Int64, T),
        qtd_segurados = zeros(Float64, T),
        salario_base = zeros(Float64, T),
        salario_ajustado = zeros(Float64, T),
        custo_mensal = zeros(Float64, T),
        custo_anual = zeros(Float64, T),
        contribuicao_mensal = zeros(Float64, T),
        percentual_contrib = zeros(Float64, T),
        motivo_saida = fill("", T)
    )
end

# =============================================
# 10. FUNÇÃO DE PROJEÇÃO INDIVIDUAL TRADICIONAL
# =============================================

# Função principal de projeção individual (modo otimizado)
function ProjecaodeMassa(matricula, ordem, data_nascimento, sexo, salario, salario_bpo, data_aposentadoria, tipo_td, vinculo_dependente="Npr", vinculo="Outros", situacao_titular="Ativo", dict_crescimento=Dict{Int,Float64}(), dict_crescimento_beneficio=Dict{Int,Float64}(), tem_vinculo="Nao", plano="NACIONAL", cargo="", isento="N", uso_bloq="N", reaj_pos_empr="")

    # Parâmetros globais (devem estar definidos no contexto)
    global T, AnoMes1, dict_custo, modo_producao

    # OTIMIZAÇÃO: Pré-calcula todas as datas e idades
    anomes_array = Vector{Int}(undef, T)
    datas_array = Vector{Date}(undef, T)
    idades_array = Vector{Int}(undef, T)
    status_ativo_array = Vector{Bool}(undef, T)
    situacao_titular_array = Vector{String}(undef, T)  # NOVO: array para situacao_titular dinâmica

    # Calcula tudo de uma vez
    for t in 1:T
        anomes_array[t] = evoluir_anomes(AnoMes1, t-1)
        datas_array[t] = inteiro_para_data(anomes_array[t])
        idades_array[t] = calcular_idade_anomes(anomes_array[t], data_nascimento)

        # situacao_titular muda de "Ativo" para "Aposentado" quando titular se aposenta
        # Aplica tanto para titulares quanto dependentes (acompanham a situação do titular)
        if situacao_titular == "Ativo" && data_aposentadoria <= datas_array[t]
            situacao_titular_array[t] = "Aposentado"
        else
            situacao_titular_array[t] = situacao_titular
        end

        # status_ativo deve ser 1 SOMENTE se:
        # 1. É titular (tipo_td == "T")
        # 2. Situação ATUAL é "Ativo" (não é Aposentado nem Pensionista)
        # 3. Ainda não se aposentou (data_aposentadoria > data_atual)
        status_ativo_array[t] = (tipo_td == "T") && (situacao_titular_array[t] == "Ativo") && (data_aposentadoria > datas_array[t])
    end

    # Inicializa estrutura de projeção usando função auxiliar compartilhada
    Projections = _criar_dataframe_projecao_base(
        anomes_array, T, matricula, ordem, sexo, idades_array,
        tipo_td, situacao_titular_array, vinculo_dependente, vinculo,
        tem_vinculo, plano, cargo, isento, uso_bloq, reaj_pos_empr
    )

    # Usa valores pré-calculados
    idade_inicial = idades_array[1]
    esta_ativo = status_ativo_array[1]
    
    # OTIMIZAÇÃO: Calcula salários base para todos os meses de uma vez
    # IMPORTANTE: Decisão baseada em data_aposentadoria (não em status_ativo_array)
    # Assim, dependentes herdam o salário correto do titular
    # CORREÇÃO: Aplica crescimento DIRETO da planilha (não acumula mês a mês)
    salarios_base = Vector{Float64}(undef, T)
    for t in 1:T
        if data_aposentadoria > datas_array[t]
            # Antes da aposentadoria: aplica crescimento ao salário
            crescimento_mes = get(dict_crescimento, anomes_array[t], 0.0)
            if !isempty(dict_crescimento)
                salarios_base[t] = salario * (1.0 + crescimento_mes)
            else
                salarios_base[t] = salario
            end
        else
            # Após aposentadoria: verifica tipo de reajuste
            if reaj_pos_empr == "Paridade"
                # Com paridade: usa crescimento salarial (mesmos reajustes dos ativos)
                crescimento_mes = get(dict_crescimento, anomes_array[t], 0.0)
                if !isempty(dict_crescimento)
                    salarios_base[t] = salario_bpo * (1.0 + crescimento_mes)
                else
                    salarios_base[t] = salario_bpo
                end
            else
                # Sem paridade: usa crescimento de benefício regular
                crescimento_mes = get(dict_crescimento_beneficio, anomes_array[t], 0.0)
                if !isempty(dict_crescimento_beneficio)
                    salarios_base[t] = salario_bpo * (1.0 + crescimento_mes)
                else
                    salarios_base[t] = salario_bpo
                end
            end
        end
    end
    
    # Preenche valores iniciais otimizados
    Projections[1, :qtd_segurados] = 1.0
    Projections[1, :status_ativo] = esta_ativo ? 1 : 0
    Projections[1, :salario_base] = salarios_base[1]
    Projections[1, :salario_ajustado] = salarios_base[1]

    # Calcula vinculo_dependente_tipo para o primeiro mês
    Projections[1, :vinculo_dependente_tipo] = calcular_vinculo_dep_tipo(idade_inicial, vinculo_dependente, vinculo, tipo_td)

    # Atualiza coluna vinculo_dependente (string) para refletir transição Pre→Npr
    vinculo_dep_atual = Projections[1, :vinculo_dependente_tipo] == 1 ? "Pre" : "Npr"
    Projections[1, :vinculo_dependente] = vinculo_dep_atual
    custo_unit = obter_custo_assistencial(dict_custo, idade_inicial, anomes_array[1], sexo)
    Projections[1, :custo_mensal] = custo_unit
    Projections[1, :custo_anual] = custo_unit * 12
    Projections[1, :contribuicao_mensal] = Contribuicao(idade_inicial, vinculo_dep_atual, salarios_base[1])
    Projections[1, :percentual_contrib] = PercentualContribuicao(idade_inicial, vinculo_dep_atual, salarios_base[1])
    
    # OTIMIZAÇÃO: Inicializa cache de probabilidades usando função auxiliar
    _inicializar_cache_probabilidades_global()

    # LOOP OTIMIZADO: usa arrays pré-calculados
    for t in 2:T
        # Usa valores pré-calculados (sem recálculos!)
        Projections[t, :status_ativo] = status_ativo_array[t] ? 1 : 0
        Projections[t, :salario_base] = salarios_base[t]

        # Calcula vinculo_dependente_tipo dinamicamente para este mês
        Projections[t, :vinculo_dependente_tipo] = calcular_vinculo_dep_tipo(idades_array[t], vinculo_dependente, vinculo, tipo_td)

        # Atualiza coluna vinculo_dependente (string) para refletir transição Pre→Npr
        Projections[t, :vinculo_dependente] = Projections[t, :vinculo_dependente_tipo] == 1 ? "Pre" : "Npr"

        # Aplica modelo estocástico
        if Projections[t-1, :qtd_segurados] > 0
            # Sorteia número aleatório entre 0 e 1
            sorteio = rand()

            # Obtém probabilidade de permanência USANDO VERSÃO OTIMIZADA
            prob_perm = qx_mensal_otimizado(idades_array[t-1], sexo, "Ficarqqcausa", tabela_prob_mensal_global)

            # Se sorteio > probabilidade de permanência, segurado sai (qtd vira 0)
            # Se sorteio <= probabilidade de permanência, segurado continua (qtd = 1)
            if sorteio > prob_perm
                Projections[t, :qtd_segurados] = 0.0

                # Determina motivo da saída proporcionalmente às probabilidades individuais
                qx_m = qx_mensal_otimizado(idades_array[t-1], sexo, "Morte", tabela_prob_mensal_global)
                qx_w = qx_mensal_otimizado(idades_array[t-1], sexo, "Rotatividade", tabela_prob_mensal_global)
                qx_i = qx_mensal_otimizado(idades_array[t-1], sexo, "Invalidez", tabela_prob_mensal_global)
                total_saida = qx_m + qx_w + qx_i

                if total_saida > 0
                    u = rand()
                    if u < qx_m / total_saida
                        Projections[t, :motivo_saida] = "Morte"
                    elseif u < (qx_m + qx_w) / total_saida
                        Projections[t, :motivo_saida] = "Rotatividade"
                    else
                        Projections[t, :motivo_saida] = "Invalidez"
                    end
                else
                    Projections[t, :motivo_saida] = "Morte"
                end
            else
                Projections[t, :qtd_segurados] = 1.0
            end
        else
            # Se já saiu, permanece zero
            Projections[t, :qtd_segurados] = 0.0
        end

        # CORREÇÃO: Se saiu (qtd_segurados == 0), status_ativo também deve ser 0
        # Isso garante consistência: não pode ter status_ativo=1 com qtd_segurados=0
        if Projections[t, :qtd_segurados] == 0
            Projections[t, :status_ativo] = 0
        end

        # Ajusta salário baseado no status e quantidade de segurados
        Projections[t, :salario_ajustado] = Projections[t, :salario_base] * Projections[t, :qtd_segurados]
        
        # Calcula custos (usa valores pré-calculados)
        custo_unit = obter_custo_assistencial(dict_custo, idades_array[t], anomes_array[t], sexo)
        Projections[t, :custo_mensal] = custo_unit * Projections[t, :qtd_segurados]
        Projections[t, :custo_anual] = Projections[t, :custo_mensal] * 12

        # Calcula contribuição (usa vinculo_dependente_tipo dinâmico)
        vinculo_dep_atual_t = Projections[t, :vinculo_dependente_tipo] == 1 ? "Pre" : "Npr"
        Projections[t, :contribuicao_mensal] = Contribuicao(idades_array[t], vinculo_dep_atual_t, Projections[t, :salario_base]) * Projections[t, :qtd_segurados]
        Projections[t, :percentual_contrib] = PercentualContribuicao(idades_array[t], vinculo_dep_atual_t, Projections[t, :salario_base])
    end
    
    return Projections
end

 # =============================================
  # FUNÇÃO DE PROJEÇÃO PARA GERAÇÃO FUTURA (VERSÃO FINAL)
  # =============================================

  function ProjecaodeMassaFutura(
    matricula,
    ordem,
    data_nascimento,
    sexo,
    salario,
    salario_bpo,
    data_aposentadoria,
    tipo_td,
    vinculo_dependente="Npr",
    vinculo="Outros",
    situacao_titular="Ativo",
    dict_crescimento=Dict{Int,Float64}(),
    dict_crescimento_beneficio=Dict{Int,Float64}(),
    tem_vinculo="Nao",
    mes_entrada=0,  # Novo parâmetro: mês de entrada (0-based)
    dt_adesao=missing,  # Novo parâmetro: data de adesão para calcular idade correta
    plano="NACIONAL",
    cargo="",
    isento="N",
    uso_bloq="N",
    dict_crescimento_carreira=Dict{Int,Float64}(),  # NOVO: Crescimento por tempo de carreira
    reaj_pos_empr=""
)

    # Parâmetros globais
    global T, AnoMes1, dict_custo, modo_producao

    # OTIMIZAÇÃO: Pré-calcula arrays para todos os meses
    anomes_array = Vector{Int}(undef, T)
    datas_array = Vector{Date}(undef, T)
    idades_array = Vector{Int}(undef, T)
    status_ativo_array = Vector{Bool}(undef, T)
    situacao_titular_array = Vector{String}(undef, T)  # NOVO: array para situacao_titular dinâmica

    # Calcular idade na adesão (idade de entrada no plano)
    if !ismissing(dt_adesao)
        idade_adesao = Dates.year(dt_adesao) - Dates.year(data_nascimento)
        if Dates.month(dt_adesao) < Dates.month(data_nascimento) ||
           (Dates.month(dt_adesao) == Dates.month(data_nascimento) && Dates.day(dt_adesao) <
Dates.day(data_nascimento))
            idade_adesao -= 1
        end
    else
        # Se não tem data de adesão, usa cálculo tradicional
        # mes_entrada é Int (0-based), converter para anomes
        anomes_entrada = evoluir_anomes(AnoMes1, mes_entrada)
        idade_adesao = calcular_idade_anomes(anomes_entrada, data_nascimento)
    end

    # Pré-calcula valores para todos os meses
    for t in 1:T
        anomes_array[t] = evoluir_anomes(AnoMes1, t-1)
        datas_array[t] = inteiro_para_data(anomes_array[t])

        # CORREÇÃO: Idade baseada no aniversário real
        if t <= mes_entrada
            idades_array[t] = 0  # Antes da entrada, idade = 0
        else
            # Começa com a idade de adesão
            idade_atual = idade_adesao

            # Calcula quantos aniversários passaram desde a entrada
            # Pega o mês/ano de entrada
            anomes_entrada = anomes_array[mes_entrada + 1]
            data_entrada = inteiro_para_data(anomes_entrada)

            # Pega a data atual da projeção
            data_atual_proj = datas_array[t]

            # Calcula quantos aniversários completos ocorreram entre entrada e data atual
            anos_completos = Dates.year(data_atual_proj) - Dates.year(data_entrada)

            # Ajusta se ainda não fez aniversário no ano atual
            mes_aniversario = Dates.month(data_nascimento)
            dia_aniversario = Dates.day(data_nascimento)

            # Verifica se já fez aniversário no ano atual da projeção
            if Dates.month(data_atual_proj) < mes_aniversario ||
               (Dates.month(data_atual_proj) == mes_aniversario && Dates.day(data_atual_proj) <
dia_aniversario)
                anos_completos -= 1
            end

            # Verifica se já tinha feito aniversário no ano de entrada
            if Dates.month(data_entrada) > mes_aniversario ||
               (Dates.month(data_entrada) == mes_aniversario && Dates.day(data_entrada) >= dia_aniversario)
                anos_completos += 1
            end

            idades_array[t] = idade_adesao + max(0, anos_completos)
        end

        # situacao_titular muda de "Ativo" para "Aposentado" quando titular se aposenta
        # Aplica tanto para titulares quanto dependentes (acompanham a situação do titular)
        if situacao_titular == "Ativo" && data_aposentadoria <= datas_array[t]
            situacao_titular_array[t] = "Aposentado"
        else
            situacao_titular_array[t] = situacao_titular
        end

        # status_ativo deve ser 1 SOMENTE se:
        # 1. É titular (tipo_td == "T")
        # 2. Situação ATUAL é "Ativo" (não é Aposentado nem Pensionista)
        # 3. Ainda não se aposentou (data_aposentadoria > data_atual)
        status_ativo_array[t] = (tipo_td == "T") && (situacao_titular_array[t] == "Ativo") && (data_aposentadoria > datas_array[t])
    end

    # Inicializa DataFrame usando função auxiliar compartilhada
    Projections = _criar_dataframe_projecao_base(
        anomes_array, T, matricula, ordem, sexo, idades_array,
        tipo_td, situacao_titular_array, vinculo_dependente, vinculo,
        tem_vinculo, plano, cargo, isento, uso_bloq, reaj_pos_empr
    )

    # Cache de probabilidades usando função auxiliar
    _inicializar_cache_probabilidades_global()

    # LOOP PRINCIPAL
    for t in 1:T
        if t <= mes_entrada
            # ANTES DA ENTRADA: todos os valores são zero
            Projections[t, :idade] = 0
            Projections[t, :status_ativo] = 0
            Projections[t, :qtd_segurados] = 0.0
            Projections[t, :salario_base] = 0.0
            Projections[t, :salario_ajustado] = 0.0
            Projections[t, :custo_mensal] = 0.0
            Projections[t, :custo_anual] = 0.0
            Projections[t, :contribuicao_mensal] = 0.0
            Projections[t, :vinculo_dependente_tipo] = 0
        else
            # A PARTIR DA ENTRADA

            # Atualiza idade no DataFrame
            Projections[t, :idade] = idades_array[t]

            # Na primeira entrada
            if t == mes_entrada + 1
                Projections[t, :qtd_segurados] = 1.0
                Projections[t, :status_ativo] = status_ativo_array[t] ? 1 : 0

                # Aplica DUAS camadas de crescimento para geração futura:
                # 1ª camada: Crescimento monetário (desde o início da projeção)
                # 2ª camada: Crescimento de carreira (desde a entrada do beneficiário)
                # IMPORTANTE: Decisão baseada em data_aposentadoria (não em status_ativo_array)
                # Assim, dependentes herdam o salário correto do titular
                # CORREÇÃO: Aplica crescimento DIRETO da planilha (não acumula mês a mês)
                crescimento_monetario = get(dict_crescimento, anomes_array[t], 0.0)

                if data_aposentadoria > datas_array[t]
                    # Antes da aposentadoria: aplica crescimento monetário + crescimento de carreira
                    # CORREÇÃO: mes_carreira deve começar em 1, não em 0
                    mes_carreira = t - mes_entrada  # Se entra no mês 1, primeiro mes_carreira = 1 - 0 = 1 ✓
                                                      # Se entra no mês 10, no t=10: mes_carreira = 10 - 10 = 0 ✗
                                                      # Mas isso está correto porque t = mes_entrada + 1 na primeira entrada

                    # REGRA: Procuradores não recebem crescimento de carreira
                    if cargo == "Procurador"
                        crescimento_carreira = 0.0
                    else
                        crescimento_carreira = get(dict_crescimento_carreira, mes_carreira, 0.0)
                    end

                    # DEBUG: Mostra informação para primeiros beneficiários futuros
                    if mes_entrada >= 0 && matricula <= 10315110 && t <= mes_entrada + 15
                        println("DEBUG [$matricula-$ordem] t=$t (AnoMes=$(anomes_array[t]))")
                        println("  mes_entrada=$mes_entrada, mes_carreira=$mes_carreira")
                        println("  cargo='$cargo'")
                        println("  dict_crescimento_carreira tem $(length(dict_crescimento_carreira)) entradas")
                        println("  crescimento_monetario=$(round(crescimento_monetario*100, digits=4))%")
                        println("  crescimento_carreira=$(round(crescimento_carreira*100, digits=4))%")
                        println("  salario_inicial=$salario")
                        println("  salario_final=$(round(salario * (1.0 + crescimento_monetario) * (1.0 + crescimento_carreira), digits=2))")
                        println()
                    end

                    # Aplica crescimento monetário + crescimento de carreira
                    Projections[t, :salario_base] = salario * (1.0 + crescimento_monetario) * (1.0 + crescimento_carreira)
                else
                    # Após aposentadoria: verifica tipo de reajuste
                    if reaj_pos_empr == "Paridade"
                        # Com paridade: usa crescimento salarial (mesmos reajustes dos ativos)
                        Projections[t, :salario_base] = salario_bpo * (1.0 + crescimento_monetario)
                    else
                        # Sem paridade: usa crescimento de benefício regular
                        crescimento_beneficio = get(dict_crescimento_beneficio, anomes_array[t], 0.0)
                        Projections[t, :salario_base] = salario_bpo * (1.0 + crescimento_beneficio)
                    end
                end

            else
                # Meses seguintes após entrada

                # Modelo estocástico
                if Projections[t-1, :qtd_segurados] > 0
                    sorteio = rand()
                    prob_perm = qx_mensal_otimizado(idades_array[t-1], sexo, "Ficarqqcausa",
tabela_prob_mensal_global)

                    if sorteio > prob_perm
                        Projections[t, :qtd_segurados] = 0.0

                        # Determina motivo da saída proporcionalmente às probabilidades individuais
                        qx_m = qx_mensal_otimizado(idades_array[t-1], sexo, "Morte", tabela_prob_mensal_global)
                        qx_w = qx_mensal_otimizado(idades_array[t-1], sexo, "Rotatividade", tabela_prob_mensal_global)
                        qx_i = qx_mensal_otimizado(idades_array[t-1], sexo, "Invalidez", tabela_prob_mensal_global)
                        total_saida = qx_m + qx_w + qx_i

                        if total_saida > 0
                            u = rand()
                            if u < qx_m / total_saida
                                Projections[t, :motivo_saida] = "Morte"
                            elseif u < (qx_m + qx_w) / total_saida
                                Projections[t, :motivo_saida] = "Rotatividade"
                            else
                                Projections[t, :motivo_saida] = "Invalidez"
                            end
                        else
                            Projections[t, :motivo_saida] = "Morte"
                        end
                    else
                        Projections[t, :qtd_segurados] = 1.0
                    end
                else
                    Projections[t, :qtd_segurados] = 0.0
                end

                # Status ativo - deve considerar tanto a data de aposentadoria quanto se ainda está na base
                # Se saiu (qtd_segurados == 0), status_ativo deve ser 0
                Projections[t, :status_ativo] = (status_ativo_array[t] && Projections[t, :qtd_segurados] > 0) ? 1 : 0

                # Salário com DUAS camadas de crescimento para ativos, apenas monetário para aposentados
                # IMPORTANTE: Decisão baseada em data_aposentadoria (não em status_ativo_array)
                # Assim, dependentes herdam o salário correto do titular
                # CORREÇÃO: Aplica crescimento DIRETO da planilha (não acumula mês a mês)
                crescimento_monetario = get(dict_crescimento, anomes_array[t], 0.0)

                if data_aposentadoria > datas_array[t]
                    # Antes da aposentadoria: aplica crescimento monetário + crescimento de carreira
                    # Mês de carreira (indexado por mês desde entrada)
                    mes_carreira = t - mes_entrada

                    # REGRA: Procuradores não recebem crescimento de carreira
                    if cargo == "Procurador"
                        crescimento_carreira = 0.0
                    else
                        crescimento_carreira = get(dict_crescimento_carreira, mes_carreira, 0.0)
                    end

                    # DEBUG: Mostra informação para primeiros meses de alguns beneficiários futuros
                    if mes_entrada >= 0 && matricula <= 10315110 && t >= mes_entrada + 1 && t <= mes_entrada + 15
                        println("DEBUG-SEGUINTE [$matricula-$ordem] t=$t (AnoMes=$(anomes_array[t]))")
                        println("  mes_entrada=$mes_entrada, mes_carreira=$mes_carreira")
                        println("  crescimento_monetario=$(round(crescimento_monetario*100, digits=4))%")
                        println("  crescimento_carreira=$(round(crescimento_carreira*100, digits=4))%")
                        println("  salario_inicial=$salario")
                        println("  salario_calculado=$(round(salario * (1.0 + crescimento_monetario) * (1.0 + crescimento_carreira), digits=2))")
                        println()
                    end

                    # Aplica crescimento monetário + crescimento de carreira
                    Projections[t, :salario_base] = salario * (1.0 + crescimento_monetario) * (1.0 + crescimento_carreira)
                else
                    # Após aposentadoria: verifica tipo de reajuste
                    if reaj_pos_empr == "Paridade"
                        # Com paridade: usa crescimento salarial (mesmos reajustes dos ativos)
                        Projections[t, :salario_base] = salario_bpo * (1.0 + crescimento_monetario)
                    else
                        # Sem paridade: usa crescimento de benefício regular
                        crescimento_beneficio = get(dict_crescimento_beneficio, anomes_array[t], 0.0)
                        Projections[t, :salario_base] = salario_bpo * (1.0 + crescimento_beneficio)
                    end
                end
            end

            # Ajusta salário pela quantidade
            Projections[t, :salario_ajustado] = Projections[t, :salario_base] * Projections[t,
:qtd_segurados]

            # Vinculo dependente tipo
            Projections[t, :vinculo_dependente_tipo] = calcular_vinculo_dep_tipo(
                idades_array[t], vinculo_dependente, vinculo, tipo_td
            )

            # Atualiza coluna vinculo_dependente (string) para refletir transição Pre→Npr
            Projections[t, :vinculo_dependente] = Projections[t, :vinculo_dependente_tipo] == 1 ? "Pre" : "Npr"

            # Custos e contribuições (com idade correta)
            if Projections[t, :qtd_segurados] > 0
                custo_unit = obter_custo_assistencial(dict_custo, idades_array[t], anomes_array[t], sexo)
                Projections[t, :custo_mensal] = custo_unit
                Projections[t, :custo_anual] = custo_unit * 12

                vinculo_dep_atual = Projections[t, :vinculo_dependente_tipo] == 1 ? "Pre" : "Npr"
                Projections[t, :contribuicao_mensal] = Contribuicao(idades_array[t], vinculo_dep_atual,
Projections[t, :salario_base])
                Projections[t, :percentual_contrib] = PercentualContribuicao(idades_array[t], vinculo_dep_atual,
Projections[t, :salario_base])
            else
                Projections[t, :custo_mensal] = 0.0
                Projections[t, :custo_anual] = 0.0
                Projections[t, :contribuicao_mensal] = 0.0
                Projections[t, :percentual_contrib] = 0.0
            end
        end
    end

    return Projections
end


