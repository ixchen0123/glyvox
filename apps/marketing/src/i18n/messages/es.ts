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
    appearance: "Cambiar entre claro y oscuro",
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
  home: {
    featureList: [
      "Dictado en el cursor",
      "Control desde la línea de comandos para scripts y agentes de IA",
      "Perfiles de escritura por aplicación",
      "Reconocimiento de voz y refinamiento locales o en la nube",
      "Historial con búsqueda y vocabulario personalizable",
      "Transcripción de audio y vídeo con etiquetas de hablantes opcionales",
      "Revisión opcional antes de pegar que solo aparece cuando hay algo que comprobar",
    ],
    title: "Glyvox | Dictado para ti y tus agentes de IA en Mac",
    description:
      "Mantén pulsada una tecla, habla en cualquier app y el texto limpio aparece en tu cursor. Tus agentes de IA también pueden usarlo. Gratis y de código abierto.",
    headline: ["Dictado para ti", "y tus agentes de\u00a0IA."],
    headlineGap: " ",
    lede: "Mantén pulsada una tecla, habla en cualquier app y el texto limpio aparece en tu cursor. Funciona en tu Mac o con los servicios que elijas. Gratis y de código abierto.",
    get: "Descargar gratis para Mac",
    copyLink: "Copiar enlace para Mac",
    copied: "Enlace copiado. Ábrelo en tu Mac.",
    moreFeatures: "Más funciones de dictado",
    fewerFeatures: "Mostrar menos funciones",
    source: "Ver en GitHub",
    freeLabel: "Gratis",
    requirements: "macOS 15+ con Apple silicon · Notarizada por Apple",
    guidesTitle: "Guías de configuración",
    featuresTitle: "Lo que Glyvox hace por ti",
    faqTitle: "Preguntas",
    faq: {
      agents: [
        "¿Claude Code o Codex pueden usar Glyvox?",
        [
          "Sí, desde la versión 0.33.0. En Ajustes → Línea de comandos y agentes de IA, permite el control desde la línea de comandos e instala el comando y la skill. Tu agente podrá crear un perfil, transcribir una carpeta entera y exportar texto o subtítulos. Está desactivado de forma predeterminada, y el texto que lee el agente puede enviarse a su servicio de IA. Consulta ",
          { link: "aiAgentsGuide", text: "cómo configurar tu agente de IA" },
          ".",
        ],
      ],
      profiles: [
        "¿Puedo usar un perfil distinto en cada app?",
        [
          "Sí. Activa la selección de perfil por app en Perfiles. Puedes pulir los correos en Mail y mantener las palabras originales en Terminal. Consulta ",
          {
            link: "agentGuide",
            text: "cómo dictar a asistentes de programación",
          },
          ".",
        ],
      ],
      review: [
        "¿Puedo revisar el texto antes de pegarlo?",
        [
          "Sí. En Perfiles, activa Revisar antes de pegar en los perfiles que elijas. Cuando uno de ellos va a pegar en el cursor y Glyvox encuentra algo que conviene comprobar, se detiene y lo marca en la frase: una cifra, negación, nombre o palabra de código que cambió la limpieza, o una palabra de la que el modelo de voz no estaba seguro, si el modelo lo indica. También revisa texto en chino. Cada marca ofrece la versión limpia y la original; elige una con un clic y pulsa Retorno para pegar. Si no hay nada que comprobar, el texto se pega directamente. El texto revisado nunca se envía automáticamente. Una palabra mal reconocida con seguridad que la limpieza no tocó no se marca.",
        ],
      ],
      free: [
        "¿Glyvox es gratis?",
        [
          "Sí. Glyvox es gratis y de código abierto (GPL-3.0-only). No hay edición de pago ni necesitas una cuenta de Glyvox. El dictado local es gratuito. Los servicios en la nube que elijas pueden cobrarte por separado. Consulta ",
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
          "Sí. Descarga primero un modelo de voz local. Para dictar sin conexión, desactiva el refinamiento o usa también un modelo local para ese paso. Mira ",
          { link: "offlineGuide", text: "qué modelo va mejor con tu idioma" },
          ".",
        ],
      ],
      data: [
        "¿Qué sale de mi Mac?",
        [
          "Los modelos locales procesan el dictado en tu Mac. El reconocimiento en la nube envía audio al proveedor y el refinamiento en la nube envía texto y el contexto que actives. La app donde pegues el texto podría sincronizarlo. Consulta ",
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
      agent: [
        "Tus agentes de IA también pueden usarlo",
        "Dicta tus prompts a Claude Code o Codex. Si lo permites, también crean perfiles, transcriben una carpeta y exportan subtítulos.",
      ],
      review: [
        "Revisar antes de pegar",
        "Opcional, por perfil. Si cambia una cifra, una negación o un nombre, se detiene para que elijas las palabras correctas antes de pegar.",
      ],
    },
    agentMore: "Mira cómo funciona",
    reviewArt: {
      spoken: "Actualiza staging y no lo publiques.",
      refined: ["Actualiza staging y ", "publícalo.", ""],
      original: "no lo publiques.",
      flag: "1 punto que revisar",
    },
    privacyArt: {
      mac: "Este Mac",
      speech: "Voz",
      refinement: "Refinamiento",
      cloud: "Nube, si lo eliges",
    },
  },
  preview: {
    title: "Una idea, tres formas de escribirla",
    steps: [
      ["Mantén", "y habla"],
      "Suelta, y Glyvox lo pule",
      "El texto aparece en tu cursor",
    ],
    name: "Dictado de ejemplo",
    said: "Lo que dijiste",
    inserts: "Texto con corrección",
    note: "Este ejemplo está escrito de antemano y no usa el micrófono. En la primera práctica verás la transcripción. Después puedes activar la corrección.",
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
    appearanceTitle: "Una ventana de grabación a tu gusto",
    tryStyles:
      "Prueba cinco animaciones, alterna entre controles con relieve y planos u oculta el temporizador.",
    seeWindow: "Comparar los modos claro y oscuro",
    title: "Glyvox en detalle",
    options:
      "Elige un icono para cada modo, ajusta el tamaño del texto o dale color a la animación de grabación con Disco.",
    recording: "Ventana de grabación",
    styles: ["Clásico", "Cubo", "Sónico", "Órbita", "Seda"],
    material: "Estilo de interfaz",
    surfaces: ["Neumorfismo", "Plano"],
    timer: "Mostrar temporizador",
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
      note: "Gratis para Mac con Apple silicon y macOS 15 o posterior. Abre el DMG, arrastra Glyvox a Aplicaciones y abre la app para practicar tu primer dictado.",
      first:
        "Notarizada por Apple: comprobada en busca de software malicioso y firmada con un Developer ID.",
      help: "Cómo instalarla",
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
      "review-dictation-before-pasting": "Revisar antes de pegar",
      "offline-dictation-on-mac": "Dictado sin conexión",
      "mixed-chinese-english-dictation": "Chino e inglés mezclados",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code, Codex",
      "let-ai-agents-use-glyvox": "Agentes de IA",
      "local-vs-cloud-dictation": "Local o en la nube",
      "free-source-or-official-app": "Descargar o compilar",
      "private-meeting-transcription": "Reuniones en privado",
      "compare-mac-dictation-apps": "Compara Glyvox",
    },
  },
};
