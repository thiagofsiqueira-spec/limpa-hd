Quero que você crie um app nativo para macOS chamado **Limpa HD**: um analisador e limpador de disco para eu liberar espaço no meu MacBook com facilidade e segurança. Toda a interface deve estar em **português do Brasil**.

## Tecnologia
- **Swift + SwiftUI**, macOS 13 (Ventura) ou mais novo, rodando nativo em Apple Silicon.
- Projeto em **Swift Package Manager**, compilável pelo terminal (`swift build -c release`), sem depender de abrir o Xcode. Gere também um script `empacotar.sh` que monte um `Limpa HD.app` (Info.plist, ícone simples, assinatura ad-hoc com `codesign -s -`) e o coloque em `~/Applications` ou na pasta do projeto.
- Nenhuma dependência externa.
- Compile e rode de verdade para conferir: corrija todos os erros e avisos e teste com uma pasta de arquivos falsos criada por você (fotos, vídeos, PDFs, zips, arquivos duplicados e arquivos antigos).

## Janela principal
- **Cabeçalho** com o nome do app e a frase "Descubra o que ocupa espaço no seu disco e libere com segurança (tudo vai para a Lixeira)".
- **Barra superior**:
  - Um seletor de alvos: o disco "Macintosh HD" (espaço livre e total), a pasta do usuário, Downloads, Documentos, Imagens, Filmes, Mesa e outros volumes montados, como HDs externos.
  - Um botão **"Escolher pasta…"** (NSOpenPanel).
  - Um botão verde **"Analisar"** e um botão **"Cancelar"**.
- **Barra de status** embaixo, com o progresso ao vivo: quantidade de arquivos, tamanho somado e pasta atual.
- Ao abrir, o app **já começa a analisar** o disco principal automaticamente, e o resumo vai se preenchendo durante a análise (resultado parcial atualizado a cada ~250 ms).

## Abas
1. **Resumo**
   - Uma barra de uso do disco (usado/livre). Ela fica laranja acima de 75% de uso e vermelha acima de 90%, com o aviso "disco quase cheio".
   - Um gráfico de barras horizontais por categoria, mostrando tamanho, número de arquivos e porcentagem. **Clicar numa categoria abre a aba Arquivos filtrada por ela.**
   - Botões de atalho: Maiores arquivos, Arquivos com mais de 1 GB, Vídeos, Instaladores antigos (.dmg/.pkg), Pastas maiores, Procurar duplicados, Limpar temporários e Analisar Downloads.
2. **Arquivos (grandes, por tipo, antigos)**
   - Tabela (SwiftUI `Table`) com Nome, Tamanho, Tipo, Modificado em e Pasta. Ela é ordenável por coluna (padrão: maior primeiro), aceita seleção múltipla e precisa ser rápida com milhões de linhas.
   - Filtros: tipo; tamanho (>1 MB, 10 MB, 100 MB, 500 MB, 1 GB, 5 GB); idade ("sem mexer há" 3 meses, 6 meses, 1 ano, 2 anos, 5 anos); busca por nome; e filtro "só esta pasta" com um link para limpar o filtro.
   - Rodapé com o total da lista e o total selecionado.
3. **Pastas maiores**
   - As 500 pastas que mais ocupam espaço, mostrando tamanho, quantidade de arquivos e % da análise.
   - Filtro de profundidade: todas, só o 1º nível, até o 2º nível, até o 3º nível.
   - **Importante:** não repita a mesma pasta grande em vários níveis (ex.: Jogo › game › Data › Resources). Se uma subpasta tiver ≥90% do tamanho da pasta de cima já listada, esconda a subpasta e avise isso no rodapé.
   - Ações: ver os arquivos desta pasta e analisar só esta pasta.
4. **Duplicados**
   - Tamanho mínimo configurável (100 KB, 1 MB, 10 MB, 100 MB).
   - Algoritmo: agrupar por tamanho → hash dos primeiros 64 KB → hash completo (SHA-256 com CryptoKit), com progresso e cancelamento.
   - Resultado em grupos, mostrando "N cópias de X · dá para liberar Y", com checkboxes.
   - Botão **"Marcar cópias (manter 1 de cada)"**, que mantém o arquivo de caminho mais curto de cada grupo.
   - **Nunca permitir apagar todas as cópias de um grupo**: avise e ignore esse grupo.
5. **Lixo e temporários**
   - Locais com o tamanho calculado e um checkbox para cada um:
     - Lixeira (`~/.Trash`)
     - `~/Library/Caches`
     - Logs (`~/Library/Logs`)
     - Xcode DerivedData e Archives
     - Simuladores do iOS sem uso (sugira `xcrun simctl delete unavailable`)
     - Backups de iPhone/iPad (`~/Library/Application Support/MobileSync/Backup`): **só mostrar e abrir, nunca limpar automaticamente**
     - Caches do Chrome, Safari e Edge
     - Caches de npm, pip, Homebrew (`brew cleanup`) e Docker, se existirem
     - Downloads de anexos do Mail
   - Cada item tem uma frase explicando o que é e se é seguro limpar.
   - Botão "Limpar marcados", com confirmação. Arquivos em uso ou sem permissão são pulados, e no fim aparece quanto foi liberado.
   - Botões que abrem o "Armazenamento" dos Ajustes do Sistema e a janela de Acesso Total ao Disco.

## Ações (nas abas Arquivos, Pastas e Duplicados)
- Abrir; **Mostrar no Finder** (`NSWorkspace.activateFileViewerSelecting`); Quick Look (barra de espaço); **Mover para…** (outra pasta ou HD externo, renomeando se já existir); **Mover para a Lixeira** (`FileManager.trashItem`, nunca apagar direto); Copiar caminho; Exportar a lista em CSV (UTF-8, separador `;`).
- Menu de contexto com o clique direito e atalhos de teclado: ⌘⌫ move para a Lixeira, ⌘O abre, ⌘A seleciona tudo, ⌘C copia o caminho.
- Toda ação destrutiva pede confirmação antes. A confirmação mostra a quantidade, o tamanho total e os primeiros nomes. Depois da ação, o app atualiza os totais **sem precisar analisar de novo**.

## Categorias por extensão
Imagens (inclui .heic, .raw e .psd), Vídeos, Músicas e áudio, Documentos, PDFs, Compactados e imagens de disco (.zip, .dmg, .iso), Programas e instaladores (.app, .pkg, .dmg de instalador), Temporários e lixo (.tmp, .log, .cache, .crdownload), Sistema, apps e jogos (.dylib, .framework, .pak, .db, .sqlite, .json etc.) e Outros. Cada categoria tem uma cor própria no gráfico.

**Pacotes** (.app, .photoslibrary, bibliotecas do Fotos e do Music) devem aparecer como um item só, com o tamanho total, sem listar milhares de arquivos internos. Use `URLResourceKey.isPackageKey`.

## Análise (desempenho e correção no macOS)
- Use `FileManager.enumerator(at:includingPropertiesForKeys:options:)` com prefetch de `fileSizeKey`/`totalFileAllocatedSizeKey`, `contentModificationDateKey`, `isDirectoryKey`, `isSymbolicLinkKey` e `isPackageKey`, ou `fts`/`getattrlistbulk` se for bem mais rápido. Distribua o trabalho em várias threads (TaskGroup) e use o tamanho **alocado em disco**.
- Precisa aguentar mais de 2 milhões de arquivos com uso de memória razoável. Atualize a interface com throttling, nunca a cada arquivo.
- **Não contar nada duas vezes:**
  - Não siga symlinks.
  - Ao analisar "/", analise o volume de dados (`/System/Volumes/Data`) e pule `/System`, `/private/var/vm`, `/Volumes` e `/dev`.
  - Conte cada hard link uma vez só (pelo inode).
  - Arquivos que estão só no iCloud (dataless/`ubiquitous` não baixados) não ocupam disco e devem ser ignorados.
- Pastas sem permissão são puladas e contadas. No fim aparece "X pastas sem permissão foram puladas". Se faltar **Acesso Total ao Disco**, mostre um aviso amigável com um botão que abre `x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles`.
- Cancelamento deve responder na hora.

## Segurança (obrigatório)
- **Bloqueie** mover ou apagar qualquer coisa em `/System`, `/Library`, `/usr`, `/bin`, `/sbin`, `/private`, `/Applications` dos apps da Apple e na raiz do disco. Bloqueie também pastas que contenham a pasta do usuário ou `/Users`.
- Mostre um **aviso extra** para `~/Library`, `/Applications` e `Application Support`: "pode estragar apps; para remover um app, arraste-o para a Lixeira inteiro".
- Use sempre a Lixeira. A exceção é a aba de temporários, que deve deixar claro que ali a limpeza é definitiva.

## Visual
Visual limpo e moderno no padrão macOS: SF Symbols, modo claro e escuro, cantos arredondados nas barras e espaçamento confortável. A janela começa com cerca de 1200×800.

## Entregáveis
1. O código-fonte organizado (Models, Scanner, Views, Actions, Safety).
2. `empacotar.sh`, que gera o `Limpa HD.app`.
3. Um `LEIA-ME.md` curto, em português, explicando como compilar, como abrir o app pela primeira vez (botão direito → Abrir, por causa do Gatekeeper) e como dar Acesso Total ao Disco.
4. Ao terminar, me diga o que você testou de verdade e o que não testou.
