<p align="center">
  <img src="docs/icon.png" width="96" alt="Ícono de Susurro">
</p>

<h1 align="center">Susurro</h1>

<p align="center">
  Dictado por voz <b>100 % local</b> para Mac. Mantén <kbd>fn</kbd>, habla y suelta: el texto sale limpio donde está el cursor.<br>
  También escucha tus reuniones y las resume. Una alternativa libre y privada a Wispr Flow.
</p>

<p align="center">
  <img src="docs/inicio.jpg" width="760" alt="Pantalla de inicio de Susurro">
</p>

## Por qué Susurro

- **Privado de verdad.** La voz se convierte en texto con el reconocimiento de Apple que ya trae tu Mac, y la corrección la hace un modelo de IA pequeño (Gemma 4) que corre **dentro de la app**. Sin cuentas, sin servidores ni programas extra, y funciona sin internet.
- **Responde al instante.** La píldora aparece apenas presionas <kbd>fn</kbd> y el micrófono entrega audio en ~65 ms. Con audífonos Bluetooth usa el micrófono del Mac: así no tarda en activarse y tu música no baja de calidad.
- **Rápido.** Todo dictado pasa por la IA, y el texto llega ~0,3 s después de soltar <kbd>fn</kbd> en frases cortas y ~0,6 s cuando hay muletillas que quitar.
- **Liviano.** Susurro en sí usa ~0,5 GB; el modelo de IA se lee directo del disco y macOS puede liberarlo si lo necesita. Con la IA Medio cargada son ~5,1 GB en total, lo mismo que muestra Ajustes. <kbd>⌘Q</kbd> libera todo, y puedes hacer que la IA salga de la memoria sola tras unos minutos sin usarla. No arranca sola al encender el Mac.
- **Respeta tus palabras.** El modo *Mínimo* solo quita «eh», «mmm» y repeticiones y aplica tus autocorrecciones («a las 3, no, perdón, a las 4» → «a las 4»). No reescribe lo que dijiste, y las tildes las decide la voz, no la IA: «llego» nunca se convierte en «llegó».
- **Lista en un clic.** Al abrirla por primera vez, una guía te lleva por los permisos y descarga y configura la IA con un solo botón.
- **Para ir más allá.** Tres modos de IA medidos (Ligero, Medio, Pesado) o tu propia IA: un archivo .gguf, un enlace de Hugging Face, Ollama, LM Studio o una API (OpenAI, Groq, OpenRouter…).
- **Habla con tu IA.** Con un botón, Claude, Cursor, VS Code, LM Studio, Gemini CLI, Codex o cualquier app compatible con MCP pueden leer tus reuniones y dictados: *«revisa en Susurro mis reuniones de esta semana»*.

## Lo que hace

| | |
|---|---|
| **Dictado en cualquier app** | Mantén <kbd>fn</kbd> y habla. Doble toque de <kbd>fn</kbd> (o <kbd>fn</kbd>+<kbd>espacio</kbd>) para manos libres; <kbd>esc</kbd> cancela. |
| **Corrección con IA local** | Puntuación, «¿?», muletillas, tartamudeos y autocorrecciones. Modo *Completo* opcional que además pule y arma listas (con Medio o Pesado; Ligero corrige siempre lo mínimo). |
| **Píldora siempre visible** | Una cápsula pequeña abajo de la pantalla indica que Susurro está activa. Pasa el mouse para dictar con un clic o escuchar una reunión. Arrástrala para moverla (se queda donde la dejes) y se puede ocultar en Ajustes. |
| **Reuniones** | <kbd>⌥</kbd><kbd>M</kbd> o el botón de la píldora. Transcribe tu micrófono («Yo») y el audio de la llamada («Otros»: Zoom, Meet, Teams…). Mientras graba, la píldora muestra un punto rojo y una onda con lo que escucha. Al terminar: título, resumen, decisiones y tareas. |
| **Sin dónde pegar** | Si no hay un campo de texto, la píldora se abre en una tarjeta con lo que dijiste y un botón **Copiar**. Una barra muestra cuánto tiempo queda; con el mouse encima, espera. |
| **Conecta tu IA** | Servidor MCP de solo lectura: tu IA puede listar, buscar y leer tus reuniones y dictados. Un clic conecta todas las apps de IA que tengas. |
| **Diccionario que aprende** | Nombres y términos que debe escribir siempre igual, y reemplazos. Si corriges a mano una palabra recién dictada («next yes» → «Next.js»), Susurro te la propone con un clic; nunca agrega nada solo. |
| **Historial** | Todo lo que dictaste, agrupado por día. |
| **Estadísticas** | Palabras por día, tiempo ahorrado, velocidad al hablar, racha de días, a qué hora y en qué apps dictas, muletillas que quitó la IA y tus récords. Todo calculado en tu Mac. |

<p align="center">
  <img src="docs/reunion.jpg" width="49%" alt="Resumen de una reunión">
  <img src="docs/claude.jpg" width="49%" alt="Conecta tu IA">
</p>

<p align="center">
  <img src="docs/estadisticas.jpg" width="760" alt="Estadísticas: palabras por día, tiempo ahorrado y récords">
</p>

<p align="center">
  <img src="docs/pildora-menu.jpg" width="200" alt="Píldora con el mouse encima: Dictar y Escuchar reunión">
  <img src="docs/pildora.jpg" width="200" alt="Píldora mientras dictas">
  <img src="docs/pildora-manos-libres.jpg" width="200" alt="Píldora en manos libres">
  <img src="docs/pildora-reunion.jpg" width="200" alt="Píldora grabando una reunión: punto rojo y onda en vivo">
</p>

<p align="center">
  <img src="docs/tarjeta-copiar.jpg" width="420" alt="Sin dónde pegar: la píldora se abre en una tarjeta con el texto y Copiar">
</p>

## Requisitos

- Mac con Apple Silicon y **macOS 14.2 (Sonoma)** o posterior. En macOS 26 la voz usa el modelo nuevo de Apple, que acierta más; en macOS 14 y 15 usa el reconocedor clásico, también sin internet (activa el Dictado en *Ajustes del Sistema › Teclado*).
- ~5 GB libres para el modelo de IA Medio (se descarga desde la app, una sola vez). Ligero ocupa 2,8 GB.

## Descargar

Baja el `.dmg` de la [última versión](https://github.com/Kansoft4/susurro/releases/latest), ábrelo y arrastra Susurro a Aplicaciones. Como la app no está notarizada por Apple, la primera vez ve a *Ajustes del Sistema › Privacidad y seguridad* y pulsa **«Abrir de todos modos»**. Al abrirla, Susurro te guía paso a paso.

Desde la 1.6, Susurro te avisa con una notificación cuando hay una versión nueva y se actualiza con un clic (verifica que la descarga esté firmada como Susurro antes de instalarla). Se apaga en *Ajustes › General*.

<p align="center">
  <img src="docs/bienvenida.jpg" width="520" alt="Guía de inicio: un paso por pantalla, con paisajes y arte ASCII">
</p>

## Compilar desde el código

Solo necesitas las herramientas de línea de comandos de Xcode (`xcode-select --install`). El motor de IA (llama.cpp) se descarga solo la primera vez que compilas.

```bash
git clone https://github.com/Kansoft4/susurro.git
cd susurro
./scripts/create-signing-cert.sh   # opcional: firma local para que macOS recuerde los permisos
./scripts/build.sh --install       # compila y copia Susurro a /Applications
open /Applications/Susurro.app
```

La primera vez, la guía de Susurro te lleva paso a paso, una diapositiva a la vez. No avanza hasta que el paso esté listo:

1. **Micrófono**: das el permiso y ves las barras moverse cuando hablas.
2. **Tecla fn**: Accesibilidad, para notar la tecla <kbd>fn</kbd> y pegar el texto. La guía nota sola cuando lo activas y la tecla se ilumina al presionarla.
3. **IA**: eliges la IA (Ligero, Medio o Pesado; Apple Intelligence si tu Mac la tiene; o sin IA), el idioma de tu voz y cuánto corrige. Un clic descarga el modelo (verificado con sha256), que sigue bajando mientras pruebas. Puedes dejarlo para después.
4. **Pruébalo**: tu primer dictado, ahí mismo.

La **grabación de audio del sistema** la pide macOS la primera vez que escuchas una reunión. La guía se puede repasar desde *Ajustes › Guía de inicio*.

Recomendado: en *Ajustes del Sistema › Teclado*, pon «Presionar la tecla 🌐 para» en **No hacer nada**. Si usas Wispr Flow, ciérralo, porque ambos escuchan la tecla <kbd>fn</kbd>.

## Conecta tu IA

Abre **Conecta tu IA** y pulsa **Conectar con mis IA**. Susurro busca las apps de IA que tienes y se registra en cada una, sin tocar tus otras conexiones (guarda un respaldo la primera vez):

| App | Dónde se registra |
|---|---|
| Claude (escritorio) | `~/Library/Application Support/Claude/claude_desktop_config.json` |
| Claude Code | `claude mcp add -s user susurro -- /Applications/Susurro.app/Contents/MacOS/Susurro --mcp` |
| Cursor | `~/.cursor/mcp.json` |
| VS Code (Copilot, modo agente) | `~/Library/Application Support/Code/User/mcp.json` |
| Windsurf | `~/.codeium/windsurf/mcp_config.json` |
| LM Studio | `~/.lmstudio/mcp.json` |
| Gemini CLI | `~/.gemini/settings.json` |
| Codex (OpenAI) | `~/.codex/config.toml` |
| Cualquier otra app compatible con MCP | «Copiar configuración» y pégala en su lista de servidores MCP |

Después de conectar, cierra y abre la app (o abre una sesión nueva en la terminal). Si un archivo de configuración no se puede leer (por ejemplo, tiene comentarios), Susurro no lo toca y te sugiere copiar la configuración.

Herramientas que ve tu IA (todas de solo lectura):

| Herramienta | Qué hace |
|---|---|
| `list_meetings` | Reuniones recientes con título, fecha, duración y adelanto del resumen |
| `get_meeting` | Una reunión completa: resumen, decisiones, tareas y transcripción |
| `search` | Busca una palabra o frase en reuniones y dictados |
| `recent_dictations` | Lo último que dictaste |
| `usage_report` | Cómo te fue usando Susurro (si activaste el registro de uso) |

Ejemplos: *«Revisa en Susurro mis reuniones de esta semana y dime qué tareas quedaron pendientes»* · *«¿Qué decidimos sobre precios en mi última reunión?»*

> Susurro no envía nada por su cuenta. Cuando le pides algo a tu IA, ella lee aquí solo lo que necesita y ese texto viaja a ese servicio como cualquier mensaje tuyo.

## Modos de IA

En *Ajustes › Corrección con IA › Modelo* eliges cuánto quieres que la IA piense: **Ligero, Medio o Pesado** (o *Tu IA*). En *Más opciones de IA* comparas los tres y traes tu propio modelo. Medido con `scripts/pruebas-correccion.tsv` (24 dictados en español con muletillas, autocorrecciones e intentos de darle órdenes) en un MacBook Pro M5 de 24 GB:

| Modo | Modelo | Dictados bien corregidos | Tiempo por dictado | Memoria* | Descarga |
|---|---|---|---|---|---|
| Ligero | Gemma 4 E2B | 75 % | 0,34 s | ~3,0 GB | 2,8 GB |
| **Medio** (por defecto) | **Gemma 4 E4B** | **92 %** | **0,64 s** | **~5,1 GB** | **5,0 GB** |
| Pesado | Gemma 4 12B | 100 % | 1,72 s | ~8,2 GB | 7,1 GB |

\* Con el modelo cargado: lo de Susurro (0,3–1,5 GB) más el modelo, que se lee directo del disco. Son las mismas cifras de Ajustes.

También probados: Gemma 3 4B, el modelo de Susurro 1.4 (75 %, 0,57 s; si ya lo tienes, sigue funcionando), Qwen 3.5 2B (50 %) y LFM3 1.7B (29 %).

**Tu propia IA:**
- **Un archivo .gguf** de tu Mac (de LM Studio, Ollama o Hugging Face) o un **enlace de Hugging Face**: Susurro elige la versión Q4_K_M y la verifica con sha256.
- **Un servidor compatible con OpenAI**: Ollama, LM Studio, llama-server, Groq, OpenAI, OpenRouter, Mistral, Gemini… La clave se guarda en el Llavero de macOS. Con un servicio en la nube, Susurro te avisa antes: tus dictados y los resúmenes de reuniones salen de tu Mac.

## Rendimiento (MacBook M5, 24 GB)

| Momento | CPU | Memoria |
|---|---|---|
| Abierta, en reposo | ~0 % | ~5,1 GB con la IA Medio cargada: ~0,5 GB de Susurro y el resto es el modelo, leído del disco (30 MB sin IA) |
| Escuchando una reunión | ~10 % | +150 MB (voz de Apple) |
| IA en pausa (tras 5, 15 o 60 min sin usarla, opcional) | 0 % | ~0,1 GB |
| Cerrada con ⌘Q | 0 % | 0 |

## Privacidad

- Voz, texto, reuniones e historial se quedan en `~/Library/Application Support/Susurro/`.
- El micrófono solo se abre mientras mantienes <kbd>fn</kbd> o escuchas una reunión.
- El portapapeles vuelve a como estaba después de pegar, y el dictado se marca para que los gestores de portapapeles lo ignoren.
- **Registro de uso para pruebas** (apagado por defecto, *Ajustes › Tus datos*): guarda en `~/Library/Application Support/Susurro/Metricas` cada dictado con sus tiempos, el modelo que corrigió y si lo corregiste a mano, más reuniones, memoria y CPU. «Ver resumen» arma un informe de los últimos 7 días, y Claude puede leerlo con la herramienta `usage_report` («revisa cómo me fue con Susurro esta semana»); si lo apagas, deja de entregarlo. No sale de tu Mac.
- Para aprender de tus correcciones, Susurro relee **solo el campo donde pegó**, hasta que envías el mensaje (máximo 3 minutos) y en tu Mac; nunca lee campos de contraseña. Se desactiva en *Ajustes › Dictado › Aprender de tus correcciones*.

## Cómo funciona

```
fn ─► micrófono ─► SpeechAnalyzer de Apple (en el Mac) ─► Gemma 4 (llama.cpp, dentro de la app) ─► freno de cambios ─► pegar (~0,3–0,6 s)
```

| Archivo | Para qué |
|---|---|
| `FnKeyMonitor.swift` | Escucha la tecla fn en todo el sistema |
| `DictationController.swift` | Mantener, doble toque, manos libres y cancelar |
| `SpeechSession.swift` | Transcripción con la voz de Apple (SpeechAnalyzer en macOS 26, SFSpeechRecognizer en 14 y 15) |
| `LocalLLM.swift` / `ModelStore.swift` | Motor de IA integrado (llama.cpp + Metal), los modos Ligero/Medio/Pesado y tu propio .gguf |
| `RemoteLLM.swift` / `Secrets.swift` | Tu propia IA: servidores compatibles con OpenAI y la clave en el Llavero |
| `AdvancedAIView.swift` | El selector de modelo y Ajustes › Más opciones de IA |
| `LLMService.swift` / `Prompts.swift` | Corrección y resúmenes (motor integrado o Apple Intelligence) |
| `OnboardingView.swift` | La guía de inicio |
| `Microphone.swift` | Micrófono preparado con Core Audio (arranca en ~65 ms) y elección automática del micrófono del Mac |
| `MeetingController.swift` / `AudioCapture.swift` | Reuniones: micrófono + audio del sistema (process tap de Core Audio) |
| `MCPServer.swift` / `AIConnector.swift` | Servidor MCP y el botón para conectarlo con tus apps de IA |
| `HUD.swift` | La píldora flotante |
| `ResultCard.swift` | Si hay campo de texto donde pegar y, si no, la tarjeta con «Copiar» |
| `Stats.swift` / `StatsView.swift` | Las estadísticas (se guardan sin texto en `estadisticas.jsonl`) |
| `AutoDictionary.swift` | El diccionario que aprende de tus correcciones a mano |
| `*View.swift` | La interfaz |

## Desarrollo

```bash
./scripts/build.sh                                           # compila build.noindex/Susurro.app
build.noindex/Susurro.app/Contents/MacOS/Susurro --selftest voz.aiff  # voz → texto → corrección, con tiempos
build.noindex/Susurro.app/Contents/MacOS/Susurro --cleantest scripts/pruebas-correccion.tsv [--model otro.gguf] [--correction full] [--vocab]   # aciertos, tiempos y memoria (sin tu Diccionario, salvo con --vocab)
build.noindex/Susurro.app/Contents/MacOS/Susurro --cleantest scripts/pruebas-extra.tsv       # inglés y tildes que cambian el sentido
build.noindex/Susurro.app/Contents/MacOS/Susurro --transcribe audios/ --out crudo.tsv [--clean] [--correction light]   # audios de una carpeta → texto de la voz de Apple (y lo que haría la IA)
build.noindex/Susurro.app/Contents/MacOS/Susurro --summarytest transcripcion.txt
SUSURRO_LEGACY_SPEECH=1 build.noindex/Susurro.app/Contents/MacOS/Susurro --selftest voz.aiff   # la voz de macOS 14 y 15
build.noindex/Susurro.app/Contents/MacOS/Susurro --hud-demo          # la píldora en sus estados (--hud-demo card: la tarjeta de Copiar)
build.noindex/Susurro.app/Contents/MacOS/Susurro --hud-hit-test      # qué zona de la píldora recibe el mouse (el resto deja pasar los clics)
open -n --stdout /dev/stdout /Applications/Susurro.app --args --paste-target-test 10   # qué haría al pegar en la app de enfrente
build.noindex/Susurro.app/Contents/MacOS/Susurro --autodict-test     # qué correcciones a mano se vuelven sugerencias
build.noindex/Susurro.app/Contents/MacOS/Susurro --report 7          # resumen del registro de uso
./scripts/make-dmg.sh                                        # crea dist/Susurro-<versión>.dmg

# Datos de ejemplo para capturas o videos (no muestra tus dictados reales)
python3 scripts/make-demo-data.py /tmp/susurro-demo
SUSURRO_DATA_DIR=/tmp/susurro-demo SUSURRO_DEMO=1 build.noindex/Susurro.app/Contents/MacOS/Susurro
SUSURRO_DATA_DIR=/tmp/susurro-demo SUSURRO_DEMO=1 build.noindex/Susurro.app/Contents/MacOS/Susurro --screenshots capturas/   # cada pantalla en PNG (sin los datos de ejemplo no captura)
```

## Preguntas frecuentes

**¿Funciona en inglés?** Sí: en *Ajustes › Dictado › Idioma* elige English (US). La IA detecta el idioma de cada dictado y usa sus propias instrucciones en inglés («at 7, actually at 3» → «at 3»), así que puedes alternar sin cambiar nada. También hay español de España, México, Chile y Latinoamérica.

**¿Puedo usar otra IA?** Sí: en *Ajustes › Corrección con IA › Modelo* eliges Ligero, Medio, Pesado o *Tu IA*. Tu IA se configura en *Más opciones de IA*: un .gguf propio, un servidor (Ollama, LM Studio, una API) o Apple Intelligence (macOS 26). También puedes apagar la corrección.

**¿Funciona en macOS 14 o 15?** Sí, desde la 1.5. La voz usa el reconocedor clásico de Apple, sin internet, que acierta un poco menos que el de macOS 26; la IA corrige igual. Apple Intelligence solo existe en macOS 26.

**macOS me vuelve a pedir permisos cada vez que compilo.** Ejecuta `scripts/create-signing-cert.sh` una vez. Crea una firma local estable en tu llavero.

## Créditos

Susurro está inspirada en [Wispr Flow](https://wisprflow.ai) y en el proyecto abierto [VoiceInk](https://github.com/Beingpax/VoiceInk), pero no usa código de ninguno de los dos. Wispr Flow es una marca de sus dueños; Susurro no está afiliada a ellos. Usa el reconocimiento de voz de Apple, [llama.cpp](https://github.com/ggml-org/llama.cpp) (MIT) y los modelos [Gemma](https://ai.google.dev/gemma) de Google (Gemma 4, licencia Apache 2.0), que se descargan desde Hugging Face.

## Licencia

[MIT](LICENSE)

---

### In English

**Susurro** is a 100 % local voice-dictation app for macOS, an open alternative to Wispr Flow. Hold <kbd>fn</kbd>, speak, release, and clean text is pasted at your cursor. It uses Apple's on-device speech recognition plus a small LLM (Gemma 4 E4B by default; Light, Medium and Heavy modes measured on 24 Spanish dictations) that runs inside the app via llama.cpp, downloaded with one click on first launch. Power users can bring their own .gguf, a Hugging Face link, or any OpenAI-compatible server (Ollama, LM Studio, Groq, OpenAI…). It also transcribes meetings (your mic and system audio) and summarizes them, and it ships a read-only MCP server that connects with one click to Claude, Cursor, VS Code, Windsurf, LM Studio, Gemini CLI, Codex or any MCP-compatible app, so your AI can search your meetings and dictations. Requires Apple Silicon and macOS 14.2 or later (macOS 26 gets Apple's newer, more accurate speech model). Build with `./scripts/build.sh --install`.
