# SafariMRU

Ctrl+Tab no Safari em **ordem de uso recente**, com overlay de miniaturas, no estilo do Zen / Firefox.

Segure **Ctrl** e aperte **Tab** para avançar pela lista, **Shift+Tab** para voltar, e solte o Ctrl para trocar de aba. **Esc** fecha sem trocar, e um clique num card troca para aquela aba. Um toque rápido (Ctrl+Tab e soltar) alterna direto entre as duas últimas abas, sem mostrar o overlay.

O app também troca o **⌘T** por uma barra de comandos no estilo do Arc. Ela busca nas abas abertas de todas as janelas, sugere buscas do Google, abre URLs e tem atalhos por prefixo. Veja [Barra do ⌘T](#barra-do-t).

Projeto pessoal, sem App Store: você compila e roda no seu próprio Mac.

## Como funciona

São duas peças que trabalham juntas:

| Peça | O que faz |
| --- | --- |
| **Extensão** (Safari Web Extension, MV3, TypeScript) | É a única que enxerga as abas. Mantém a ordem de uso por janela, tira as miniaturas e envia tudo para o app. |
| **App de barra de menus** (Swift) | Intercepta o teclado, desenha o overlay nativo e troca de aba. |

```
Safari ──(eventos de abas)──▶ extensão ──(fetch 127.0.0.1:47823)──▶ app
                                                                     │
teclado ──(CGEventTap: Ctrl+Tab)───────────────────────────────────▶ app ──(AppleScript)──▶ Safari troca de aba
```

- **Teclado:** um `CGEventTap` no app engole Ctrl+Tab, Ctrl+Shift+Tab e Esc **só quando o Safari está em primeiro plano** e detecta quando o Ctrl é solto. Como acontece antes do Safari, funciona em qualquer lugar: Start Page, barra de endereço, PDFs e iframes.
- **Extensão → app:** o background da extensão faz `fetch` para um servidor HTTP mínimo do app, que só escuta em `127.0.0.1`. A cada mudança, ele envia a lista de abas, com título, URL e posição, além das miniaturas. As miniaturas são tiradas com `tabs.captureVisibleTab` quando a aba é ativada ou termina de carregar, e reduzidas para 320px.
- **App → Safari:** a troca é feita por AppleScript, pela posição da aba, conferindo a URL. Não depende de o processo da extensão estar ativo.
- **Vídeo em tela cheia:** o content script avisa quando a página entra em tela cheia (Fullscreen API). Se a aba atual estiver assim ao trocar, o app manda um Esc para o Safari, espera a extensão confirmar a saída da tela cheia (até 1,5s) e só então troca de aba, como no Zen. O Esc só é enviado quando a tela cheia foi confirmada.
- **Overlay:** um `NSPanel` em SwiftUI que não rouba o foco do Safari, com fundo de blur e centralizado na tela da janela do Safari.

### Modo sem o app (fallback)

Se o app não estiver rodando, ou ainda não tiver recebido dados da extensão, o Ctrl+Tab passa direto para a página. Aí o **content script** da extensão assume e mostra um overlay em HTML dentro da página, num Shadow DOM fechado. Esse modo exige o [remapeamento dos atalhos nativos](#remapear-os-atalhos-nativos-do-safari) e tem mais limitações (veja abaixo).

## Barra do ⌘T

Com o app rodando e com dados da extensão, o **⌘T** no Safari abre uma barra no topo da janela, em vez da aba nova.

| O que você digita | O que aparece |
| --- | --- |
| nada | as 5 abas usadas mais recentemente na janela, e **Nova aba** |
| texto | abas de **todas as janelas** com aquelas palavras no título ou na URL, páginas do **histórico do Safari**, a busca no Google e as sugestões do Google |
| algo como `apple.com` ou `localhost:3000` | **Abrir** a URL numa aba nova |
| `gh react` | busca no modo `gh` (veja abaixo) |

- **↑/↓** ou **⌃N/⌃P** mudam a seleção. **Enter** executa, **Esc** fecha e um clique numa linha executa essa linha.
- Escolher uma aba de outra janela traz aquela janela para a frente.
- **⌘T de novo**, com a barra aberta, abre a aba nova nativa do Safari, com o foco na barra de endereço.
- Sem o app, ou antes de a extensão mandar dados, o ⌘T funciona normalmente.

**Histórico:** o Safari não deixa extensões lerem o histórico. Por isso o app lê direto o `~/Library/Safari/History.db`, só para leitura e sem copiar nada. Para isso, ele precisa de **Acesso Total ao Disco**: Ajustes do Sistema → Privacidade e Segurança → Acesso Total ao Disco → **+** → `build/Build/Products/Debug/SafariMRU.app`. O menu do app mostra se o acesso está liberado e tem um atalho para esse ajuste. Sem a permissão, o ⌘T só não mostra o histórico. Digitar o nome de um site, como `railway`, coloca a página inicial dele em primeiro lugar. Páginas de resultado de busca e páginas já abertas em abas ficam de fora.

As sugestões mandam ao Google o que você digita, como faz qualquer barra de endereço. Elas não são pedidas para URLs nem dentro de um modo.

### Modos com prefixo

Os modos ficam em `~/Library/Application Support/SafariMRU/commands.json`. O app cria esse arquivo na primeira vez, e ele também abre pelo menu **Editar comandos do ⌘T…**:

```json
{
  "modes": {
    "gh": { "label": "GitHub", "url": "https://github.com/search?type=repositories&q=%s" },
    "yt": { "label": "YouTube", "url": "https://www.youtube.com/results?search_query=%s" }
  }
}
```

- `%s` é trocado pela busca, já codificada para URL.
- Digitar `gh foo` e dar Enter abre direto.
- Digitar só `gh` e dar Enter **trava o modo**: aparece um selo com o nome, e tudo o que você digitar depois vai para ele. Backspace com o campo vazio sai do modo.
- O arquivo é relido a cada ⌘T, então não precisa reiniciar o app.

## Requisitos

- macOS com uma versão recente do Safari.
- **Xcode completo** (não basta o Command Line Tools), ativo no `xcode-select`:
  ```bash
  sudo xcode-select -s /Applications/Xcode.app
  ```
- Node.js 22.18+ ou 23.6+ (o script de build é TypeScript rodado direto pelo Node).
- Um Apple ID adicionado no Xcode (Settings → Accounts). A conta gratuita basta. Veja [Assinatura](#assinatura).

## Instalação

```bash
git clone https://github.com/ArthurResendeC/safari-mru.git
cd safari-mru
npm install
echo SEU_TEAM_ID > .team-id   # veja "Assinatura"
npm run dev:safari
```

O `dev:safari` gera o JavaScript, compila com `xcodebuild` e abre o **SafariMRU.app**. Ele fica na barra de menus (ícone de pilha de retângulos), sem janela e sem ícone no Dock.

### 1. Ativar a extensão

1. Safari → Ajustes → Avançado → marque **Mostrar recursos para desenvolvedores web**.
2. Sem assinatura com Team ID: menu **Desenvolvedor → Permitir Extensões Não Assinadas**.
3. Safari → Ajustes → Extensões → ligue a **SafariMRU** e escolha **Permitir em Todos os Sites**. Sem essa permissão não há miniaturas.

### 2. Dar as permissões ao app

- **Acessibilidade**, para o event tap: o app pede ao abrir. Ligue o SafariMRU em Ajustes do Sistema → Privacidade e Segurança → Acessibilidade. O app percebe sozinho em até 2 segundos.
- **Automação**, para controlar o Safari: aceite o pedido "SafariMRU quer controlar o Safari". Se o Safari estava fechado quando o app abriu, o pedido aparece no primeiro Ctrl+Tab.

O menu do ícone mostra o estado de cada permissão e quantas abas e miniaturas o app recebeu da extensão. Se aparecer "sem dados ainda", troque de aba uma vez no Safari. Pelo menu também dá para ligar **Abrir ao iniciar sessão**.

As permissões ficam presas à assinatura do app. Com o certificado de desenvolvedor, elas sobrevivem aos rebuilds. Com a assinatura ad-hoc, o macOS pode pedir de novo a cada build.

### 3. Remapear os atalhos nativos do Safari

Recomendado, porque deixa o [modo sem o app](#modo-sem-o-app-fallback) funcionando. Com o app rodando e com dados, ele já intercepta o Ctrl+Tab antes do Safari.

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

O certificado vale um ano. Depois disso, basta recompilar. O projeto não usa nenhum recurso que exija perfil de provisionamento, então não existe o vencimento de 7 dias da conta gratuita.

Se o Xcode reclamar que o bundle id já está em uso por outro time, troque `br.com.arthurresende.SafariMRU` pelo seu em `xcode/SafariMRU/SafariMRU.xcodeproj/project.xcproj` e em `xcode/SafariMRU/SafariMRU/AppDelegate.swift`.

## Desenvolvimento

| Comando | O que faz |
| --- | --- |
| `npm run dev:safari` | Build do JS + `xcodebuild` + reabre o app. Use depois de cada mudança. |
| `npm run dev` | esbuild em modo watch + `tsc --noEmit --watch`. |
| `npm run build` | Só gera `extension/dist/`. |
| `npm run typecheck` | Checagem de tipos do TypeScript. |

O Safari não tem hot reload nem "carregar extensão descompactada": toda mudança pede um novo `npm run dev:safari`. Depois dele, recarregue a página.

**Debug:**
- Content script: Web Inspector da própria página (Cmd+Option+I).
- Background da extensão: menu Desenvolvedor → Web Extension Background Content → SafariMRU.
- App: `log stream --predicate 'subsystem == "SafariMRU"'`.
- Estado que o app recebeu da extensão: `curl http://127.0.0.1:47823/debug`.

### Estrutura

```
extension/
  manifest.json         # MV3; copiado para dist/
  build.ts              # esbuild → dist/background.js, dist/content.js
  src/
    background.ts       # ordem de uso, miniaturas, troca de aba
    native.ts           # envio do estado e das miniaturas para o app
    content.ts          # fallback: teclado + overlay dentro da página
    overlay.css         # embutido no content.js
    types.ts            # mensagens + shim browser/chrome
xcode/SafariMRU/
  SafariMRU/            # app de barra de menus (sem sandbox)
    main.swift          # entrada do agente (LSUIElement)
    AppDelegate.swift   # menu, permissões, abrir ao iniciar sessão
    KeyboardTap.swift   # CGEventTap: Ctrl+Tab, ⌘T, Esc, soltura do Ctrl
    Switcher.swift      # lógica da sessão (mesma semântica do content.ts) + TabActivator
    Overlay.swift       # NSPanel + SwiftUI
    CommandBar.swift    # barra do ⌘T: painel, linhas, sugestões, teclado
    CommandParse.swift  # lógica pura do ⌘T: prefixos, URLs, ranking de abas
    CommandConfig.swift # commands.json (modos com prefixo)
    SafariHistory.swift # leitura do History.db do Safari (SQLite, só leitura)
    StateServer.swift   # HTTP em 127.0.0.1:47823 (/state, /thumb, /ping, /debug)
    TabStore.swift      # estado das abas + miniaturas em memória
    SafariBridge.swift  # AppleScript para trocar de aba e abrir URLs
  SafariMRU Extension/  # appex que empacota a extensão (com sandbox)
dev-safari.sh           # build + assinatura + abrir o app
```

O projeto Xcode **referencia** os arquivos de `extension/dist/` um por um (`manifest.json`, `background.js`, `content.js`), sem copiá-los. Por isso o CSS vai embutido no `content.js`. Se precisar de um arquivo novo em `dist/`, ele tem que ser adicionado ao projeto Xcode.

## Limitações conhecidas

**Miniaturas**
- O Safari só deixa fotografar a aba visível. Por isso, cada aba só ganha miniatura depois de ser visitada.
- **Elas recomeçam vazias toda vez que o Safari abre.** As abas ganham IDs novos, e as miniaturas ficam só na memória do app. Guardá-las em disco está fora do escopo do projeto.
- São uma foto do momento da ativação ou do fim do carregamento. Mudanças posteriores na página não atualizam a miniatura.
- Sem miniatura, o card mostra a inicial do site.

**Ordem**
- É por janela: abas de outras janelas não aparecem.
- Se perde quando o Safari fecha, pelo mesmo motivo dos IDs. A lista recomeça pela ordem visual.

**Sincronização:** depois que o app abre, ele só recebe dados quando alguma aba muda. Até lá, o Ctrl+Tab cai no modo sem o app.

**No modo sem o app**, o atalho não funciona na Start Page, em abas vazias, em páginas internas do Safari, em PDFs, em `file://`, com o foco na barra de endereço ou dentro de um iframe. O overlay também cobre só a área da página, não a janela inteira.

## Roadmap

- [ ] Busca no overlay: digitar enquanto segura o Ctrl.
- [ ] Opção de lista global, misturando as abas de todas as janelas.
- [ ] Ajustes: delay para abrir o overlay, tamanho da miniatura.

## Alternativas prontas

TabBack / TabBack Lite, na App Store, resolve o mesmo problema, se você não quiser compilar nada.

## Licença

[MIT](LICENSE)
