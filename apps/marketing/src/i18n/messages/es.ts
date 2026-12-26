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
      "Mantén pulsada una tecla, habla en cualquier app y el texto limpio aparece donde está el cursor. También para tus agentes de IA. Gratis y de código abierto.",
    headline: {
      written:
        'Dictado para ti <br>y tus <br class="phone">agentes <br><span class="keep">de IA.</span>',
      spoken: "Dictado{, eh,} para ti|y tus{, o sea, tus}|agentes de IA.",
      phone: "Dictado{, eh,}|para ti|y tus{, o sea,}|agentes de IA.",
    },
    lede: [
      "Mantén pulsada una tecla, habla en cualquier app y el texto limpio aparece donde está el cursor. Funciona en tu Mac o con los servicios que elijas. Gratis y de código abierto.",
      "Mantén pulsada una tecla, habla en cualquier{, o sea, cualquier} app y{, eh,} el texto limpio aparece donde está el cursor. Funciona en tu Mac{, o, bueno,} o con los servicios que elijas. Gratis{, sí,} y de código abierto.",
    ],
    hold: {
      idle: "Mantén pulsado: así se dijo",
      again: "Ahora tú. Mantén pulsado.",
      held: "Suelta",
      name: "Mantén pulsado para ver esta página tal como se dijo. Solo cambia la imagen; el texto que lees sigue igual.",
    },
    get: "Descargar gratis para Mac",
    copyLink: "Copiar enlace para Mac",
    shareLink: "Enviar el enlace a tu Mac",
    linkReason: "Se instala en un Mac",
    copied: "Enlace copiado. Ábrelo en tu Mac.",
    source: "Ver en GitHub",
    requirements: "macOS 15+ con chip de Apple · Certificada por Apple",
    next: "Ahora abre Glyvox.dmg y arrastra Glyvox a Aplicaciones.",
    ways: {
      title: [
        "Una idea, tres formas de escribirla",
        "Una idea{, eh,} tres{, o sea, tres} formas de escribirla",
      ],
      lead: [
        "Cada app puede tener su propio estilo de escritura, llamado perfil.",
        "{Pues} cada app puede tener su{, su} propio estilo de escritura, llamado{, eh,} perfil.",
      ],
      spoken:
        "{Eh,} hola, Maya: mañana por la mañana te envío el borrador. {Y, bueno,} ¿podemos pasar la reunión a las dos?",
      once: "Dicho una sola vez: «Eh, hola, Maya: mañana por la mañana te envío el borrador. Y, bueno, ¿podemos pasar la reunión a las dos?».",
      apps: [
        [
          "Mail",
          "clean",
          "Hola, Maya: mañana por la mañana te envío el borrador. ¿Podemos pasar la reunión a las dos?",
        ],
        [
          "Mensajes",
          "concise",
          "Maya, te envío el borrador mañana por la mañana. ¿Pasamos la reunión a las dos?",
        ],
        [
          "Notas",
          "summary",
          '<span class="item">• Enviar a Maya el borrador mañana por la mañana</span><span class="item">• Preguntarle si la reunión puede pasar a las dos</span>',
        ],
      ],
      note: "Los ejemplos están escritos de antemano. Las muletillas desaparecen al activar el refinamiento: un modelo de IA limpia lo que has dicho.",
      review: "Revisa los cambios antes de pegar",
    },
    words: {
      title: [
        "Mezcla idiomas, con los nombres bien escritos",
        "Mezcla{, eh,} idiomas, con los nombres{, o sea,} bien escritos",
      ],
      lead: [
        "Añade un nombre al Vocabulario y Glyvox sabrá cómo lo escribes.",
        "Añade un nombre al{, eh,} Vocabulario y Glyvox sabrá{, o sea, sabrá} cómo lo escribes.",
      ],
      lines: [
        [
          "es",
          "Antes de la demo, cambia la API key y haz push a main.",
          "{Bueno,} antes de la demo, cambia{, eh,} la API key y haz push a main.",
        ],
        [
          "ja",
          "demo の前に API key を差し替えて、main に push してください。",
          "{えっと、}demo の前に{、あの、}API key を差し替えて、main に push してください。",
        ],
        [
          "zh-Hant",
          "明天 demo 前先把 API key 換掉，再 push 到 main。",
          "{呃，}明天 demo 前先把{那個} API key 換掉，{然後}再 push 到 main。",
        ],
      ],
      heard: "Oído como",
      names: [
        ["cooper tino", "Cupertino"],
        ["cloud code", "Claude Code"],
        ["post gres", "Postgres"],
      ],
    },
    where: {
      title: [
        "Tú eliges dónde se ejecuta cada paso",
        "Tú eliges{, eh, tú eliges} dónde se ejecuta cada paso",
      ],
      speech: "Voz",
      refinement: "Refinamiento",
      mac: "Este Mac",
      plan: "Suscripción",
      cloud: "Nube",
      speechMac: "El audio nunca sale de tu Mac.",
      speechCloud: "El audio va al proveedor, con tu propia clave de API.",
      refinementMac: "Un modelo local limpia la transcripción. Se queda aquí.",
      refinementPlan:
        "La transcripción va a Claude o ChatGPT, con tu propio plan.",
      refinementCloud: "La transcripción va al proveedor que elijas.",
    },
    agent: {
      title: [
        "Tus agentes de IA también pueden usarlo",
        "Tus agentes de IA{, eh,} también{, o sea,} pueden usarlo",
      ],
      lead: [
        "Dile a Claude Code o a Codex lo que necesitas. Cuando le des permiso, manejará Glyvox por ti.",
        "Dile a Claude Code o{, eh, o} a Codex lo que necesitas. Cuando le des permiso,{ pues,} manejará Glyvox por ti.",
      ],
      ask: [
        "Convierte la carpeta de entrevistas en texto y subtítulos.",
        "{A ver,} convierte la{, la} carpeta de entrevistas en texto y{, eh,} subtítulos.",
      ],
      files: [
        [
          "Siempre abro primero el calendario.",
          "{Pues} siempre abro{, eh,} primero el calendario.",
        ],
        [
          "Pasamos el lanzamiento al jueves.",
          "Pasamos{, eh,} el lanzamiento{ al miércoles, no, espera,} al jueves.",
        ],
        [
          "La segunda versión se leía mejor.",
          "La{, la} segunda versión{, pues,} se leía mejor.",
        ],
        [
          "Pregúntame otra vez después de la demo.",
          "{Eh,} pregúntame otra vez{, bueno,} después de la demo.",
        ],
      ],
      note: "Archivos de ejemplo. El acceso para agentes está desactivado hasta que lo actives.",
      guides: [
        "Deja que tus agentes usen Glyvox",
        "Dicta a Claude\u00a0Code y Codex",
      ],
    },
    record: {
      title: [
        "Convierte cualquier grabación en texto",
        "Convierte{, eh,} cualquier grabación en{, o sea,} texto",
      ],
      lead: [
        "Graba en Glyvox o importa audio y vídeo.",
        "Graba en Glyvox o{, eh,} importa audio y vídeo.",
      ],
      name: "Entrevista de pódcast",
      meta: "21 oct · 42:18",
      speakers: ["Lucía", "Marcos"],
      turns: [
        "¿Y por qué grabas todas tus conversaciones?",
        "Siempre olvidaba lo que me decía la gente.",
        "¿Y ahora?",
        "Ahora las busco como si fueran correos.",
      ],
    },
    download: {
      title: ["Obtener Glyvox", "Obtener{, eh, obtener} Glyvox"],
      app: "Descarga la app",
      note: "Glyvox es una app de dictado gratuita y de código abierto para Mac con chip de Apple y macOS 15 o posterior. Abre el DMG, arrastra Glyvox a Aplicaciones y abre la app para practicar tu primer dictado.",
      notarized:
        "Certificada por Apple: comprobada en busca de software malicioso y firmada con un Developer ID.",
      help: "Cómo instalarla",
      action: "Descargar para Mac",
      setup: "Qué pide la configuración",
      facts: {
        model: [
          "Un modelo de voz",
          "La configuración descarga uno, de unos 528 MB. El tamaño puede variar según el idioma. Después, el dictado funciona sin conexión.",
        ],
        permissions: [
          "Dos permisos",
          "Micrófono, para oírte. Accesibilidad, para detectar el atajo y pegar en el cursor. Desde macOS 27.3 se llama «Anulación de las protecciones del sistema y las apps»: macOS muestra una advertencia seria y pide la contraseña de inicio de sesión del Mac.",
        ],
        refinement: [
          "Texto pulido (opcional)",
          "El refinamiento quita las muletillas. Está desactivado hasta que lo activas, en el último paso o más tarde. Es gratis en un Mac compatible con Apple Intelligence, con macOS 26 o posterior. Si no, usa Claude Code o Codex si tienes alguno instalado, tu propio servicio de IA o un modelo local.",
        ],
      },
      permissionsHelp: "Cómo activarlos",
      window:
        "La ventana de ajustes de Glyvox: tarjetas para el micrófono y el aspecto junto a la barra lateral.",
      build: "Compílala tú",
      buildNote:
        "La misma app desde su código GPL-3.0, para leerla, cambiarla o contribuir. Necesita Xcode, y la copia que compilas no se actualiza sola.",
      buildAction: "Instrucciones de compilación",
    },
    faqTitle: "Preguntas",
    faq: {
      agents: [
        "¿Claude Code o Codex pueden usar Glyvox?",
        [
          "Sí, desde la versión 0.33.0. En Ajustes ▸ Línea de comandos y agentes de IA, permite el control desde la línea de comandos e instala el comando y la skill. Tu agente podrá crear un perfil, transcribir una carpeta entera y exportar texto o subtítulos. Está desactivado de forma predeterminada, y el texto que lee el agente puede enviarse a su servicio de IA. Consulta ",
          { link: "aiAgentsGuide", text: "cómo configurar tu agente de IA" },
          ".",
        ],
      ],
      review: [
        "¿Puedo revisar el texto antes de pegarlo?",
        [
          "Sí. En Perfiles, activa «Revisar antes de pegar» en los perfiles que elijas. Si uno de ellos va a pegar en el cursor y Glyvox encuentra algo que conviene comprobar, se detiene y lo marca en la frase: una cifra, una unidad, una negación, un nombre o una palabra que parece código si el refinamiento los cambió, o una palabra de la que el modelo de voz no estaba seguro, si el modelo lo indica. También revisa texto en chino y japonés. Cada marca ofrece la versión refinada y la original; elige una con un clic y pulsa Return para pegar. Si no hay nada que comprobar, el texto se pega directamente. El texto revisado nunca se envía automáticamente. Si el modelo de voz reconoció mal una palabra sin dudar y el refinamiento no la cambió, no se marca.",
        ],
      ],
      offline: [
        "¿Funciona sin conexión?",
        [
          "Sí. Descarga primero un modelo de voz local. Para dictar sin conexión, desactiva el refinamiento o usa también un modelo local para ese paso. Si refinas con un servicio en línea, Claude Code o Codex, tus palabras se pegan sin refinar cuando no tienes conexión. Mira ",
          { link: "offlineGuide", text: "qué modelo va mejor con tu idioma" },
          ".",
        ],
      ],
      data: [
        "¿Qué sale de mi Mac?",
        [
          "Los modelos locales procesan el dictado en tu Mac. El reconocimiento en la nube envía audio al proveedor y el refinamiento en la nube envía el texto, tu vocabulario, las instrucciones del perfil y el contexto que actives. La app donde pegues el texto podría sincronizarlo. Consulta ",
          { link: "localGuide", text: "dictado local o en la nube" },
          ".",
        ],
      ],
      apple: [
        "¿En qué se diferencia del Dictado de Apple?",
        [
          "Eliges el modelo de voz, un perfil editable pule lo que dijiste, y Glyvox recuerda tus nombres y términos y guarda un historial con búsqueda. Mira la ",
          { link: "comparison", text: "comparación" },
          ", con la fecha de cada comprobación y lo que otras apps hacen mejor.",
        ],
      ],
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
      "mac-dictation-not-working": "El dictado no funciona",
      "compare-mac-dictation-apps": "Compara Glyvox",
    },
  },
};
