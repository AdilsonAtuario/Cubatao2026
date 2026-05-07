# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

## IMPORTANTE: Diretório de Edição

**SEMPRE editar os arquivos no diretório de PRODUÇÃO, não no diretório do GitHub.**

- **Diretório de PRODUÇÃO (editar aqui):**
  `C:\Users\logic\OneDrive\SERVIDOR_LOGICA\PREV. COMPLEMENTAR\CPC33\BACEN\2025\PLANO DE SAUDE\BCB2025\Projecao\Codigo_BCB_SAUDE_2025`

- **Diretório do GitHub (NÃO editar aqui para produção):**
  `C:\Users\logic\OneDrive\Documentos\GitHub\Codigo_BCB_SAUDE_2025`

O notebook (`PROJECAO.ipynb`) carrega os arquivos via `include(joinpath(BASE_DIR, REPOSITORIO, ...))` que aponta para o diretório de produção. Editar apenas no GitHub não terá efeito na execução.

## Quick Start

1. **Install Julia** (version 1.6+) and required packages:
   ```julia
   using Pkg
   Pkg.add(["CSV", "DataFrames", "XLSX", "Statistics", "Dates", "Formatting", "Random"])
   ```

2. **Verify directory structure** — parent dir (`BCB2025/Projecao/`) must have: `BASE/`, `Tables/`, `Result/`, `Consolidado/`

3. **Open `PROJECAO.ipynb`** in Jupyter and execute cells **sequentially**

4. **For testing:** Set `TamanhoBancoSaude = 100` in Cell 1 (~2-5 min). Full base (27,726 records): ~10-30 min.

**Configuration in Cell 1:**
```julia
TamanhoBancoSaude = 27726           # Records to process from BD_SAUDE.csv
TamanhoBancoSaudeFuturo = 13000     # Available in BD_SAUDE_FUTUROS.csv
AnoMes1 = 202508                    # Starting period (YYYYMM)
T = 240                             # Projection horizon (240 months = 20 years)
modo_producao = true                # Production mode (false = debug)
usar_semente_fixa = true            # Reproducible results
semente_aleatoria = 54321           # Random seed for Monte Carlo
```

## Project Overview

**Julia-based actuarial projection system** for health insurance supplementary benefits (Saúde Suplementar) for BCB (Banco Central do Brasil). Projects long-term healthcare costs, beneficiary populations, and financial obligations using actuarial tables and stochastic modeling.

**Main Files:**
- `FUNCOES.jl` — Core actuarial functions library (~2,800 lines)
- `PROJECAO.ipynb` — Main Jupyter notebook (33 cells, orchestrates entire workflow)
- `reposicao_dinamica.jl` — Dynamic beneficiary replacement system (~516 lines, 7-phase design)
- `gerar_relatorio_consolidado.jl` — Helper: `calcular_totais_titulares_ativos()` (~57 lines)
- `pos_processamento.jl` — Post-processing adjustments (~853 lines)

**Note:** Report generation and export functions are embedded in `PROJECAO.ipynb` cells (not in separate files).

**Directory Structure:**
```
BCB2025/Projecao/
├── Codigo_BCB_SAUDE_2025/        # This repository
│   ├── PROJECAO.ipynb            # Main notebook (run this)
│   ├── FUNCOES.jl                # Core functions library
│   ├── reposicao_dinamica.jl     # Replacement system
│   ├── gerar_relatorio_consolidado.jl  # Titular count helper
│   ├── pos_processamento.jl      # Post-processing (pensionista conversion, orphans)
│   └── CLAUDE.md                 # This file
├── BASE/                         # Input data (CSV)
│   ├── BD_SAUDE.csv              # Current beneficiaries
│   └── BD_SAUDE_FUTUROS.csv      # Future pool for replacement
├── Tables/                       # Actuarial tables (CSV/XLSX)
│   ├── ActuarialTable.csv        # Mortality/disability/turnover rates
│   ├── CustoAssistencialMale.csv # Male healthcare costs by age/period
│   ├── CustoAssistencialFemale.csv  # Female healthcare costs
│   ├── CrescimentoSalarial.xlsx  # Salary growth (monetary, both generations)
│   ├── CrescimentoSalarialCarreira.xlsx  # Career growth (future gen only)
│   ├── CrescimentoBeneficio.xlsx # Benefit growth (retirees/pensioners)
│   └── MetasReposicao.xlsx       # Replacement targets (240 months)
├── Result/                       # CSV exports
│   └── PROJECAO_COMPLETA_VERTICAL_*.csv
└── Consolidado/                  # Excel summary reports
    └── Resumo_Completo.xlsx
```

## Notebook Workflow (Cell Execution Order)

| Phase | Cells | Description |
|-------|-------|-------------|
| Config & Loading | 1–10 | Parameters, libraries, `include(FUNCOES.jl)`, actuarial tables, cost tables, salary growth (8, 8.1, 8.2), replacement targets |
| Current Gen Projection | 11 | `ProjecaodeMassa()` for each beneficiary → `resultados_completos` array |
| Consolidation | 11.1 | Concatenate into `df_all` with `Projecao = "Atual"` |
| Current Gen Report | 16 | `dict_tit_ativos` (monthly titular counts), `Resumo_Geracao_Atual.xlsx` |
| Replacement System | 17 | `executar_reposicao_dinamica()` → `df_all_futura` |
| Prepare Groups | 18 | Split into 4 beneficiary groups |
| Consolidate All | 19 | `df_all_completo` = Atual + Futura with `geracao` column |
| Post-processing | 19.1–19.2 | Pensionista conversion, orphan processing, usage blocking |
| Export | 20–24 | Excel consolidated reports (20), CSV vertical export (23–24) |

## Key Architecture

### 1. Core Projection Engine

**Stochastic individual projection model** — each beneficiary projected separately over 240 months.

**Two projection functions:**
- `ProjecaodeMassa()` (FUNCOES.jl) — Current generation, starts from period 1
- `ProjecaodeMassaFutura()` (FUNCOES.jl) — Future generation, custom entry month, dual salary layers

Both use Monte Carlo simulation for exits (death, disability, withdrawal) and return a DataFrame with 240 rows per beneficiary.

**Key global parameters** (must be defined before running):
- `T` — Projection periods (usually 240)
- `AnoMes1` — Starting period in YYYYMM format
- `dict_custo` — Healthcare cost tables by age/sex/period
- `ServiceTable` — Actuarial table with mortality/morbidity rates
- `modo_producao` — Production mode flag

### 2. Beneficiary Replacement System

`reposicao_dinamica.jl` — Maintains target headcount by adding families from future pool.

**7-phase pipeline:**
1. `inicializar_reposicao()` — Setup structures
2. `analisar_deficit()` — Check monthly deficit against target or ingress count
3. `selecionar_familia_sequencial()` — Sequential selection from future pool (original DB order, no repetition)
4. `projetar_familia()` — Project selected family from entry month using `ProjecaodeMassaFutura()`
5. `atualizar_totais_com_projecao!()` — Update counts using actual projections (considers mortality)
6. `classificar_resultados_por_grupos()` — Classify into 4 groups
7. `executar_reposicao_dinamica()` — Main orchestrator (receives `dict_crescimento_carreira`, `dict_modos`)

**Two replacement modes per month (column `Modo` in `MetasReposicao.xlsx`):**
- **`M` (Meta/estoque):** Value = total desired active titulars. Adds families until headcount reaches target. Original behavior.
- **`I` (Ingresso/fluxo):** Value = exact number of new titulars to enter that month, regardless of current headcount.

Modes can be mixed per month in the same spreadsheet. Example:
| AnoMes | Valor | Modo |
|--------|-------|------|
| 202702 | 147   | I    |
| 202804 | 540   | I    |
| 203012 | 2800  | M    |

**Important:**
- `meta_constante` optional parameter overrides Excel-based targets with a fixed monthly value (always mode M)
- `dict_modos` (Dict AnoMes => "I"/"M") loaded from column C of `MetasReposicao.xlsx`. If column C is missing or empty, defaults to "M".
- Legacy `selecionar_familia()` (random) and `atualizar_totais_futuros!()` (assumes immortality) should NOT be used

### 3. Salary Adjustment System (Three Layers)

| Layer | File | Dict Variable | Indexed By | Applies To | Purpose |
|-------|------|---------------|------------|------------|---------|
| Monetary | `CrescimentoSalarial.xlsx` | `dict_crescimento` | Calendar month (AnoMes) | Both generations | Inflation/general salary adjustments |
| Career | `CrescimentoSalarialCarreira.xlsx` | `dict_crescimento_carreira` | Career month (1..240 since entry) | Future generation ONLY | Career progression/seniority |
| Benefit | `CrescimentoBeneficio.xlsx` | `dict_crescimento_beneficio` | Calendar month (AnoMes) | Retirees/Pensioners | Benefit adjustment (non-paridade) |

**Formulas:**
- Current gen active: `salario * (1 + crescimento_monetario)`
- Future gen active: `salario * (1 + crescimento_monetario) * (1 + crescimento_carreira)`
- Retirees/pensioners (non-paridade): uses `dict_crescimento_beneficio` instead of monetary
- Paridade beneficiaries (`reaj_pos_empr == "Paridade"`): receive same adjustment as active employees

**Loading:** Cell 8 (monetary), Cell 8.1 (career), Cell 8.2 (benefit)

**Critical:** `dict_crescimento_carreira` MUST be passed as 7th parameter to `executar_reposicao_dinamica()` in Cell 17.

### 4. Special Beneficiary Parameters

These parameters affect projection behavior and must be understood when modifying projection logic:

- **`cargo`** — Job position (e.g., "Procurador"). Procuradores do NOT receive career growth adjustments.
- **`isento`** — Exemption status (Y/N). Affects contribution calculations.
- **`uso_bloq`** — Usage blocked flag ("S"/"N"). When "S", costs and contributions zeroed in post-processing via `zerar_uso_bloqueado!()`.
- **`reaj_pos_empr`** — Post-employment adjustment type. `"Paridade"` = same adjustments as active employees; otherwise uses `dict_crescimento_beneficio`.

### 5. Data Formats

**Brazilian CSV** (semicolon delimiter, comma decimal):
```julia
CSV.read(path, delim=';', decimal=',', dateformat="dd/mm/yyyy", DataFrame)
```
Helper: `carregar_csv_brasileiro()` (FUNCOES.jl)

**YYYYMM integer dates:**
- `inteiro_para_data(202501)` → `Date(2025, 1, 31)` (last day of month)
- `evoluir_anomes(202501, 12)` → `202601`
- `calcular_idade_anomes(202501, Date(1980,5,15))` → 44 (age at end of month)

### 6. Actuarial Calculations

**Probability functions:**
- `qx(idade, sexo, evento)` — Annual probability
- `qx_mensal()` / `qx_mensal_otimizado()` — Monthly conversion (optimized uses pre-calculated cache)

**Events:** `"Mortepqqcausa"` (death), `"Invalidez"` (disability), `"Ficarqqcausa"` (survival)

**Cost:** `obter_custo_assistencial(dict_custo, idade, ano_mes, sexo)`
**Contribution:** `Contribuicao(idade, VinculoDependente, salario)`

**Performance:** `criar_tabela_probabilidades_mensais()` creates global cache → O(1) lookups. Clear with `limpar_cache_probabilidades()`.

### 7. Post-Processing System (Cell 19.1)

Applied to `df_all_completo` after consolidation. Three steps in strict order:

**Step 1: `processar_conversao_pensionista!(df, dict_crescimento_beneficio, percentual_pensao=0.70)`**
- When titular dies, surviving spouse becomes pensioner/titular
- Salary = 70% of titular's last salary while alive, with monthly adjustments via `dict_crescimento_beneficio`
- ALL family members become pensioners; only spouse changes tipo_td "D"→"T"

**Step 2: `processar_dependentes_sem_titular!(df, idade_limite=21)`**
- Families with no living titular (after step 1): children < 21 become titular, >= 21 lose coverage

**Step 3: `remover_dependentes_orfaos!(df, idade_limite=24)`**
- Removes all records with `qtd_segurados = 0`

**Step 4: `zerar_uso_bloqueado!(df)`**
- Zeros `custo_mensal` and `contribuicao_mensal` for beneficiaries with `uso_bloq = "S"`

**Validation utilities:** `verificar_conversoes_pensionista(df)`, `verificar_orfaos_removidos(df_antes, df_depois)`

### 8. Results Export

**Vertical CSV** (Cells 23–24):
- One row per beneficiary per month, filtered to `qtd_segurados > 0`
- Columns configurable via `config_colunas` dict in Cell 23
- File: `Result/PROJECAO_COMPLETA_VERTICAL_<AnoMes1>.csv` (Brazilian CSV format)

**Consolidated Excel** (Cell 20):
- Tabs: "Geração Atual", "Geração Futura", "Consolidado Total"
- Four groups per tab: Titulares Ativos, Demais Titulares, Dependentes PRE, Dependentes NPR
- File: `Consolidado/Resumo_Completo.xlsx`

## Critical Status Fields

| Field | Value | Meaning |
|-------|-------|---------|
| `status_ativo` | 1 | Actively working: titular + "Ativo" + not yet retired |
| `status_ativo` | 0 | Retired, pensioner, or dependent |
| `qtd_segurados` | > 0 | Alive and in the plan |
| `qtd_segurados` | 0 | Exited (death, disability, withdrawal) |

**For replacement counts:** `tipo_td == "T" AND situacao_titular == "Ativo" AND status_ativo == 1`

**`status_ativo = 1` requires ALL three conditions:**
1. `tipo_td == "T"` (titular)
2. `situacao_titular == "Ativo"` (not "Aposentado"/"Pensionista")
3. `data_aposentadoria > current_date`

## Input Data Schema

**BD_SAUDE.csv / BD_SAUDE_FUTUROS.csv columns:**
- `Matricula` — Family ID; `Ordem` — Order within family
- `DtNascimento` — Birth date (dd/mm/yyyy); `Sexo` — M/F
- `Salario` — Current salary; `SalarioBPO` — Retirement benefit amount
- `DataApos` — Retirement date
- `TipoTD` — "T" (titular) or "D" (dependent)
- `VinculoDependente` — "Pre" (presumed) or "Npr" (non-presumed)
- `Vinculo` — Relationship ("Filho(a)", "Cônjuge", etc.)
- `SituacaoTitular` — "Ativo", "Aposentado", "Pensionista"

## Key DataFrames

- **`resultados_completos`** — Array of DataFrames (one per beneficiary, 240 rows each)
- **`df_all`** — Consolidated current generation (`Projecao = "Atual"`)
- **`df_all_futura`** — Consolidated future generation (`Projecao = "Futura"`)
- **`df_all_completo`** — Combined both generations, has `geracao` column

**Output columns include:** `AnoMes`, `matricula`, `idade`, `tipo_td`, `situacao_titular`, `vinculo_dependente`, `vinculo`, `status_ativo`, `qtd_segurados`, `salario_base`, `salario_ajustado`, `custo_mensal`, `contribuicao_mensal`, `plano`, `uso_bloq`, `cargo`

## Development Workflow

**Git:** Single `main` branch with regular commits. Commit messages mix English/Portuguese.

**Making Changes:**
1. Test with `TamanhoBancoSaude = 100` first
2. Run full projection to verify
3. Compare output against baseline in `Result/` and `Consolidado/`
4. Where to edit:
   - Core projection logic → `ProjecaodeMassa()` / `ProjecaodeMassaFutura()` in FUNCOES.jl
   - Replacement system → `reposicao_dinamica.jl`
   - Post-processing rules → `pos_processamento.jl`
   - Export formats → notebook cells 20–24

**Julia Reference:** Always consult [Julia docs](https://docs.julialang.org/en/v1/), [DataFrames.jl](https://dataframes.juliadata.org/stable/), [CSV.jl](https://csv.juliadata.org/stable/), [XLSX.jl](https://felipenoris.github.io/XLSX.jl/stable/)

## Important Constants

- `MaiorIdade = 24` — Max age for dependent children
- `MAX_IDADE_FILHO_DEPENDENTE = 25` — Max age for presumed dependent status
- `MESES_POR_ANO = 12`
- `PERIODOS_PROJECAO_PADRAO = 240`
- `SEPARADOR_LINHA = 9999999999.0` — Separator in horizontal exports

## Debugging

- **Debug mode:** Auto-enabled when `TamanhoBancoSaude <= 100`
- **Key variables:** `resultados_completos` (Cell 11), `df_all` (Cell 11.1), `dict_tit_ativos` (Cell 16), `relatorio_reposicao` (Cell 17), `df_all_futura` (Cell 18), `df_all_completo` (Cell 19)

```julia
# Count active titulars by month
grouped = groupby(filter(r -> r.tipo_td == "T" && r.situacao_titular == "Ativo" && r.status_ativo == 1, df_all), :AnoMes)
combine(grouped, nrow => :count)
```

## Troubleshooting

| Issue | Cause / Solution |
|-------|-----------------|
| Memory errors | Reduce `TamanhoBancoSaude`, close other apps |
| Wrong titular counts | Verify `status_ativo` checks all 3 conditions (FUNCOES.jl) |
| CSV too large | Adjust `config_colunas` in Cell 23; filter already removes `qtd_segurados == 0` |
| Kernel crash | Check for infinite loops, verify actuarial table covers ages 0–130 |
| Replacement mismatch | Check `MetasReposicao.xlsx` has 240 rows; verify `BD_SAUDE_FUTUROS.csv` has enough families |
