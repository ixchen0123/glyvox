import type { Messages } from "./types";

// Spanish (neutral). App labels follow the app's es catalog (src/data/app.ts).
export const es: Messages = {
  gap: " ",
  layout: { skip: "Ir al contenido", rss: "Versiones de Glyvox" },
  header: {
    guides: "Guías",
    support: "Ayuda",
    changelog: "Novedades",
    home: "Inicio de Glyvox",
    nav: "Navegación principal",
    github: "Glyvox en GitHub",
    source: "Código en GitHub",
    get: "Obtener Glyvox",
    menu: "Menú",
    language: "Idioma",
  },
  footer: {
    nav: "Pie de página",
    build: "Instrucciones de compilación",
    guides: "Guías",
    support: "Ayuda",
    feedback: "Comentarios",
    changelog: "Novedades",
    rss: "RSS",
    privacy: "Privacidad",
    license: "Licencia",
  },
  analytics: {
    title: "Analítica web opcional",
    body: "Ayúdanos a entender las visitas y qué funciones interesan. Sin grabaciones ni texto escrito.",
    privacy: "Detalles de privacidad",
    decline: "Rechazar",
    allow: "Permitir analítica",
  },
  home: {
    title: "Glyvox | Dictado y transcripción en tu Mac",
    description:
      "Dictado de código abierto para Mac: habla en cualquier app, mezcla términos en inglés y transcribe grabaciones. En tu Mac o con tu propio proveedor.",
    headline: ["Habla en cualquier app."],
    headlineGap: " ",
    lede: "Mantén un atajo, habla y el texto limpio aparece en tu cursor, procesado en tu Mac o con tu propio proveedor.",
    get: "Descargar para Mac",
    source: "Ver el código",
    requirements: "macOS 15+ con Apple silicon",
    guidesTitle: "Guías de configuración",
    featuresTitle: "Lo que Glyvox hace por ti",
    faqTitle: "Preguntas",
    faq: {
      free: [
        "¿Glyvox es gratis?",
        [
          "Sí. Glyvox es gratis y de código abierto con licencia GPL-3.0, sin edición de pago ni cuenta. Los modelos locales no cuestan nada. Si eliges un proveedor en la nube, cobra a tu propia clave de API lo que le envíes. Consulta ",
          {
            link: "downloadGuide",
            text: "en qué se diferencian la descarga y la versión compilada",
          },
          ".",
        ],
      ],
      macs: [
        "¿En qué Macs funciona?",
        [
          "En Macs con Apple silicon y macOS 15 o posterior. Los modelos de voz locales se descargan una vez y luego funcionan en el Mac; la configuración muestra el tamaño de cada uno antes de descargarlo.",
        ],
      ],
      offline: [
        "¿Funciona sin conexión?",
        [
          "Sí. Con un modelo de voz local, y Apple Intelligence o LM Studio para el refinamiento, el dictado funciona por completo en tu Mac. Mira ",
          { link: "offlineGuide", text: "qué modelo va mejor con tu idioma" },
          ".",
        ],
      ],
      data: [
        "¿Qué sale de mi Mac?",
        [
          "Con modelos locales, tu audio y tu texto se quedan en él. Si eliges un proveedor en la nube para la voz o el refinamiento, el audio o el texto de ese paso va a ese proveedor con tu propia clave de API, que queda en el Llavero. Consulta ",
          { link: "localGuide", text: "dictado local o en la nube" },
          ".",
        ],
      ],
      apple: [
        "¿En qué se diferencia del Dictado de Apple?",
        [
          "Eliges el modelo de voz, un perfil editable ordena lo que dijiste, aprende tus nombres y términos, y guarda un historial con búsqueda. Mira la ",
          { link: "comparison", text: "comparación con fecha" },
          ", incluido dónde otras apps son mejores.",
        ],
      ],
    },
    spoken: "Eh, dile a Maya que el, este, borrador llega mañana.",
    outputs: [
      "Dile a Maya que el borrador llega mañana.",
      "Borrador para Maya, mañana.",
      "Maya recibe el borrador mañana.",
    ],
    typed: "Hola, Maya: mañana por la mañana te envío el borrador.",
    mixed: {
      kind: "languages",
      samples: [
        {
          lang: "es",
          sentence: "Antes de la demo, cambia la API key y haz push a main.",
        },
        {
          lang: "ja",
          sentence:
            "demo の前に API key を差し替えて、main に push してください。",
        },
        {
          lang: "zh-Hant",
          sentence: "明天 demo 前先把 API key 換掉，再 push 到 main。",
        },
        {
          lang: "fr",
          sentence: "Avant la démo, change l’API key et fais un push sur main.",
        },
      ],
    },
    tiles: {
      cursor: [
        "Se inserta en el cursor",
        "En la app en la que estés escribiendo.",
      ],
      shortcut: ["Un atajo", "Mantén pulsado ⌃⌥ o graba el tuyo."],
      profiles: ["Perfiles", "Cuatro incluidos, todos editables."],
      vocabulary: ["Vocabulario", "Enséñale nombres y jerga una sola vez."],
      history: ["Historial", "Busca, vuelve al original y copia."],
      fallback: [
        "No se pierde nada",
        "Si el refinamiento falla, se inserta el texto sin refinar.",
      ],
      privacy: [
        "Se queda en tu Mac",
        "Los modelos locales no envían nada; las claves quedan en el Llavero.",
      ],
      mixed: [
        "Tu idioma, con inglés de por medio",
        "Mezcla términos en inglés y técnicos en tus frases. El chino puede salir en 繁體 o 简体.",
      ],
      plan: [
        "Tu plan de Claude o ChatGPT",
        "Claude Code o Codex, sin clave de API.",
      ],
    },
    privacyArt: {
      mac: "Este Mac",
      speech: "Voz",
      refinement: "Refinamiento",
      cloud: "Nube, si lo eliges",
    },
  },
  preview: {
    title: "Mantén, habla, suelta",
    steps: [
      ["Mantén", "y habla"],
      "Suelta, y Glyvox lo pule",
      "El texto aparece en tu cursor",
    ],
    name: "Dictado de ejemplo",
    said: "Lo que dijiste",
    inserts: "Lo que inserta Glyvox",
    picker: "Perfil de refinamiento",
    run: "Reproducir ejemplo",
    noscript:
      "Se muestra el perfil Limpio. Activa JavaScript para reproducir el ejemplo.",
    spoken: [
      "«",
      { filler: "Eh," },
      " avísale a Maya que mañana por la mañana le mando el borrador. ",
      { filler: "Y, este," },
      " pregúntale si podemos pasar la reunión a las dos».",
    ],
    examples: {
      clean:
        "Hola, Maya: mañana por la mañana te envío el borrador. ¿Podemos pasar la reunión a las dos?",
      concise:
        "Maya, mañana por la mañana te mando el borrador. ¿Pasamos la reunión a las dos?",
      summary:
        "Enviar a Maya el borrador mañana por la mañana. Pedir pasar la reunión a las dos.",
    },
    stop: "Detener",
    again: "Repetir",
    placeholder: "El texto aparece aquí cuando sueltas.",
  },
  meetings: {
    title: "Convierte cualquier grabación en texto",
    steps: [
      "Graba o importa",
      "Cada hablante, en su carril",
      "Escrito turno a turno",
      "Exporta a texto o subtítulos",
    ],
    sample: "Transcripción de ejemplo",
    meeting: "Entrevista de pódcast",
    meta: "21 oct · 42:18 · Whisper Large v3 Turbo",
    turns: [
      [1, "0:02", "¿Y por qué grabas todas tus conversaciones?"],
      [2, "0:06", "Siempre olvidaba lo que me decía la gente."],
      [1, "0:13", "¿Y ahora?"],
      [2, "0:15", "Ahora las busco como si fueran correos."],
    ],
    play: "Reproducir ejemplo",
    export: "Exportar",
    guide: "Guía de transcripción",
  },
  interface: {
    title: "Una interfaz que da gusto abrir",
    alt: "La página de ajustes de Glyvox en modo claro: una barra lateral junto a tarjetas en relieve para el micrófono y la apariencia, con los seis estilos de la ventana de grabación.",
    compare: "Comparar la apariencia clara y oscura",
    half: "Mitad claro, mitad oscuro",
    allLight: "Todo claro",
    allDark: "Todo oscuro",
    mixed: "{light} % claro, {dark} % oscuro",
    materials: "Materiales de la ventana",
    caption: "Captura real de la app en español, con el acento Graphite.",
    drag: "Arrastra para comparar claro y oscuro.",
    press: [
      "Teclas que se hunden",
      "Mantén pulsado ⌃⌥ en tu teclado para hundirlas.",
    ],
    select: [
      "Una selección que se desliza",
      "Primero se mueve el hueco; la base del icono lo sigue.",
    ],
    travel: [
      "Controles con recorrido",
      "Perillas y deslizadores se mueven dentro de su carril.",
    ],
    callouts: {
      "Carved mark": ["Marca tallada", "Su onda está grabada."],
      "Pressed well": ["Hueco hundido", "La página actual se hunde."],
      "Raised button": [
        "Botón en relieve",
        "Los controles sobresalen para pulsarlos.",
      ],
      "Raised card": [
        "Tarjeta en relieve",
        "Cada sección se eleva de la página.",
      ],
      "Engraved divider": [
        "Divisor grabado",
        "Las filas se separan con un surco.",
      ],
      "Reactive capsules": [
        "Cápsulas que reaccionan",
        "Cinco estilos siguen tu voz.",
      ],
    },
  },
  pipeline: {
    title: "Tú eliges dónde se ejecuta cada paso",
    speech: "Voz",
    refinement: "Refinamiento",
    insertion: "Inserción",
    where: (stage) => `Dónde se ejecuta: ${stage.toLowerCase()}`,
    mac: "Este Mac",
    cloud: "Nube",
    plan: "Suscripción",
    speechMac: "El audio nunca sale de tu Mac.",
    speechCloud: "El audio va al proveedor, con tu propia clave de API.",
    refinementMac: "Un modelo local limpia la transcripción. Se queda aquí.",
    refinementCloud: "La transcripción va al proveedor que elijas.",
    refinementPlan: "Usa el plan de Claude o ChatGPT que ya pagas.",
    atCursor: "En tu cursor",
    insertionLine:
      "El vocabulario corrige los nombres al final y luego el texto entra en la app en la que escribes.",
    heard: "eh nos vemos en cooper tino a las nueve",
    refined: "Nos vemos en cooper tino a las nueve.",
    fix: ["Nos vemos en", "a las nueve."],
  },
  get: {
    title: "Obtener Glyvox",
    download: {
      title: "Descarga la app",
      note: "Gratis y firmada, para Mac con Apple silicon y macOS 15 o posterior. Se actualiza sola desde Ajustes ▸ Actualizaciones.",
      first:
        "Aún no está notarizada, así que macOS pide confirmación una vez antes de abrirla por primera vez.",
      help: "Cómo abrirla",
      action: "Descargar para Mac",
    },
    source: {
      title: "Compílala tú",
      note: "La misma app desde su código GPL-3.0, para leerla, cambiarla o contribuir. Necesita Xcode, y la copia que compilas no se actualiza sola.",
      action: "Instrucciones de compilación",
    },
  },
  guideLinks: {
    labels: {
      "offline-dictation-on-mac": "Dictado sin conexión",
      "mixed-chinese-english-dictation": "Chino e inglés mezclados",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code, Codex",
      "local-vs-cloud-dictation": "Local o en la nube",
      "free-source-or-official-app": "Descargar o compilar",
      "private-meeting-transcription": "Reuniones en privado",
      "compare-mac-dictation-apps": "Compara Glyvox",
    },
  },
};
