export const meta = {
  name: 'esteira-producao',
  description: 'Esteira de produção: Contexto -> Topologia -> Desenvolvimento -> Qualidade, com gates e ciclo de correção',
  whenToUse: 'Implementar uma tarefa de ponta a ponta num projeto. args: { tarefa: string, projeto: caminho absoluto, maxCiclos?: number (padrão 2) }',
  phases: [
    { title: 'Contexto', detail: 'valida objetivo, critérios de aceite e riscos' },
    { title: 'Topologia', detail: 'valida estrutura do projeto e monta o plano' },
    { title: 'Desenvolvimento', detail: 'implementa ou corrige apontamentos' },
    { title: 'Qualidade', detail: 'build, testes e revisão; aprova ou devolve' },
  ],
}

const input = typeof args === 'string' ? { tarefa: args } : (args || {})
if (!input.tarefa) throw new Error('Informe args.tarefa (e de preferência args.projeto com o caminho absoluto do projeto).')
const tarefa = input.tarefa
const projeto = input.projeto || 'o diretório de trabalho atual da sessão'
const maxCiclos = input.maxCiclos || 2

const VEREDITO = { type: 'string', enum: ['APROVADO', 'BLOQUEADO'] }

const CONTEXTO_SCHEMA = {
  type: 'object',
  properties: {
    veredito: VEREDITO,
    objetivo: { type: 'string' },
    criteriosAceite: { type: 'array', items: { type: 'string' } },
    foraDeEscopo: { type: 'array', items: { type: 'string' } },
    suposicoes: { type: 'array', items: { type: 'string' } },
    riscos: { type: 'array', items: { type: 'string' } },
    perguntas: { type: 'array', items: { type: 'string' }, description: 'Obrigatório quando BLOQUEADO' },
  },
  required: ['veredito', 'objetivo', 'criteriosAceite', 'perguntas'],
}

const TOPOLOGIA_SCHEMA = {
  type: 'object',
  properties: {
    veredito: VEREDITO,
    stack: { type: 'string' },
    convencoes: { type: 'array', items: { type: 'string' } },
    reutilizar: { type: 'array', items: { type: 'string' }, description: 'Componentes existentes a reaproveitar, com caminho' },
    plano: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          arquivo: { type: 'string' },
          acao: { type: 'string', enum: ['criar', 'alterar'] },
          descricao: { type: 'string' },
        },
        required: ['arquivo', 'acao', 'descricao'],
      },
    },
    comandos: {
      type: 'object',
      properties: {
        build: { type: 'string' },
        lint: { type: 'string' },
        testes: { type: 'string' },
      },
    },
    alertas: { type: 'array', items: { type: 'string' } },
    decisaoPendente: { type: 'string', description: 'Obrigatório quando BLOQUEADO' },
  },
  required: ['veredito', 'stack', 'plano', 'comandos'],
}

const DEV_SCHEMA = {
  type: 'object',
  properties: {
    arquivosAlterados: { type: 'array', items: { type: 'string' } },
    resumo: { type: 'string' },
    testesExecutados: { type: 'string', description: 'Comando e resultado, ou "não executado" com motivo' },
    respostasApontamentos: { type: 'array', items: { type: 'string' } },
    bloqueios: { type: 'array', items: { type: 'string' }, description: 'Somente impedimentos que tornam impossível entregar (plano errado, decisão arquitetural pendente). Vazio se a entrega foi feita.' },
    ressalvas: { type: 'array', items: { type: 'string' }, description: 'Limitações e incertezas da entrega (ex.: sem toolchain para compilar, premissas a confirmar). Não interrompem a esteira; vão para a Qualidade.' },
  },
  required: ['arquivosAlterados', 'resumo', 'bloqueios', 'ressalvas'],
}

const QA_SCHEMA = {
  type: 'object',
  properties: {
    veredito: { type: 'string', enum: ['APROVADO', 'REPROVADO'] },
    criterios: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          criterio: { type: 'string' },
          atendido: { type: 'boolean' },
          evidencia: { type: 'string' },
        },
        required: ['criterio', 'atendido', 'evidencia'],
      },
    },
    execucoes: { type: 'array', items: { type: 'string' }, description: 'Comando executado e resultado' },
    apontamentos: {
      type: 'array',
      items: {
        type: 'object',
        properties: {
          severidade: { type: 'string', enum: ['bloqueante', 'melhoria'] },
          arquivo: { type: 'string' },
          linha: { type: 'integer' },
          problema: { type: 'string' },
          correcao: { type: 'string' },
        },
        required: ['severidade', 'arquivo', 'problema', 'correcao'],
      },
    },
  },
  required: ['veredito', 'criterios', 'apontamentos'],
}

const bloco = (titulo, obj) => `## ${titulo}\n${JSON.stringify(obj, null, 2)}`

phase('Contexto')
const contexto = await agent(
  `Projeto: ${projeto}\n\n## Tarefa solicitada\n${tarefa}\n\nValide o contexto desta tarefa conforme suas instruções.`,
  { label: 'contexto', phase: 'Contexto', agentType: 'esteira-contexto', schema: CONTEXTO_SCHEMA },
)
if (!contexto) return { status: 'FALHA', etapa: 'Contexto', motivo: 'agente não retornou' }
if (contexto.veredito === 'BLOQUEADO') {
  log('Contexto BLOQUEADO — esteira interrompida aguardando respostas.')
  return { status: 'BLOQUEADO', etapa: 'Contexto', perguntas: contexto.perguntas, contexto }
}
log(`Contexto aprovado: ${contexto.criteriosAceite.length} critérios de aceite.`)

phase('Topologia')
const topologia = await agent(
  `Projeto: ${projeto}\n\n${bloco('Especificação validada', contexto)}\n\nValide a topologia/estrutura do projeto e monte o plano de implementação.`,
  { label: 'topologia', phase: 'Topologia', agentType: 'esteira-topologia', schema: TOPOLOGIA_SCHEMA },
)
if (!topologia) return { status: 'FALHA', etapa: 'Topologia', motivo: 'agente não retornou', contexto }
if (topologia.veredito === 'BLOQUEADO') {
  log('Topologia BLOQUEADA — decisão arquitetural pendente.')
  return { status: 'BLOQUEADO', etapa: 'Topologia', decisaoPendente: topologia.decisaoPendente, contexto, topologia }
}
log(`Plano aprovado: ${topologia.plano.length} arquivo(s) a criar/alterar.`)

const historico = []
let qa = null
for (let ciclo = 1; ciclo <= maxCiclos + 1; ciclo++) {
  const correcao = qa
    ? `\n\n## Ciclo de correção ${ciclo}\nA Qualidade REPROVOU a entrega anterior. Trate cada apontamento:\n${JSON.stringify(qa.apontamentos, null, 2)}`
    : ''
  const dev = await agent(
    `Projeto: ${projeto}\n\n${bloco('Especificação', contexto)}\n\n${bloco('Plano de topologia', topologia)}${correcao}\n\nImplemente conforme suas instruções.`,
    { label: `dev-ciclo-${ciclo}`, phase: 'Desenvolvimento', agentType: 'esteira-desenvolvedor', schema: DEV_SCHEMA },
  )
  if (!dev) return { status: 'FALHA', etapa: 'Desenvolvimento', ciclo, historico }
  if (dev.bloqueios.length) {
    log(`Desenvolvedor reportou bloqueio no ciclo ${ciclo}.`)
    return { status: 'BLOQUEADO', etapa: 'Desenvolvimento', ciclo, bloqueios: dev.bloqueios, historico: [...historico, { ciclo, dev }] }
  }

  qa = await agent(
    `Projeto: ${projeto}\n\n${bloco('Especificação', contexto)}\n\n${bloco('Comandos e convenções', { comandos: topologia.comandos, convencoes: topologia.convencoes, plano: topologia.plano })}\n\n${bloco('Entrega do desenvolvedor', dev)}\n\nVerifique a entrega conforme suas instruções.`,
    { label: `qa-ciclo-${ciclo}`, phase: 'Qualidade', agentType: 'esteira-qualidade', schema: QA_SCHEMA },
  )
  if (!qa) return { status: 'FALHA', etapa: 'Qualidade', ciclo, historico }
  historico.push({ ciclo, dev, qa })

  const bloqueantes = qa.apontamentos.filter(a => a.severidade === 'bloqueante').length
  log(`Ciclo ${ciclo}: Qualidade ${qa.veredito} (${bloqueantes} bloqueante(s)).`)
  if (qa.veredito === 'APROVADO') {
    return { status: 'APROVADO', ciclos: ciclo, contexto, topologia, entrega: dev, qualidade: qa }
  }
}

log(`Limite de ${maxCiclos} ciclo(s) de correção atingido sem aprovação.`)
return { status: 'REPROVADO', ciclos: historico.length, contexto, topologia, ultimaQualidade: qa, historico }
