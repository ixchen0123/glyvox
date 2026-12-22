import type { PageCopy } from "../types";

export const es: PageCopy = {
  chrome: {
    breadcrumb: "Ruta de navegación",
    home: "Inicio",
    guides: "Guías",
    related: "Guías relacionadas",
    onThisPage: "En esta página",
  },
  notFound: {
    title: "Página no encontrada | Glyvox",
    heading: "Esta página no existe",
    action: "Ir a la página de inicio",
  },
  hub: {
    title: "Guías de dictado y modelos para Mac | Glyvox",
    description:
      "Guías de Glyvox: dictado sin conexión, chino e inglés mezclados, agentes de código, modelos locales o en la nube, transcripción privada y comparaciones.",
    heading: "Guías de dictado",
    help: [
      "¿Ya lo tienes configurado y algo falla?",
      "Revisa permisos, atajos y problemas habituales.",
    ],
    get: "Obtener Glyvox",
    changes: "Ver novedades",
  },
  support: {
    title: "Ayuda de Glyvox: permisos, atajos y modelos",
    description:
      "Soluciona problemas habituales de Glyvox al instalar, con permisos, dictado, modelos y actualizaciones, o informa de un error.",
    heading: "Ayuda",
  },
  privacy: {
    title: "Privacidad de Glyvox: lo que se queda en tu Mac",
    description:
      "Cómo trata Glyvox el dictado, los comentarios y las estadísticas anónimas del sitio. Qué queda en tu Mac y qué puede medir Cloudflare.",
    heading: "Privacidad",
  },
  feedback: {
    title: "Comentarios sobre Glyvox: informa de un problema o idea",
    description:
      "Cuéntale al desarrollador de Glyvox un problema o una idea sin crear una cuenta. Solo lo lee el desarrollador. O coméntalo en público en GitHub.",
    heading: "Comentarios",
    send: "Escribe al desarrollador",
    public: "Coméntalo en público",
    intro:
      "Informa de un problema o propón una idea. No necesitas una cuenta, y solo el desarrollador de Glyvox lee lo que envías.",
    kind: "¿De qué se trata?",
    problem: "Problema",
    idea: "Idea",
    problemLabel: "¿Qué ha pasado?",
    problemHint: "Qué hiciste, qué esperabas y qué pasó en su lugar.",
    ideaLabel: "¿Qué te gustaría que hiciera Glyvox?",
    ideaHint: "Qué intentas hacer y qué te lo impide hoy.",
    optional: "(opcional)",
    version: "Versión de Glyvox",
    versionHint: "Aparece en Ajustes ▸ Actualizaciones.",
    mac: "Versión de macOS y Mac",
    macPlaceholder: "macOS 26.1, MacBook Air M3",
    email: "Correo electrónico",
    emailHint: "Solo si quieres una respuesta.",
    images: "Capturas de pantalla",
    imagesHint:
      "Hasta 3 imágenes: PNG, JPEG, WebP o GIF. También puedes pegarlas o soltarlas aquí.",
    addImages: "Añadir imágenes",
    removeImage: (name) => `Quitar ${name}`,
    imageCount: (count) =>
      count === 1
        ? "1 de 3 imágenes adjuntas"
        : `${count} de 3 imágenes adjuntas`,
    imagesFull: "Puedes adjuntar hasta 3 imágenes.",
    imageUnreadable:
      "El formulario no puede leer ese archivo. Usa PNG, JPEG, WebP o GIF.",
    imageTooLarge:
      "Esa imagen es demasiado grande, incluso reducida. Prueba con una más pequeña.",
    imagesInvalid:
      "Una de las imágenes no se pudo usar. Usa PNG, JPEG, WebP o GIF, hasta 3 imágenes.",
    note: [
      "No incluyas claves de API ni nada que hayas dictado y no quieras compartir, ni en el texto ni en las capturas. ",
      "Cómo se guardan los comentarios",
      ".",
    ],
    submit: "Enviar comentarios",
    sending: "Enviando…",
    sentTitle: "Gracias, tus comentarios se han enviado",
    sentBody: "Si dejaste tu correo, cualquier respuesta llegará ahí.",
    another: "Enviar otro",
    failed:
      "No se pudieron enviar. Inténtalo de nuevo en un minuto o abre una incidencia en GitHub.",
    busy: "Se han enviado demasiados mensajes desde esta red. Inténtalo de nuevo en un minuto.",
    invalid: "Revisa los campos marcados abajo.",
    publicBody:
      "Los problemas y las ideas también se siguen en GitHub, donde cualquiera puede seguirlos y comentar. Busca primero: puede que alguien ya lo haya publicado. Las incidencias son públicas.",
    searchIssues: "Buscar incidencias",
    newIssue: "Abrir una incidencia",
  },
  changelog: {
    title: "Novedades de Glyvox: todas las versiones",
    description:
      "Historial de versiones de Glyvox, desde la primera compilación hasta los modelos de voz por perfil, la inteligencia local y la nueva interfaz nativa.",
    heading: "Novedades",
    nav: "Versiones publicadas",
    versions: "Versiones",
    latest: "Más reciente",
    source: "Código",
    releaseNotes: "Notas de la versión",
    sourceCode: "Código fuente",
    initialSource: "Código inicial",
    sourceFor: (label, version) =>
      /^\d/.test(version) ? `${label} ${version}` : `${label} de ${version}`,
    firstBuild: "la primera versión",
    thanks: "Agradecimientos",
    profile: (name) => `${name} en GitHub`,
    thanked: (words) => words,
    availability: [
      "Los instaladores a partir de la 0.29.0 están firmados con un Developer ID y notarizados por Apple. Consulta las ",
      "instrucciones de instalación",
      ".",
    ],
  },
  guides: {
    "review-dictation-before-pasting": {
      title: "Cómo revisar el dictado en Mac antes de pegar",
      description:
        "Activa la revisión por perfil en Glyvox: se detiene antes de pegar solo si cambia una cifra, negación, nombre o código, y eliges las palabras correctas.",
      summary: "Se detiene solo si algo cambió; elige las palabras y pega.",
    },
    "offline-dictation-on-mac": {
      title: "Configura el dictado sin conexión en tu Mac",
      description:
        "Configura Glyvox con voz local y limpieza opcional con IA local: requisitos del Mac, qué modelo elegir, permisos y perfiles.",
      summary:
        "Elige un modelo de voz para tu idioma, mantén la limpieza en local y haz tu primer dictado.",
    },
    "mixed-chinese-english-dictation": {
      title: "Dicta chino e inglés mezclados en un Mac",
      description:
        "Elige un modelo de voz local para mandarín con términos en inglés, con la medición propia de Glyvox de errores, términos, tamaño, memoria y velocidad.",
      summary:
        "Elige un modelo local para mandarín e inglés mezclados, con las ventajas y desventajas que midió Glyvox.",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Dicta prompts en Claude Code, Codex y terminales",
      description:
        "Dicta en Claude Code y Codex en Mac. Compara el /voice integrado con Glyvox, configura un perfil para Terminal y revisa los cambios antes de pegar.",
      summary:
        "Compara el /voice integrado con Glyvox y revisa los prompts antes de pegar.",
    },
    "let-ai-agents-use-glyvox": {
      title: "Deja que los agentes de IA usen Glyvox",
      metaTitle: "Agentes de IA y línea de comandos en Glyvox para Mac",
      description:
        "Pide a Claude Code o Codex que cree un perfil, transcriba una carpeta y exporte subtítulos. Cómo activarlo, qué puede ver el agente y sus límites.",
      summary:
        "Pide en un mensaje un perfil, una carpeta transcrita y los subtítulos.",
    },
    "local-vs-cloud-dictation": {
      title: "Elige entre dictado local o en la nube",
      description:
        "Compara la voz y el refinamiento locales o en la nube de Glyvox, y mira adónde van el audio, las transcripciones y el contexto antes de elegir.",
      summary:
        "Mira adónde van tu audio y tu texto con cada combinación de modelos.",
    },
    "free-source-or-official-app": {
      title: "Descarga Glyvox o compílala desde el código",
      description:
        "Glyvox es gratis y de código abierto. Compara la descarga firmada, que se actualiza sola, con compilarla en Xcode para cambiar el código o contribuir.",
      summary:
        "Las dos son gratis. Compara instalación, primera apertura, actualizaciones y lo que puedes cambiar.",
    },
    "private-meeting-transcription": {
      title: "Transcribe reuniones en privado en tu Mac",
      description:
        "En «Transcribir», graba el audio de una reunión y tu micrófono o importa un archivo, y transcríbelo en tu Mac con etiquetas de hablante opcionales.",
      summary:
        "Graba una llamada o importa un archivo, etiqueta a los hablantes y exporta subtítulos.",
    },
    "compare-mac-dictation-apps": {
      title: "Compara Glyvox con otras nueve apps de dictado",
      metaTitle: "Glyvox vs. Wispr Flow, Superwhisper, VoiceInk y más",
      description:
        "Compara Glyvox, Wispr Flow, Superwhisper, MacWhisper, VoiceInk, FluidVoice, OpenWhispr y más por precio, proceso local, archivos y dispositivos.",
      summary:
        "Compara precios, procesamiento local, archivos y dispositivos de diez apps.",
    },
  },
};
