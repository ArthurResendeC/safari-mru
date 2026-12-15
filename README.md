# SafariMRU

Ctrl+Tab no Safari em **ordem de uso recente**, com overlay de miniaturas, no estilo do Zen / Firefox.

Segure **Ctrl** e aperte **Tab** para avançar pela lista, **Shift+Tab** para voltar, e solte o Ctrl para trocar de aba. Um toque rápido (Ctrl+Tab e soltar) alterna direto entre as duas últimas abas, sem mostrar o overlay.

Projeto pessoal, sem App Store: você compila e roda no seu próprio Mac.

## Como funciona

O Safari reserva o Ctrl+Tab para "Mostrar Próxima Aba", e extensões não conseguem sobrescrever esse atalho. O contorno é **remapear os atalhos nativos do Safari** para outra combinação. Feito isso, o Ctrl+Tab chega à página e a extensão captura a tecla.

- **`background`** (service worker): mantém a lista de abas por ordem de uso, separada por janela e salva em `storage.session`. Também tira uma miniatura da aba quando ela é ativada e quando a página termina de carregar (`tabs.captureVisibleTab`, reduzida para 320px).
- **`content script`**: captura Ctrl+Tab, Ctrl+Shift+Tab, Esc e a soltura do Ctrl, pede a lista ao background e desenha o overlay dentro de um Shadow DOM fechado, para o CSS da página não interferir.

É uma Safari Web Extension (Manifest V3) em TypeScript, empacotada num app macOS mínimo gerado pelo Xcode, que é como o Safari exige.

## Requisitos

- macOS com uma versão recente do Safari.
- **Xcode completo** (não basta o Command Line Tools), ativo no `xcode-select`:
  ```bash
  sudo xcode-select -s /Applications/Xcode.app
  ```
- Node.js 22.18+ ou 23.6+ (o script de build é TypeScript rodado direto pelo Node).
- Recomendado: um Apple ID adicionado no Xcode (Settings → Accounts). A conta gratuita basta. Veja [Assinatura](#assinatura).

## Instalação

```bash
git clone https://github.com/ArthurResendeC/safari-mru.git
cd safari-mru
npm install
echo SEU_TEAM_ID > .team-id   # opcional, veja "Assinatura"
npm run dev:safari
```

O `dev:safari` gera o JavaScript, compila o app com `xcodebuild` e abre o **SafariMRU.app**. O app só precisa ser aberto uma vez para registrar a extensão.

### 1. Ativar a extensão

1. Safari → Ajustes → Avançado → marque **Mostrar recursos para desenvolvedores web**.
2. Sem assinatura com Team ID: menu **Desenvolvedor → Permitir Extensões Não Assinadas**.
3. Safari → Ajustes → Extensões → ligue a **SafariMRU** e escolha **Permitir em Todos os Sites**. Sem essa permissão não há miniaturas.

### 2. Remapear os atalhos nativos do Safari

Esse passo é obrigatório. Sem ele, o Safari consome o Ctrl+Tab antes da extensão.

1. Ajustes do Sistema → Teclado → Atalhos de Teclado → **Atalhos de Apps** → **+** → aplicativo **Safari**.
2. Adicione **os dois** itens, com o nome **exatamente** como aparece no menu **Janela** do Safari (no seu idioma, com acentos):

   | Item de menu | Atalho nativo | Sugestão de novo atalho |
   | --- | --- | --- |
   | Mostrar Próxima Aba | ⌃⇥ | ⌃⌥⌘] |
   | Mostrar Aba Anterior | ⌃⇧⇥ | ⌃⌥⌘[ |

   Em inglês, os itens são *Show Next Tab* e *Show Previous Tab*. Não use atalhos com Tab: eles costumam não funcionar em itens de menu.
3. Feche o Safari com **Cmd+Q** e abra de novo.
4. Confira no menu Janela: os novos atalhos têm que aparecer ao lado dos dois itens. Se ainda aparecer ⌃⇥, o nome não bateu.

## Assinatura

O Safari só carrega extensões sem assinatura com a opção **Permitir Extensões Não Assinadas**, e ela é desligada **toda vez que o Safari reinicia**. Para não depender dela, assine com um certificado de desenvolvedor:

1. Xcode → Settings → Accounts → **+** → Apple ID. A conta gratuita cria um "Personal Team".
2. Descubra o seu Team ID:
   ```bash
   defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier | grep teamID
   ```
3. Salve-o em `.team-id` (já está no `.gitignore`) ou exporte `SAFARI_MRU_TEAM`.
4. Rode `npm run dev:safari`. O Xcode cria o certificado "Apple Development" automaticamente.

O certificado vale um ano. Depois disso, basta recompilar.

Se o Xcode reclamar que o bundle id já está em uso por outro time, troque `br.com.arthurresende.SafariMRU` pelo seu em `xcode/SafariMRU/SafariMRU.xcodeproj/project.xcproj` e em `xcode/SafariMRU/SafariMRU/ViewController.swift`.

## Desenvolvimento

| Comando | O que faz |
| --- | --- |
| `npm run dev:safari` | Build do JS + `xcodebuild` + reabre o app. Use depois de cada mudança. |
| `npm run dev` | esbuild em modo watch + `tsc --noEmit --watch`. |
| `npm run build` | Só gera `extension/dist/`. |
| `npm run typecheck` | Checagem de tipos. |

O Safari não tem hot reload nem "carregar extensão descompactada": toda mudança pede um novo `npm run dev:safari`. Depois dele, recarregue a página.

**Debug:**
- Content script: Web Inspector da própria página (Cmd+Option+I).
- Background: menu Desenvolvedor → Web Extension Background Content → SafariMRU.

### Estrutura

```
extension/
  manifest.json       # MV3; copiado para dist/
  build.ts            # esbuild → dist/background.js, dist/content.js
  src/
    background.ts     # ordem de uso, miniaturas, troca de aba
    content.ts        # teclado + overlay
    overlay.css       # embutido no content.js
    types.ts          # mensagens + shim browser/chrome
xcode/SafariMRU/      # app container gerado pelo safari-web-extension-converter
dev-safari.sh         # build + assinatura + abrir o app
```

O projeto Xcode **referencia** os arquivos de `extension/dist/` um por um (`manifest.json`, `background.js`, `content.js`), sem copiá-los. Por isso o CSS vai embutido no `content.js`. Se precisar de um arquivo novo em `dist/`, ele tem que ser adicionado ao projeto Xcode.

## Limitações conhecidas

**Onde o atalho não funciona.** Como o atalho nativo foi remapeado, nesses casos o Ctrl+Tab não faz nada. Use o atalho que você definiu para "Mostrar Próxima Aba".
- Start Page, aba vazia, páginas internas do Safari, PDFs e `file://`: content scripts não rodam nelas.
- Foco na barra de endereço: a tecla vai para o Safari, não para a página.
- Foco dentro de um iframe, como um vídeo incorporado ou alguns editores. O script só roda no frame principal.
- Sites sem permissão para a extensão, e janelas privadas se ela não estiver liberada nelas.

**Miniaturas**
- Só existem para abas visitadas depois que a extensão começou a rodar.
- Ficam em memória e somem quando o Safari encerra o service worker por inatividade. Nesse caso, o card mostra a inicial do site.
- São uma foto do momento da ativação ou do fim do carregamento. Mudanças posteriores na página não atualizam a miniatura.
- Sites com CSP que bloqueia imagens `data:` mostram a inicial no lugar da miniatura.

**Ordem**
- É por janela: abas de outras janelas não aparecem.
- Se perde quando o Safari fecha, porque as abas ganham IDs novos. A lista recomeça pela ordem visual.

**Visual:** o overlay é desenhado dentro da página, então cobre só a área do site, não a janela inteira.

## Roadmap

- [ ] Persistir miniaturas em `storage.local`, para sobreviverem ao reinício do service worker.
- [ ] Reconstruir a ordem depois de reiniciar o Safari, usando a URL das abas.
- [ ] Rodar em todos os frames, para funcionar com o foco dentro de iframes.
- [ ] Busca no overlay: digitar enquanto segura o Ctrl.
- [ ] **Parte nativa em Swift:** um `CGEventTap` no app container intercepta o Ctrl+Tab só quando o Safari está em primeiro plano, e o overlay vira um `NSPanel`. Isso dispensa o remapeamento de atalhos e funciona em qualquer página, inclusive na barra de endereço e na Start Page.

## Alternativas prontas

TabBack / TabBack Lite, na App Store, resolve o mesmo problema, se você não quiser compilar nada.

## Licença

[MIT](LICENSE)
