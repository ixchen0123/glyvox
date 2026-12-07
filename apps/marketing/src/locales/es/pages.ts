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
    pricing: "Comparar precios",
    changes: "Ver novedades",
  },
  support: {
    title: "Ayuda de Glyvox: permisos, atajos y modelos",
    description:
      "Soluciona problemas habituales de Glyvox al instalar, con permisos, dictado, modelos y licencias, o informa de un error.",
    heading: "Ayuda",
  },
  privacy: {
    title: "Privacidad de Glyvox: lo que se queda en tu Mac",
    description:
      "Cómo trata Glyvox los datos de dictado, los datos de uso opcionales de la app y la analítica web, y cómo cambiar cada elección.",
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
      "No incluyas claves de API, claves de licencia ni nada que hayas dictado y no quieras compartir, ni en el texto ni en las capturas. ",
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
    latest: "Versión más reciente",
    source: "Código",
    releaseNotes: "Notas de la versión",
    initialSource: "Código inicial",
    sourceFor: (label, version) =>
      /^\d/.test(version) ? `${label} ${version}` : `${label} de ${version}`,
    firstBuild: "la primera versión",
    availability: [
      "Los instaladores publicados son compilaciones de uso personal firmadas con Apple Development, sin notarizar. Consulta las ",
      "instrucciones de instalación",
      ".",
    ],
  },
  guides: {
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
        "Dicta prompts en Claude Code, Codex y terminales en un Mac: cómo se pega en terminales que dibujan su texto, el refinamiento con tu plan y qué sale del Mac.",
      summary:
        "Dicta prompts a agentes de programación y terminales, y refínalos con el plan que ya pagas.",
    },
    "local-vs-cloud-dictation": {
      title: "Elige entre dictado local o en la nube",
      description:
        "Compara la voz y el refinamiento locales o en la nube de Glyvox, y mira adónde van el audio, las transcripciones y el contexto antes de elegir.",
      summary:
        "Mira adónde van tu audio y tu texto con cada combinación de modelos.",
    },
    "free-source-or-official-app": {
      title: "Elige entre la versión gratuita desde el código o la app oficial",
      metaTitle: "Versión gratuita desde el código o app oficial | Glyvox",
      description:
        "Compara la versión gratuita y completa compilada desde el código con la licencia única de la app oficial: instalación, actualizaciones, Macs y disponibilidad.",
      summary:
        "Compara instalación, actualizaciones y condiciones de la licencia, incluido lo que está disponible ahora.",
    },
    "private-meeting-transcription": {
      title: "Transcribe reuniones en privado en tu Mac",
      description:
        "En «Transcribir», graba el audio de una reunión y tu micrófono o importa un archivo, y transcríbelo en tu Mac con etiquetas de hablante opcionales.",
      summary:
        "Graba una llamada o importa un archivo, etiqueta a los hablantes y exporta subtítulos.",
    },
    "compare-mac-dictation-apps": {
      title:
        "Compara Glyvox con VoiceInk, Handy, Typeless y el Dictado de Apple",
      metaTitle: "Glyvox vs. VoiceInk, Handy, Typeless y Dictado de Apple",
      description:
        "Comparación fechada de Glyvox, VoiceInk, Handy, Typeless y el Dictado de Apple: precio, código, dónde se procesa la voz y en qué es mejor cada uno.",
      summary:
        "Compara precios, flujo de datos y transcripción de grabaciones, incluido en qué son mejores los demás.",
    },
  },
};
