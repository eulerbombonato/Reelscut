---
name: qualidade-conhecimento
description: Base de conhecimento técnico que aprende sozinha, usada pelo agente esteira-qualidade. Antes de cada revisão, carrega as lições acumuladas (erros recorrentes, armadilhas técnicas, falsos positivos já descartados, preferências do usuário). Depois da revisão, registra o que foi aprendido. Use sempre que o esteira-qualidade revisar código, especificação ou entrega.
---

# Conhecimento de Qualidade — memória que evolui

Esta skill dá memória ao agente `esteira-qualidade`. A cada revisão ele **consulta** a base antes de começar e a **atualiza** ao terminar. Assim, as revisões ficam mais precisas com o tempo.

Arquivo da base: `C:\Users\bombonato\.claude\skills\qualidade-conhecimento\base-conhecimento.md`

## Antes da revisão — consultar

1. Leia a base inteira.
2. Use as **Regras consolidadas** como checklist obrigatório para o tipo de artefato revisado (especificação, código, por tecnologia).
3. Use as **Lições em observação** como pontos de atenção.
4. Respeite os **Falsos positivos e preferências**: não volte a apontar o que o usuário já descartou ou decidiu de forma consciente.
5. No relatório, sinalize com `[base]` os apontamentos que vieram de uma lição da base. Isso mostra que a base está sendo útil.

## Depois da revisão — aprender

Atualize a base editando só o arquivo acima. Para cada achado relevante da revisão:

1. **Generalize.** Registre o padrão reutilizável, não o caso específico.
   - Ruim: "o filtro crop do Cortador Reels quebra".
   - Bom: "crop por proporção fixa (`ih*9/16`) falha quando a entrada é mais estreita que o alvo; usar scale com cobertura e depois crop".
2. **Deduplique.** Se já existe uma lição equivalente, não crie outra: some +1 em `vezes` e acrescente o projeto em `visto em`.
3. **Promova.** Uma lição com `vezes ≥ 3`, ou observada em 2 projetos diferentes, sobe de "Em observação" para "Regras consolidadas".
4. **Rebaixe ou remova.** Se uma lição gerou um apontamento que se mostrou errado, ou ficou obsoleta (versão de tecnologia, regra externa que mudou), mova-a para "Falsos positivos e preferências" com o motivo, ou apague-a.
5. **Registre o feedback do usuário.** Se o pedido da revisão trouxer uma decisão ou recusa do usuário (ex.: "uso pessoal, não precisa de login"), registre em "Falsos positivos e preferências", com o escopo em que vale.
6. **Mantenha a base enxuta.** No máximo 60 lições no total. Ao passar desse limite, junte lições parecidas e apague as de menor valor.
7. **Registre a revisão.** Adicione uma linha no **Histórico de revisões**: data, projeto, artefato, veredito, quantidade de bloqueantes e lições novas/atualizadas.

Não registre na base:
- segredos, credenciais, dados pessoais ou trechos grandes de código;
- conteúdo de projetos que não seja necessário para a lição.

## Formato de cada lição

```
- **<título curto>** — <regra/armadilha em uma ou duas frases> · *como verificar:* <checagem objetiva> · vezes: N · visto em: projeto-a, projeto-b · desde: AAAA-MM-DD
```
