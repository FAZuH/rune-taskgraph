# Task graph para OpenCode Rune

**Mira lo que hace el agente.** Task graph dibuja la jerarquía de subagentes de la sesión en pantalla, en vivo, como árbol o como grafo de tarjetas.

## Qué hace

- **Jerarquía en vivo.** La sesión principal y cada subagente que lanza, con el modelo, la tarea y el tiempo de cada uno.
- **Dos vistas.** Un árbol para leer la forma, un grafo de tarjetas para leer el trabajo; cambia sin perder el estado.
- **Sigue a la sesión.** Lee la sesión de la pestaña que estás mirando, así una segunda ventana muestra su propio grafo.
- **Actividad, no suposiciones.** Los estados salen de los mensajes y las llamadas a herramientas de la propia sesión; nada se deduce de los nombres.

## Instalar

1. Copia esta carpeta en la carpeta de plugins de Rune:
   - Windows: `%APPDATA%\rune-opencode\plugins\taskgraph`
2. Abre **Settings › Extensions › Plugins** y activa **Task graph**.
3. Recarga la app si el panel no aparece.

Requiere OpenCode Rune 1.13 o superior. El plugin trae los módulos `.js` que cargan Rune dev-1391 y posteriores, junto al árbol `.luau` que cargan las versiones anteriores.

## Privacidad

El grafo se construye con la sesión que la app ya tiene abierta. No se envía nada a ningún sitio y el plugin no guarda datos propios.

## Licencia

MIT. Ver [LICENSE](LICENSE).
