# Task graph — manual del plugin

La jerarquía de subagentes de la sesión en pantalla, en vivo, como árbol o como grafo de tarjetas.

- [Qué hace](#qué-hace)
- [Instalar](#instalar) · [Desinstalar](#desinstalar)
- [Compatibilidad](#compatibilidad)
- [Comandos y ajustes](#comandos-y-ajustes)
- [Cómo lee una sesión](#cómo-lee-una-sesión)
- [Módulos](#módulos)
- [Datos y privacidad](#datos-y-privacidad)
- [Problemas](#problemas)
- [Changelog](CHANGELOG.md)

## Qué hace

Una sesión que lanza subagentes es un árbol que el transcript no muestra. El plugin lee la sesión enrutada del servidor
de OpenCode y dibuja ese árbol en un panel **Tasks**:

- **Nodos.** La sesión principal y cada subagente debajo, con el agente, el nombre del modelo, la tarea y el tiempo.
- **Estados.** En marcha, esperando una herramienta, terminado y fallido, tomados de los mensajes y partes de la propia
  sesión.
- **Dos vistas.** Árbol para la forma del trabajo, tarjetas para el contenido de cada tarea.
- **Seguimiento.** Las tareas nuevas pueden entrar en vista, las ramas terminadas se pliegan y el panel puede abrirse
  solo cuando arranca un subagente.

Es una vista de solo lectura: nunca arranca, para ni edita una sesión.

## Instalar

1. Copia `taskgraph/` en `%APPDATA%\rune-opencode\plugins\taskgraph`, o pasa la carpeta padre con `--plugin-dir`
   para una prueba de desarrollo. Nunca las dos cosas a la vez.
2. Reinicia Rune si el panel no aparece y actívalo en **Settings › Extensions › Plugins › Task graph**.
3. Abre una sesión con subagentes. El panel vive en la región lateral; **Open task graph** en la paleta lo abre.

### Desinstalar

Desactívalo en **Settings › Extensions › Plugins** o borra la carpeta `taskgraph`. No guarda datos fuera del store del
plugin; desactivarlo deja ese store intacto.

## Compatibilidad

| Build | Qué carga | Notas |
| --- | --- | --- |
| Rune dev-1391 y posteriores | `init.js` y los módulos `.js` | El runtime de plugins es JavaScript (Psychoscript, CommonJS) |
| Rune 1.13 | `init.luau` y los módulos `.luau` | Contrato `1.13`; la misma UI, con un aviso de contrato |

Windows es la plataforma soportada. Usa solo APIs oficiales del host: `Sessions`, `Models`, el Store y `ui.*`.

## Comandos y ajustes

| Elemento | Id | Qué hace |
| --- | --- | --- |
| Open task graph | `taskgraph.open` | Abre el panel en la región lateral (`Ctrl+Alt+Shift+T`) |
| Task graph settings | `taskgraph.settings` | Salta a **Settings › Task graph** |
| Panel Tasks | `taskgraph.tasks` | El grafo, sin lanzador |
| Popover de detalle | `taskgraph.detail` | Un nodo: agente, modelo, prompt, estado y tiempos |

Ajustes:

- **Default view** — `tree` o `cards`.
- **Fold completed** — pliega las ramas cuyos subagentes terminaron.
- **Follow new tasks** — mantiene el nodo más nuevo en vista.
- **Open Tasks when a subagent starts** — abre el panel con el primer hijo.
- **Don't open on narrow windows** — no abrir solo cuando la ventana es pequeña.

## Cómo lee una sesión

El plugin pide al servidor de OpenCode la sesión enrutada y sus hijas, y agrupa mensajes y partes por sesión. Un hijo
es una sesión cuyo padre es el id de otra; el agente sale del mensaje que lo lanzó. El nombre del modelo sale de la
referencia de modelo de la sesión, resuelta con el catálogo de modelos de Rune; si el catálogo no lo lista, se muestra
su id. Los estados salen del último mensaje y sus partes: una parte sin terminar o una herramienta en marcha es **esperando**, un turno que sigue
produciendo mensajes es **en marcha**, un mensaje final del asistente es **terminado** y una parte de error o una
sesión marcada como fallida es **fallido**. Nada se deduce del nombre ni del texto de una tarea.

## Módulos

| Archivo | Papel |
| --- | --- |
| `init.js` / `init.luau` | Mitad de ventana: panel, página, comandos, ajustes, popover |
| `family.js` / `family.luau` | Lee el árbol de sesiones y sus mensajes |
| `hierarchy.js` / `hierarchy.luau` | Nodos, orden y estado de plegado |
| `graph.js` / `graph.luau` | Disposición del grafo de tarjetas |
| `view.js` / `view.luau` | Las dos vistas |
| `activity.js` / `activity.luau` | Actividad y tiempos por nodo |
| `model.js` / `model.luau` | Registros y normalización |
| `text.js` / `text.luau` | Ayudas de texto (títulos, previews, cortes por bytes) |

## Datos y privacidad

El grafo se construye con la sesión que la app ya tiene abierta. El plugin guarda solo sus ajustes (vista, plegado,
seguimiento, apertura automática) en el store de plugins de Rune. No escribe archivos, no guarda historial y no envía
nada a ningún sitio.

## Problemas

- **El panel está vacío.** La sesión no tiene subagentes todavía, o la pestaña es un borrador. Abre una sesión cuyo
  agente haya llamado a `task` y los nodos aparecen según arrancan.
- **No se abre solo.** Revisa **Open Tasks when a subagent starts** y, en ventana pequeña, **Don't open on narrow
  windows**.
- **Estado viejo tras actualizar.** Un plugin se carga al arrancar: dale a **Reload** en Settings › Extensions › Plugins.
- **Errores.** Menú del plugin (⋯) › **Inspect** para ver su log y su heap, como en cualquier plugin de Rune.

## Licencia

MIT. Ver [`../LICENSE`](../LICENSE).
