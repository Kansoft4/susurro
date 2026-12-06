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

- **Privado de verdad.** La voz se convierte en texto con el modelo de Apple que ya trae tu Mac, y la corrección la hace un modelo de IA pequeño que corre en tu Mac (Gemma 3 4B vía Ollama). Sin cuentas ni servidores, y funciona sin internet.
- **Rápido.** El texto llega ~0,15 s después de soltar <kbd>fn</kbd> cuando no hay nada que corregir, y ~1,2 s cuando la IA quita muletillas.
- **Liviano.** La app usa ~30 MB. El modelo de IA ocupa 2,3 GB mientras Susurro está abierta, y <kbd>⌘Q</kbd> libera todo al instante. No arranca sola al encender el Mac.
- **Respeta tus palabras.** La corrección *ligera* solo quita «eh», «mmm» y repeticiones y aplica tus autocorrecciones («a las 3, no, perdón, a las 4» → «a las 4»). No reescribe lo que dijiste.
- **Habla con Claude.** Con un botón, Claude puede leer tus reuniones y dictados: *«revisa en Susurro mis reuniones de esta semana»*.

## Lo que hace

| | |
|---|---|
| **Dictado en cualquier app** | Mantén <kbd>fn</kbd> y habla. Doble toque de <kbd>fn</kbd> (o <kbd>fn</kbd>+<kbd>espacio</kbd>) para manos libres; <kbd>esc</kbd> cancela. |
| **Corrección con IA local** | Puntuación, «¿?», muletillas, tartamudeos y autocorrecciones. Modo *Completa* opcional que además pule y arma listas. |
| **Píldora siempre visible** | Una cápsula pequeña abajo de la pantalla indica que Susurro está activa. Pasa el mouse para dictar con un clic o escuchar una reunión. Se puede ocultar en Ajustes. |
| **Reuniones** | <kbd>⌥</kbd><kbd>M</kbd> o el botón de la píldora. Transcribe tu micrófono («Yo») y el audio de la llamada («Otros»: Zoom, Meet, Teams…). Al terminar: título, resumen, decisiones y tareas. |
| **Claude** | Servidor MCP de solo lectura: Claude puede listar, buscar y leer tus reuniones y dictados. |
| **Diccionario** | Nombres y términos que debe escribir siempre igual, y reemplazos. |
| **Historial** | Todo lo que dictaste, agrupado por día, con estadísticas de palabras y tiempo ahorrado. |

<p align="center">
  <img src="docs/reunion.jpg" width="49%" alt="Resumen de una reunión">
  <img src="docs/claude.jpg" width="49%" alt="Conectar con Claude">
</p>

<p align="center">
  <img src="docs/pildora-menu.jpg" width="240" alt="Píldora con el mouse encima: Dictar y Escuchar reunión">
  <img src="docs/pildora.jpg" width="240" alt="Píldora mientras dictas">
  <img src="docs/pildora-manos-libres.jpg" width="240" alt="Píldora en manos libres">
</p>

## Requisitos

- Mac con Apple Silicon y **macOS 26 (Tahoe)** o posterior.
- [Ollama](https://ollama.com) y el modelo `gemma3:4b` (3,4 GB en disco).
- Herramientas de línea de comandos de Xcode (`xcode-select --install`). No necesitas Xcode completo.

## Instalación

```bash
git clone https://github.com/Kansoft4/susurro.git
cd susurro
ollama pull gemma3:4b
./scripts/create-signing-cert.sh   # opcional: firma local para que macOS recuerde los permisos
./scripts/build.sh --install       # compila y copia Susurro a /Applications
open /Applications/Susurro.app
```

La primera vez, macOS te pide:

1. **Micrófono**: para escucharte.
2. **Accesibilidad**: para la tecla <kbd>fn</kbd> y para pegar el texto.
3. **Grabación de audio del sistema**: solo la primera vez que escuchas una reunión.

Recomendado: en *Ajustes del Sistema › Teclado*, pon «Al presionar la tecla 🌐» en **No hacer nada**. Si usas Wispr Flow, ciérralo, porque ambos escuchan la tecla <kbd>fn</kbd>.

## Conectar con Claude

Abre la pestaña **Claude** y pulsa **Conectar con Claude**. Susurro se registra en:

- **Claude (app de escritorio)**: agrega `susurro` a `claude_desktop_config.json` sin tocar tus otras conexiones y guarda un respaldo. Después cierra y abre Claude.
- **Claude Code**: ejecuta `claude mcp add -s user susurro -- /Applications/Susurro.app/Contents/MacOS/Susurro --mcp`.

Herramientas que ve Claude (todas de solo lectura):

| Herramienta | Qué hace |
|---|---|
| `list_meetings` | Reuniones recientes con título, fecha, duración y adelanto del resumen |
| `get_meeting` | Una reunión completa: resumen, decisiones, tareas y transcripción |
| `search` | Busca una palabra o frase en reuniones y dictados |
| `recent_dictations` | Lo último que dictaste |

Ejemplos: *«Revisa en Susurro mis reuniones de esta semana y dime qué tareas quedaron pendientes»* · *«¿Qué decidimos sobre precios en mi última reunión?»*

> Susurro no envía nada por su cuenta. Cuando le pides algo a Claude, Claude lee aquí solo lo que necesita y ese texto viaja a Claude como cualquier mensaje tuyo.

## Rendimiento (MacBook M5, 24 GB)

| Momento | CPU | Memoria |
|---|---|---|
| Abierta, en reposo | ~0 % | 30 MB de la app + 2,3 GB del modelo |
| Escuchando una reunión | ~10 % | +150 MB (voz de Apple) |
| Cerrada con ⌘Q | 0 % | 0 |

Comparación de modelos para corregir dictados en español (`scripts/bench.py`):

| Modelo | Dictados bien corregidos | Tiempo por frase | Memoria |
|---|---|---|---|
| **Gemma 3 4B** (por defecto) | 13/16 | ~0,9 s | 2,3 GB |
| Qwen 3.5 2B | 5/12 | ~0,5 s | 3,6 GB |
| Ministral 3 3B | 3/12 | ~0,6 s | 0,9 GB |

## Privacidad

- Voz, texto, reuniones e historial se quedan en `~/Library/Application Support/Susurro/`.
- El micrófono solo se abre mientras mantienes <kbd>fn</kbd> o escuchas una reunión.
- El portapapeles vuelve a como estaba después de pegar, y el dictado se marca para que los gestores de portapapeles lo ignoren.

## Cómo funciona

```
fn ─► micrófono ─► SpeechAnalyzer de Apple (en el Mac) ─► ¿hace falta corregir?
                                                       ├─ no ─► pegar (~0,15 s)
                                                       └─ sí ─► Gemma 3 4B en Ollama ─► freno de cambios ─► pegar (~1,2 s)
```

| Archivo | Para qué |
|---|---|
| `FnKeyMonitor.swift` | Escucha la tecla fn en todo el sistema |
| `DictationController.swift` | Mantener, doble toque, manos libres y cancelar |
| `SpeechSession.swift` | Transcripción con el modelo de voz de Apple |
| `LLMService.swift` / `Prompts.swift` | Corrección y resúmenes con Ollama o Apple Intelligence |
| `MeetingController.swift` / `AudioCapture.swift` | Micrófono + audio del sistema (process tap de Core Audio) |
| `MCPServer.swift` / `ClaudeConnector.swift` | Servidor para Claude y el botón para conectarlo |
| `HUD.swift` | La píldora flotante |
| `*View.swift` | La interfaz |

## Desarrollo

```bash
./scripts/build.sh                                           # compila build/Susurro.app
build/Susurro.app/Contents/MacOS/Susurro --selftest voz.aiff  # voz → texto → corrección, con tiempos
build/Susurro.app/Contents/MacOS/Susurro --cleantest frases.txt
build/Susurro.app/Contents/MacOS/Susurro --summarytest transcripcion.txt
build/Susurro.app/Contents/MacOS/Susurro --hud-demo          # la píldora en sus estados
python3 scripts/bench.py resultados.json gemma3:4b otro:modelo

# Datos de ejemplo para capturas o videos (no muestra tus dictados reales)
python3 scripts/make-demo-data.py /tmp/susurro-demo
SUSURRO_DATA_DIR=/tmp/susurro-demo SUSURRO_DEMO=1 build/Susurro.app/Contents/MacOS/Susurro
```

## Preguntas frecuentes

**¿Funciona en inglés?** Sí: en *Ajustes › Idioma* elige English (US). También hay español de España, México, Chile y Latinoamérica.

**¿Puedo usar otro modelo?** Sí: cualquier modelo de Ollama en *Ajustes › Modelo*, o Apple Intelligence si lo tienes activado.

**macOS me vuelve a pedir permisos cada vez que compilo.** Ejecuta `scripts/create-signing-cert.sh` una vez. Crea una firma local estable en tu llavero.

## Créditos

Susurro está inspirada en [Wispr Flow](https://wisprflow.ai) y en el proyecto abierto [VoiceInk](https://github.com/Beingpax/VoiceInk), pero no usa código de ninguno de los dos. Wispr Flow es una marca de sus dueños; Susurro no está afiliada a ellos. Usa el reconocimiento de voz de Apple, [Ollama](https://ollama.com) y el modelo [Gemma](https://ai.google.dev/gemma) de Google, este último bajo sus propios términos de uso.

## Licencia

[MIT](LICENSE)

---

### In English

**Susurro** is a 100 % local voice-dictation app for macOS, an open alternative to Wispr Flow. Hold <kbd>fn</kbd>, speak, release, and clean text is pasted at your cursor. It uses Apple's on-device speech model plus a small local LLM (Gemma 3 4B via Ollama) for light cleanup. It also transcribes meetings (your mic and system audio) and summarizes them, and it ships a read-only MCP server so Claude can search your meetings and dictations. Requires Apple Silicon and macOS 26. Build with `./scripts/build.sh --install`.
