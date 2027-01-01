import type { ChangelogText } from "../../data/changelog";

// One entry per release id in src/data/changelog.ts, with the same number of
// changes in the same order.
export const changelog: ChangelogText = {
  "0-39-0": {
    title: "Silencio mientras dictas y palabras de otras apps",
    changes: [
      {
        title: "Silencia los demás sonidos mientras dictas",
        description:
          "Activa «Silenciar otros sonidos al dictar» en Ajustes → Micrófono, y la música, los vídeos y las llamadas se quedan en silencio mientras hablas. El sonido vuelve en cuanto termina la grabación. Viene desactivado. Algunas salidas, como ciertos monitores, no se pueden silenciar; si es el caso de la tuya, Ajustes te lo dice.",
      },
      {
        title: "Trae tus palabras de otra app",
        description:
          "Elige «Importar…» en Vocabulario y pega una lista o elige un archivo. Antes de añadir nada, ves qué palabras se añadirán. Glyvox no lee los datos de otras apps, así que primero exporta o copia allí la lista.",
      },
      {
        title: "Añade desde Historial una palabra mal reconocida",
        description:
          "Selecciona la palabra en Historial y pulsa el botón del libro, o haz clic en ella con la tecla Control y elige «Añadir a Vocabulario…». Después, escribe la grafía correcta. Cuando la palabra mal reconocida aparezca en próximos dictados, Glyvox la cambiará.",
      },
      {
        title: "El refinamiento funciona mejor con un vocabulario largo",
        description:
          "Con muchas palabras en Vocabulario, Apple Intelligence se equivocaba más con los nombres o dejaba tus palabras sin refinar. Ahora cada refinamiento usa como máximo 50, o 300 con los demás proveedores: las que suenan más parecidas a lo que dijiste. Los reemplazos se aplican siempre.",
      },
      {
        title: "Cada servidor tuyo guarda su propia clave de API",
        description:
          "Cada servidor propio, de voz o de refinamiento, tiene ahora su propia clave de API. Al cambiar la dirección, la clave anterior ya no pasa al servidor nuevo, y al volver encuentras la que guardaste. Si habías cambiado de servidor antes de actualizar, quizá tengas que escribir una vez más la clave del anterior.",
      },
      {
        title:
          "Menos espera si un dictado es demasiado largo para Apple Intelligence",
        description:
          "Con el perfil Limpio y sus instrucciones originales, si tus dictados anteriores indican que Apple Intelligence claramente no terminará dentro del «Tiempo de espera» fijado en Modelos, Glyvox pega enseguida lo que dijiste y te explica por qué, en lugar de esperar primero.",
      },
      {
        title:
          "Un número que el refinamiento cambió vuelve a ser el que dijiste",
        description:
          "Con el perfil Limpio y sus instrucciones originales, si el refinamiento pone claramente otro número u otro día en lugar del tuyo, como 112 en vez de 120, Glyvox normalmente recupera lo que dijiste y conserva el resto.",
      },
      {
        title:
          "Es menos probable que una corrección acabe diciendo lo contrario",
        description:
          "Si te corriges en inglés, chino, japonés o coreano (todavía no en español) y el refinamiento escribe lo contrario, como «John, not Jane» en lugar de «Jane», Glyvox ahora pega a menudo lo que dijiste, con el perfil Limpio y sus instrucciones originales.",
      },
      {
        title: "«5 PM.» al final de una frase ya no detiene el dictado",
        description:
          "Cuando el refinamiento terminaba una frase con una hora, como «9 AM to 5 PM.», Glyvox la leía mal, y «Enviar después de pegar» o «Revisar antes de pegar» podían detenerse ante un resultado correcto. Ahora la lee bien y también nota si ahí aparece un AM o PM que no dijiste.",
      },
      {
        title:
          "Una palabra larga de Vocabulario ya no deja fuera las siguientes",
        description:
          "Cuando una palabra de Vocabulario ya no cabe en lo que admite un modelo de voz de este Mac, Glyvox ahora la omite y envía las más cortas que vienen después, hasta 50 en total como antes, en lugar de dejar fuera todas las siguientes.",
      },
      {
        title:
          "El chino simplificado usa el nombre que macOS da a Apple Intelligence",
        description:
          "La interfaz en chino simplificado dice ahora «Apple 智能», como macOS, así que coincide con lo que ves en Ajustes del Sistema. También se corrigieron algunas frases en japonés, español y chino.",
      },
    ],
  },
  "0-38-16": {
    title: "El refinamiento respeta más lo que dices",
    changes: [
      {
        title: "Si «mañana» se convierte en «ayer», Glyvox se detiene",
        description:
          "El refinamiento puede cambiar el día o el momento del día que dijiste, como «ayer» en lugar de «mañana», y Glyvox no lo notaba. Ahora, con «Enviar después de pegar» o «Revisar antes de pegar», se detiene cuando encuentra un cambio así en español, inglés, chino, japonés o coreano. Aún se le escapan algunos, así que revisa las fechas importantes antes de enviar.",
      },
      {
        title: "El refinamiento añade menos cosas que no dijiste",
        description:
          "A veces, en lugar de limpiar tus palabras, el modelo de refinamiento escribía una respuesta, como «No se puede procesar esta solicitud», o repetía un texto largo en forma de lista. Con el perfil Limpio y sus instrucciones originales, Glyvox ahora reconoce muchas de esas respuestas y normalmente pega lo que dijiste. Apple Intelligence también podía cambiar la hora o el día de la semana que dijiste por un ejemplo de las instrucciones de Glyvox, como «el miércoles» en lugar de «el martes»; ahora Glyvox suele detectarlo y pega lo que dijiste. Los dictados muy cortos y las respuestas que repiten muchas de tus palabras aún pueden pasar.",
      },
      {
        title: "Los textos largos se refinan hasta el final",
        description:
          "Con Apple Intelligence, una transcripción «Solo texto» con varios minutos de voz o más podía superar el «Tiempo de espera» que se ajusta en Modelos (20 segundos si no lo cambias) y quedarse sin refinar. Ahora Glyvox la refina por partes, da más tiempo a los textos largos y te avisa si una parte queda como se reconoció. Al dictar, el límite sigue siendo el que elegiste.",
      },
      {
        title: "Apple Intelligence resume en lugar de copiar",
        description:
          "Los resúmenes de Apple Intelligence repetían a menudo la transcripción, y un solo pasaje que no aceptara podía dejarte sin resumen. Ahora dicen lo principal en pocas palabras e indican si se omitió algún pasaje. Aún pueden atribuir una tarea a otra persona o mantener una fecha que se corrigió después, así que revísalos antes de compartirlos.",
      },
      {
        title: "Menos riesgo de enviar tu clave de API a otro servidor",
        description:
          "Mientras escribías la dirección de tu propio servidor, Glyvox se conectaba después de cada letra, así que una dirección incompleta podía recibir tu clave de API o un archivo que esperaba su transcripción. Ahora espera a que termines, por ejemplo al pulsar Return. Un servidor de voz propio elegido con glyvox models use y --base-url también podía recibir la clave de API del servicio que usabas antes; los que configures ahora ya no la reciben. Si uno anterior aún la recibe, Modelos y glyvox doctor te avisan: pulsa «Usar una clave propia» en Modelos y, si el servidor necesita una clave, escribe la suya. Si te preocupa que una clave haya llegado a una dirección ajena, cámbiala en la web de su proveedor.",
      },
      {
        title: "Una app bloqueada ya no detiene tu dictado",
        description:
          "Glyvox lee el portapapeles antes de pegar y, si la app de la que copiaste por última vez no respondía, también se detenía, y ni siquiera Esc funcionaba. Ahora espera cinco segundos como máximo y pega, y mientras tanto puedes cancelar con Esc. Si no puede restaurar lo que habías copiado, la ventana de grabación te lo dice.",
      },
      {
        title: "Pegar es compatible con teclados Dvorak y turco F",
        description:
          "Con la distribución de teclado Dvorak, Dvorak para la mano derecha o turco F, Glyvox pulsaba la tecla equivocada y tus palabras no se pegaban. En una terminal, eso podía incluso borrar la pantalla. Ahora Glyvox encuentra la tecla V de la distribución que usas.",
      },
      {
        title: "Las grabaciones sin palabras ya no se acumulan",
        description:
          "Glyvox guardaba las grabaciones en las que no encontraba palabras y, con tres guardadas, no podías dictar hasta resolver una. Ahora las descarta y te avisa, así que puedes repetirlo enseguida. Si falla el propio reconocimiento de voz, la grabación se sigue guardando.",
      },
      {
        title: "Los subtítulos de Whisper ya no empiezan tarde",
        description:
          "Al transcribir «Con marcas de tiempo» con un modelo Whisper en tu Mac, a veces un subtítulo aparecía hasta medio minuto después de las palabras. Ahora Glyvox detecta esos tiempos erróneos y los corrige. Las transcripciones terminadas no cambian: para corregir una, vuelve a transcribir la grabación.",
      },
      {
        title: "Los servicios de voz en línea reciben el idioma correcto",
        description:
          "Algunos ajustes de idioma podían hacer fallar el dictado: xAI con detección automática, Soniox en filipino o noruego y OpenAI en filipino. Ya están corregidos. AssemblyAI retira el modelo en tiempo real de Universal-3.5 Pro el 1 de febrero de 2027, así que su texto en directo viene ahora de AssemblyAI-STT-3.7-Realtime.",
      },
      {
        title: "El modo rápido ya no cambia a otro modelo de Claude",
        description:
          "En Claude Code, el modo rápido podía cambiarte a Opus 5.5, a su precio más alto, si no habías elegido un modelo o si habías elegido opus donde eso significa Opus 5.6. Ahora Glyvox solo ofrece ahí el modo rápido cuando el modelo que elegiste lo tiene.",
      },
      {
        title: "La primera configuración es más breve y se retoma desde Inicio",
        description:
          "El paso Permisos es más breve, y las instrucciones aparecen junto a Ajustes del Sistema. Si elegiste «Configurar luego» y aún falta el modelo de voz, su clave o un permiso, Configurar, en Inicio, te devuelve a la configuración guiada. Al pulsar Return se guarda la clave de API que escribiste.",
      },
      {
        title: "Un comando glyvox en pausa ya no detiene Glyvox",
        description:
          "Si ponías en pausa glyvox transcribe, o un agente de IA dejaba de leer su progreso, Glyvox podía dejar de responder durante varios segundos cada vez. Ahora sigue funcionando.",
      },
      {
        title: "Bloquear la pantalla suelta el atajo",
        description:
          "Si tu atajo es una sola tecla modificadora, como la tecla Opción derecha, y bloqueabas la pantalla mientras la mantenías pulsada, la primera pulsación después de desbloquear podía no hacer nada. Ahora Glyvox da por soltado el atajo cuando se bloquea la pantalla.",
      },
    ],
  },
  "0-38-15": {
    title: "Los archivos esperan cuando un servicio los rechaza",
    changes: [
      {
        title: "Un archivo rechazado ya no hace fallar todo el lote",
        description:
          "Al transcribir varios archivos con el comando glyvox, una clave rechazada, un saldo agotado o una conexión perdida marcaba como fallidos todos los que quedaban. Ahora los archivos que tendrían el mismo problema esperan, y Transcribir explica el motivo. Si se perdió la conexión, continúan solos cuando vuelve; si se alcanzó un límite de uso, Glyvox lo intenta de nuevo varias veces. Si tienes que resolver algo, pulsa Continuar después. Un archivo que el servicio quizá ya haya cobrado no se vuelve a enviar solo.",
      },
      {
        title:
          "Las respuestas del refinamiento sustituyen menos a tus palabras",
        description:
          "Si dictabas una pregunta o una petición, a veces el refinamiento la respondía o la cumplía en lugar de escribirla. Con el perfil Limpio y sus instrucciones originales, Glyvox reconoce ahora muchas de esas respuestas e inserta lo que dijiste. Las respuestas muy cortas, como un sí o un no, aún pueden pasar.",
      },
      {
        title: "El nombre de Glyvox estrena letras",
        description:
          "La ventana que se abre con la descarga, donde arrastras Glyvox a Aplicaciones, muestra el nombre de Glyvox con letras nuevas de trazo uniforme. El sitio web también las usa. El icono de la app no cambia.",
      },
    ],
  },
  "0-38-14": {
    title: "El envío entiende mejor las correcciones al hablar",
    changes: [
      {
        title: "Una corrección escrita al revés detiene el envío más a menudo",
        description:
          "Si te corriges al hablar, como en «Thursday, no wait, Friday», el refinamiento puede darle la vuelta y escribir «Thursday, not Friday». Muchas veces Glyvox no lo notaba. Con «Enviar después de pegar» o «Revisar antes de pegar», ahora se detiene en más casos como este, y también cuando solo queda el día que retiraste. Busca correcciones en inglés, chino, japonés y coreano, pero todavía no en español. Aún se le escapan algunas, así que revisa las fechas, los números y los nombres importantes antes de enviar.",
      },
      {
        title: "Menos paradas innecesarias cuando el refinamiento acierta",
        description:
          "Glyvox podía detenerse porque el refinamiento había quitado una palabra de una corrección, o porque había escrito una unidad con su abreviatura, como 35 GB. Ahora envía el texto si la corrección es clara y el resto de la frase es lo que dijiste, o si la unidad es la que dijiste. Los nombres completos de las unidades se reconocen sobre todo en inglés, chino, japonés y coreano. Si no está seguro, se detiene igualmente, a veces sin que haya ningún error.",
      },
    ],
  },
  "0-38-13": {
    title:
      "Menos envíos repetidos si dictas durante una transcripción en la nube",
    changes: [
      {
        title:
          "Dictar durante una transcripción en la nube repite menos envíos de audio",
        description:
          "Se trata de los archivos que transcribes con el comando glyvox y un servicio en línea. Si dictabas mientras tanto, Glyvox detenía el fragmento en curso y después volvía a enviar su audio, así que el servicio podía cobrarlo dos veces. Ahora, si el servicio ya tiene todo el fragmento, Glyvox espera la respuesta y guarda el texto antes de ponerse en pausa. Los fragmentos que aún se están subiendo y los servidores personalizados siguen repitiendo ese fragmento.",
      },
      {
        title:
          "El dictado empieza sin espera durante una transcripción en la nube",
        description:
          "Mientras el comando glyvox transcribía archivos con un servicio en línea, el modelo de voz de tu Mac salía de la memoria con cada fragmento, y el siguiente dictado tenía que volver a cargarlo antes de grabar. Ahora el modelo sigue cargado. Glyvox lo descarga de la memoria, como antes, si pasa un tiempo sin usarse o si falta memoria.",
      },
      {
        title: "El japonés escrito solo con kanji sigue en japonés",
        description:
          "Con el japonés como idioma de voz, Apple Intelligence podía convertir en chino un dictado corto escrito solo con kanji, por ejemplo 三時半 en 三时半. Ahora Glyvox le indica que hablas japonés. Con «Auto», Glyvox se guía por los idiomas preferidos de tu Mac y, si el chino es uno de ellos, sigue teniendo prioridad.",
      },
      {
        title: "glyvox history retranscribe espera a que termines de dictar",
        description:
          "Si empezabas a dictar mientras este comando volvía a transcribir un audio guardado, el comando terminaba con un error. Ahora espera hasta un minuto y después continúa solo. Si un servicio en línea puede tener ya el audio, el comando se detiene en lugar de enviarlo otra vez e indica al agente de IA que te pregunte antes.",
      },
    ],
  },
  "0-38-12": {
    title: "Más cambios de unidades detectados",
    changes: [
      {
        title:
          "Glyvox detecta más unidades que el refinamiento cambió por error",
        description:
          "El refinamiento podía convertir 35 GB en 35 MB, o 90 cm en 90 m, sin que Glyvox lo notara, porque el número era el mismo. Si usas «Enviar después de pegar» o «Revisar antes de pegar», ahora se detiene ante cambios como esos, pero no cuando 1000 m pasa a ser 1 km. En la revisión, al elegir «Original» el número vuelve junto con su unidad. En español compara sobre todo abreviaturas y símbolos, como GB, cm, kg o °C; la mayoría de los nombres completos, como «centímetros», solo se comparan en chino, japonés, coreano e inglés. Aún no lo detecta todo, por ejemplo si falta la unidad, y a veces se detiene sin que haya ningún error.",
      },
      {
        title:
          "Las marcas que otras apps añaden al portapapeles también vuelven",
        description:
          "Después de pegar un dictado, lo que habías copiado antes vuelve al portapapeles. Una marca que una app añade sin contenido propio podía perderse, como la que pide a los gestores del portapapeles que no guarden la copia. Ahora esas marcas también vuelven; el texto copiado no se veía afectado. Si una app no entrega un formato, como una imagen, ese formato sigue sin volver.",
      },
      {
        title:
          "VoiceOver lee los avisos cuando un dictado necesita tu atención",
        description:
          "Cuando un dictado fallaba, no se enviaba o tenías que pegarlo tú, la ventana de grabación lo decía durante cinco segundos, pero VoiceOver no lo leía. Ahora lee esos mensajes, también con «Ventana de grabación» en «Ninguno». Los resultados normales, como una copia que has pedido, siguen sin leerse. Mientras un micrófono está grabando, el mensaje solo aparece en pantalla, para que la voz no quede en la grabación.",
      },
      {
        title:
          "Los dictados largos con texto en directo se tratan como los demás",
        description:
          "Cuando el texto en directo viene del modelo de voz seleccionado, Parakeet, SenseVoice, Orukeet y Haas-ja transcriben por partes, mientras hablas, los dictados de más de unos 30 segundos. El resultado podía ser algo distinto al de transcribir la grabación completa, por ejemplo en los espacios entre chino e inglés. Ahora Glyvox comprueba y une las partes igual en los dos casos, y transcribe la grabación completa si alguna parte no coincide con ella. Con Parakeet, «Revisar antes de pegar» también puede señalar ahora las palabras dudosas cuando el texto en directo está activado.",
      },
      {
        title: "Los dictados con números se pegan antes en ruso, árabe e hindi",
        description:
          "Antes de pegar, Glyvox compara el texto refinado con lo que dijiste. En idiomas como el ruso, el árabe y el hindi, esa comprobación era lenta cuando el refinamiento escribía los números con cifras, sobre todo en dictados largos. Ahora tarda menos y el texto se pega antes. Lo que comprueba no ha cambiado, y a idiomas como el español, el inglés, el chino, el japonés y el coreano no les afectaba.",
      },
    ],
  },
  "0-38-11": {
    title:
      "Las transcripciones y los resúmenes largos continúan donde se quedaron",
    changes: [
      {
        title:
          "Las transcripciones y los resúmenes largos ya no empiezan desde cero",
        description:
          "Si pausabas o cerrabas Glyvox mientras se refinaba una transcripción de Solo texto, esa parte de la grabación se transcribía otra vez. Ahora Glyvox conserva las palabras y solo termina el refinado. Si un resumen largo falla o lo cancelas, al intentarlo de nuevo solo se escriben las partes que faltan, hasta que cierres Glyvox. Y si Soniox no pudo procesar una grabación, Reanudar lo intenta de nuevo en lugar de mostrar siempre el mismo error.",
      },
      {
        title: "Tu Mac no entra en reposo mientras Glyvox transcribe",
        description:
          "Tu Mac ya no entra en reposo por inactividad mientras Glyvox transcribe un archivo o prepara un resumen, tampoco con batería. La pantalla puede apagarse, y al cerrar la tapa el Mac sigue entrando en reposo. En ese caso, el reconocimiento de voz que se hace en tu Mac continúa al reactivarlo; el trabajo de un servicio en línea aún puede interrumpirse.",
      },
      {
        title: "Más tiempo para las grabaciones largas en la nube",
        description:
          "Los servicios de voz en la nube tienen ahora más tiempo para una grabación larga, así que es menos probable que una conexión lenta la interrumpa. Si un servicio tarda demasiado después de recibirlo todo, el mensaje avisa de que puede que ya haya cobrado la grabación. Glyvox también avisa de forma explícita a AssemblyAI cuando termina el texto en directo.",
      },
      {
        title: "Glyvox ya no espera sin fin a Apple Speech",
        description:
          "Si Apple Speech dejaba de responder, un dictado o una transcripción podía quedarse bloqueado. Ahora Glyvox deja de esperar al cabo de un tiempo y conserva la grabación para que puedas intentarlo de nuevo.",
      },
      {
        title: "El menú dice Cancelar cuando no hay nada que reanudar",
        description:
          "Durante un resumen o una importación, la barra de menús ofrecía Pausar, aunque ninguno de los dos se puede reanudar. Ahora dice Cancelar resumen o Cancelar importación.",
      },
      {
        title: "El comando glyvox guarda en memorias USB",
        description:
          "El comando no podía guardar archivos nuevos en unidades o tarjetas de memoria con formato FAT o exFAT. Ahora sí puede. Cuando no se puede guardar un resultado, indica si el disco está lleno, es de solo lectura o se ha desconectado, o si falta un permiso.",
      },
    ],
  },
  "0-38-10": {
    title:
      "Resúmenes de transcripciones más largas y avisos de audio incompleto",
    changes: [
      {
        title: "Ya se pueden resumir transcripciones más largas",
        description:
          "Los resúmenes tenían el mismo límite de tiempo breve que el dictado, así que una transcripción larga podía fallar, sobre todo con un modelo en tu Mac. Ahora cada parte tiene más tiempo y su tamaño se ajusta a Apple Intelligence. Si el resumen falla de todos modos, Glyvox explica por qué y qué hacer. Los resúmenes en chino usan además la misma escritura que su transcripción. Mientras se crea un resumen no puedes dictar, pero puedes cancelarlo en Transcribir.",
      },
      {
        title: "Glyvox te avisa cuando un archivo de audio está incompleto",
        description:
          "Un archivo MP3, WAV o FLAC cortado, por ejemplo por una descarga interrumpida, se transcribía como si no faltara nada. Ahora la transcripción muestra qué parte falta. Si varios MP3 se unieron en un solo archivo, Glyvox los transcribe todos y no solo el primero. Ambas cosas dependen de la duración indicada en el archivo, que algunos MP3 no incluyen.",
      },
      {
        title: "El chino tradicional correcto ya no se modifica",
        description:
          "Con «Escritura china» en tradicional, un carácter que ya era correcto podía cambiar: el apellido 范 podía convertirse en 範. Ahora Glyvox no toca una frase que ya está en chino tradicional. Una frase escrita solo con caracteres comunes a ambas escrituras todavía puede cambiar; para evitarlo, añade el nombre a Vocabulario.",
      },
      {
        title: "Guardar audio ya no retrasa el dictado",
        description:
          "Mientras guardabas una grabación larga en un disco lento, los dictados nuevos tardaban en aparecer en Historial. Ya no tienen que esperar. También puedes detener el guardado, y Glyvox te pregunta antes de salir si un archivo aún se está guardando.",
      },
    ],
  },
  "0-38-9": {
    title: "Vocabulario en los subtítulos y más cambios de números detectados",
    changes: [
      {
        title:
          "Vocabulario también corrige subtítulos y transcripciones con marcas de tiempo",
        description:
          "Al elegir «Con marcas de tiempo», Transcribir no usaba tu vocabulario, así que un nombre que salía bien al dictar podía seguir mal en los subtítulos. Ahora las transcripciones nuevas lo usan, tanto en la app como en los archivos exportados. «Original» sigue mostrando lo que se reconoció. Las transcripciones terminadas no cambian: para aplicarles tu vocabulario, vuelve a transcribir la grabación.",
      },
      {
        title:
          "Glyvox detecta más números que el refinamiento cambió por error",
        description:
          "El refinamiento podía convertir $3.5M en $3.5B sin que Glyvox lo notara. Si usas «Enviar después de pegar» o «Revisar antes de pegar», ahora se detiene ante cambios como ese. Los días de la semana también se comparan, pero solo en chino, japonés, coreano e inglés. Aún no lo detecta todo: puede pasar por alto una unidad equivocada, como MB en lugar de GB, o un número pequeño que falta.",
      },
      {
        title:
          "La búsqueda ignora los acentos y las mayúsculas en todos los idiomas",
        description:
          "Al buscar reunion en Historial no aparecía Reunión, y con москва no aparecía Москва. Ahora la búsqueda de Historial, Transcribir, Vocabulario y Modelos no distingue acentos, mayúsculas ni caracteres de ancho completo o medio.",
      },
      {
        title: "Una versión más reciente de Parakeet TDT v3 (ONNX)",
        description:
          "Si instalaste este modelo antes de Glyvox 0.35.0, sigues teniendo sus archivos antiguos. Ahora Modelos ofrece la versión más reciente, que cometió menos errores en las pruebas de Glyvox. La descarga ocupa 671,6 MB y solo empieza cuando haces clic en «Descargar». Mientras tanto, puedes seguir dictando con la versión que tienes.",
      },
    ],
  },
  "0-38-8": {
    title: "Correcciones en Vocabulario y en las grabaciones largas",
    changes: [
      {
        title:
          "Vocabulario corrige nombres escritos junto a chino, japonés o coreano",
        description:
          "Una palabra mal reconocida en letras latinas no se reemplazaba si estaba pegada a texto en chino, japonés, tailandés o coreano, como en 打開glivox看看. Ahora ya no hace falta un espacio.",
      },
      {
        title: "Vocabulario busca primero la coincidencia más larga",
        description:
          "Si añadías cloud como forma mal reconocida de Claude, Glyvox escribía «Google Claude Run» aunque Google Cloud Run también estuviera en tu vocabulario. Ahora la coincidencia más larga va primero, así que Google Cloud Run se queda como está. Vocabulario sigue sin tener en cuenta el contexto: si Google Cloud Run no está en tu vocabulario, su Cloud se reemplaza.",
      },
      {
        title:
          "En idiomas como el ruso y el griego, solo se reemplazan palabras completas",
        description:
          "Vocabulario podía cambiar una parte de una palabra más larga y, en cambio, no reconocer una que empezara por mayúscula. Ahora solo reemplaza palabras completas, empiecen o no por mayúscula. Si una palabra tiene otras terminaciones, añade también esas formas a Vocabulario.",
      },
      {
        title:
          "Con marcas de tiempo, el habla se divide en puntos más silenciosos",
        description:
          "Al elegir «Con marcas de tiempo», los modelos de voz de este Mac, salvo Whisper, cortaban las intervenciones largas a intervalos fijos, incluso en mitad de una palabra, que podía perderse o salir mal. Ahora Glyvox busca un punto silencioso, igual que al dictar. Si nadie hace una pausa, un corte aún puede caer en mitad de una palabra.",
      },
      {
        title: "Más tiempo para las grabaciones largas en un Mac más lento",
        description:
          "Con «Solo texto», Glyvox transcribe las grabaciones largas por partes. Todas tenían el mismo límite de tiempo, así que un Mac más lento podía no terminar una parte, y con «Reanudar» esa parte empezaba de nuevo. Ahora las partes más largas tienen más tiempo. Un Mac muy lento aún puede no terminar.",
      },
      {
        title: "Un MP3 largo ya no se confunde con uno de más de dos horas",
        description:
          "Algunos MP3 no indican su duración. Glyvox se guiaba por una estimación y podía rechazar un archivo largo normal. Ahora calcula primero la duración exacta. El límite sigue siendo de dos horas.",
      },
      {
        title: "Un aviso de cuándo OpenRouter puede retirar tu modelo de voz",
        description:
          "OpenRouter indica para algunos modelos de voz una fecha después de la cual puede retirarlos. Después de dictar con uno de ellos, Inicio, Modelos y glyvox doctor ahora muestran la fecha, como ya hacían con los modelos de refinamiento. El 25 de diciembre de 2026 solo la tenía fish-audio/transcribe-1: el 31 de diciembre de 2026. Si lo usas, elige otro modelo antes de que pase ese día.",
      },
    ],
  },
  "0-38-7": {
    title: "Mantén pulsado Esc para cancelar una grabación",
    changes: [
      {
        title: "Pulsar Esc un momento ya no descarta la grabación",
        description:
          "Cuando grabas sin mantener pulsado el atajo, ahora se cancela manteniendo pulsado Esc. Si solo lo pulsas un momento, la ventana de grabación te lo recuerda.",
      },
      {
        title:
          "Menos falsas alarmas cuando el refinamiento escribe los números con cifras",
        description:
          "El refinamiento puede escribir «cincuenta por ciento» como 50 %. Si usabas «Enviar después de pegar» o «Revisar antes de pegar», Glyvox podía tomarlo por otro número y no enviar el texto, o pedirte que lo revisaras. Ahora compara lo que significan los números, no cómo están escritos. En idiomas como el chino, el japonés, el coreano o el ruso, al dictar solo un teléfono, un porcentaje, una hora o una dirección de correo, también podía pegarse el texto sin procesar. Ahora pasa menos. Glyvox aún puede equivocarse con algunas fechas, horas y unidades, y no siempre detecta un número que ha cambiado.",
      },
      {
        title:
          "Glyvox comprueba si el refinamiento omitió la mayor parte de lo que dijiste",
        description:
          "Un modelo de refinamiento puede reducir un dictado largo a una o dos frases. Con el perfil Limpio y sus instrucciones predeterminadas, Glyvox ahora usa el texto sin procesar cuando lo detecta, y te avisa. No puede detectar todos los casos.",
      },
    ],
  },
  "0-38-6": {
    title: "Sabrás cuándo no se grabó lo que dijiste",
    changes: [
      {
        title: "Glyvox te avisa si pulsas el atajo y no se graba nada",
        description:
          "Glyvox graba un solo dictado a la vez. Si pulsabas el atajo mientras aún procesaba el anterior, no se grababa nada y nada te lo decía. Ahora la ventana de grabación muestra «No se graba» al momento y, cuando termina el dictado anterior, Glyvox te pide que lo repitas. Si usas «Retardo de activación», la pulsación ya no se pierde cuando el dictado anterior termina durante ese retardo.",
      },
      {
        title: "Un aviso cuando el micrófono se corta en Transcribir",
        description:
          "Si el micrófono dejaba de enviar audio durante una grabación de Transcribir, el resto se grababa sin tu voz y solo lo mencionaba «Detalles de la grabación». Ahora, si faltan tres segundos o más, Glyvox te lo dice cuando la grabación se detiene, y desde qué momento. Lo que falta no se puede recuperar. Con el micrófono silenciado normalmente no hay aviso. Si el audio de las apps termina antes, solo lo indica «Detalles de la grabación».",
      },
      {
        title:
          "Un recordatorio de que en FaceTime y Teléfono puede faltar la otra persona",
        description:
          "Al grabar una llamada de FaceTime, o una llamada del iPhone que contestas en el Mac, puede faltar la voz de la otra persona, incluso con «Todas las apps». Ahora Glyvox te lo dice antes de empezar si has elegido FaceTime o Teléfono, o si uno de los dos está abierto y has elegido «Todas las apps». Si abres uno después, mientras grabas todas las apps, la ventana de grabación te avisa una vez. Es solo un recordatorio: la otra persona puede seguir faltando. En macOS 26 o posterior también te indica «Grabación de llamada», la opción de Apple para grabar a ambos, que no está disponible en todas las regiones.",
      },
      {
        title: "Las grabaciones sin nombre siguen el idioma de la interfaz",
        description:
          "En Transcribir, una grabación a la que no habías puesto nombre se llamaba «Recording» o «Imported Recording» en todos los idiomas. Ahora, con la interfaz en español, aparece como «Grabación» o «Grabación importada», también en el archivo de texto que exportas y en el nombre sugerido al exportar una transcripción, y puedes buscarla así. Los nombres que has puesto tú no cambian. Los archivos JSON y el comando glyvox conservan el nombre en inglés.",
      },
      {
        title:
          "El estado de carga se muestra bien al volver a cargar un modelo",
        description:
          "En raras ocasiones, si se detenía la carga de un modelo de voz y se volvía a cargar el mismo enseguida, Inicio y Modelos dejaban de indicar que se estaba cargando. El dictado no se veía afectado.",
      },
    ],
  },
  "0-38-5": {
    title:
      "Menos avisos erróneos de «Dictado copiado» en Mail y Documentos de Google",
    changes: [
      {
        title: "Glyvox comprueba que tus palabras llegaron en Mail",
        description:
          "En el cuerpo de un correo que escribes en Mail, Glyvox no podía ver el texto que pegaba, así que podía mostrar «Dictado copiado» aunque tus palabras ya estuvieran ahí. Ahora compara el correo justo antes y después de pegar. Si tus palabras se han añadido, Glyvox no muestra ningún mensaje y lo que habías copiado antes vuelve al portapapeles. Lo que lee para comprobarlo no sale de tu Mac ni se guarda. «Dictado copiado» sigue apareciendo si Glyvox no encuentra tus palabras, si Mail tarda en responder o si el correo supera los 50.000 caracteres, incluido el texto al que respondes.",
      },
      {
        title:
          "Menos avisos de «Dictado copiado» en Documentos y Hojas de cálculo de Google",
        description:
          "Documentos y Hojas de cálculo de Google no dejan que Glyvox vea el texto que pega, así que podía mostrar «Dictado copiado» aunque tus palabras ya estuvieran ahí. Ahora, cuando reconoce que escribes en un documento, o que hay una celda seleccionada sin editar, Glyvox no muestra ningún mensaje y el Historial indica «Pegado, sin confirmar». Lo que habías copiado antes vuelve al portapapeles, igual que con Warp. «Shift para enviar» no pulsa Return en Documentos ni en Hojas de cálculo, porque añadiría una línea o saldría de la celda. Glyvox no puede saber si no se pegó nada, por ejemplo en un documento que solo puedes ver. Si tus palabras no están, cópialas desde el Historial.",
      },
      {
        title:
          "Un aviso de cuándo OpenRouter puede retirar tu modelo de refinamiento",
        description:
          "OpenRouter indica para algunos modelos una fecha después de la cual puede retirarlos. Si refina tus dictados con uno de ellos, Inicio, Modelos y glyvox doctor ahora te dicen la fecha. Glyvox solo consulta a OpenRouter después de entregar un texto refinado allí, así que no verás la fecha hasta después de tu próximo dictado refinado. Cuando recibe la respuesta, no vuelve a preguntar por ese modelo durante un día. La consulta solo menciona el modelo y no incluye tus palabras ni tu clave de API. Es posible que OpenRouter mantenga el modelo después de esa fecha. Si lo retira, tus palabras se pegan sin refinar hasta que elijas otro modelo. Glyvox no cambia de modelo por ti.",
      },
    ],
  },
  "0-38-4": {
    title: "Menos avisos erróneos de «Dictado copiado» en las terminales",
    changes: [
      {
        title: "Menos avisos erróneos de «Dictado copiado» en las terminales",
        description:
          "En la terminal integrada de VS Code y Cursor, Glyvox no puede ver el texto que pega, así que mostraba «Dictado copiado» aunque tus palabras hubieran llegado. En Terminal e iTerm2 podía pasar lo mismo si un programa mostraba el texto de otra forma, por ejemplo resumiendo un pegado largo en una línea. Ahora, si no puede confirmar un dictado en alguna de estas cuatro terminales, Glyvox no muestra ningún mensaje y el Historial indica «Pegado, sin confirmar». Lo que habías copiado antes vuelve al portapapeles, igual que con Warp y Ghostty. En los editores de VS Code y Cursor no cambia nada: Glyvox sigue comprobando que el texto ha llegado. Si tienes activado «Enviar en terminales que no pueden confirmar», enviar con Shift pulsa ahora Return también en estas terminales. Si el texto no está en la terminal, cópialo desde el Historial.",
      },
      {
        title: "La configuración te dice cuándo puedes probar el dictado",
        description:
          "El paso de práctica te pedía usar el atajo aunque el modelo de voz todavía se estuviera descargando, cuando aún no podía responder. Ahora indica que podrás probarlo en cuanto el modelo esté listo y, si la descarga permite calcularlo, cuánto falta más o menos. Si antes tienes que hacer algo, por ejemplo porque falló una descarga, te pide completar ese paso. Cuando puedes empezar, vuelven las instrucciones del atajo y VoiceOver las lee.",
      },
      {
        title: "La práctica explica qué hacer si sueltas demasiado pronto",
        description:
          "Si al practicar solo tocabas el atajo un instante, Glyvox no decía nada o te sugería acercarte al micrófono. Ahora te indica que lo mantengas pulsado mientras hablas. Si el atajo está en «Alternar», te indica que hables primero y vuelvas a pulsarlo al terminar. Si el modelo de voz todavía se está cargando, también te lo dice.",
      },
      {
        title: "La configuración indica dónde encontrar Glyvox después",
        description:
          "El último paso indica ahora que Glyvox sigue en la barra de menús cuando cierras la ventana. «Abrir al iniciar sesión», tanto en la configuración guiada como en Ajustes, explica qué pasa si está desactivado: después de cada reinicio, tienes que abrir Glyvox para que el atajo funcione. Tu elección no cambia.",
      },
    ],
  },
  "0-38-3": {
    title: "Los cambios sin guardar de una transcripción se conservan al salir",
    changes: [
      {
        title:
          "Los cambios sin guardar de una transcripción se conservan al salir",
        description:
          "Si se abría otra página mientras editabas una transcripción, por ejemplo desde la barra de menús o porque un dictado no podía empezar, se perdían los cambios sin guardar. Ahora siguen ahí cuando vuelves a abrir esa transcripción, y su tarjeta en Transcribir indica «Cambios sin guardar». Glyvox pregunta antes de cerrarse. Si entretanto la misma parte ha cambiado en otro sitio, el editor te avisa antes de que guardar la reemplace.",
      },
      {
        title: "Puedes salir de Glyvox con una ventana abierta",
        description:
          "Con el editor de transcripciones, los detalles de un modelo o una ventana parecida abiertos, Salir no hacía nada ni explicaba por qué. Cerrar la sesión e instalar una actualización se detenían por lo mismo. Ahora Glyvox se cierra, y pregunta antes si se perdería algo.",
      },
      {
        title: "El atajo indica qué está haciendo Glyvox",
        description:
          "Si pulsabas el atajo mientras Transcribir descargaba un modelo, creaba un resumen o guardaba una grabación, Glyvox te pedía que esperaras a una transcripción o que detuvieras una grabación. Ahora indica lo que está en curso de verdad, también al iniciar un dictado desde Atajos de Apple.",
      },
      {
        title: "Eliminar el historial cuenta aparte las transcripciones",
        description:
          "Antes de eliminar el historial, Glyvox llamaba dictado a todo lo que había en él, aunque solo transcribieras archivos. Ahora la confirmación muestra por separado cuántos dictados y cuántas transcripciones hay, y cuenta cada versión de una transcripción. Al eliminar archivos de audio, también indica si el tamaño incluye grabaciones interrumpidas o archivos que Transcribir no ha terminado.",
      },
      {
        title:
          "Otros dos navegadores en los que nunca se envía automáticamente",
        description:
          "0.38.2 no reconocía como navegadores las versiones recientes de LibreWolf y ungoogled-chromium. Si habías añadido una regla para uno de ellos, «Enviar automáticamente» todavía podía pulsar Return en una página web. Ya no lo hace.",
      },
      {
        title:
          "Los comandos glyvox avisan si un archivo ya puede tener tu texto",
        description:
          "Si un perfil añade tus dictados a un archivo y la escritura se interrumpe a medias, glyvox dictate stop indica ahora que el texto puede estar ya en él. Así tú o tu agente de IA podéis mirar el archivo antes de añadir nada otra vez. En 0.38.2, open, cleanup request y record start podían terminar con el código 6 porque una transcripción tenía cambios sin guardar. Ahora vuelven a ejecutarse. Los comandos que cambiarían esa transcripción siguen terminando con 6.",
      },
      {
        title: "glyvox status y doctor dan más detalles",
        description:
          "glyvox status distingue ahora entre guardar una grabación, crear un resumen y descargar un modelo. glyvox doctor avisa si la skill de Glyvox en Claude Code o Codex es de una versión anterior. glyvox updates check responde enseguida aunque la ventana de actualización esté abierta. Antes esperaba a que la cerraras. Si escribes tus propios scripts, docs/cli.md en GitHub enumera los campos y valores nuevos. Si un agente de IA usa Glyvox, elige «Actualizar skill» en Ajustes.",
      },
      {
        title: "La barra de menús muestra cuándo hay una versión nueva",
        description:
          "La ventana de actualización podía abrirse detrás de tus otras apps, así que era fácil no ver una versión nueva. Ahora el icono de la barra de menús muestra un pequeño punto y el menú empieza por «Actualizar a» y el número de versión. Elígelo para ver las novedades e instalarla. Si las actualizaciones se descargan automáticamente, el menú indica qué versión se instalará al salir de Glyvox. Elígela si no quieres esperar.",
      },
      {
        title:
          "Si falla la búsqueda de actualizaciones, ya no hay que esperar un día",
        description:
          "Si Glyvox estaba ocupado o sin conexión al buscar una versión nueva, esperaba otro día para volver a intentarlo, y Ajustes indicaba que acababa de comprobarlo. Ahora lo intenta de nuevo poco después de quedar libre y con conexión. Si instalas una actualización durante un dictado, una grabación o una transcripción, Glyvox explica ahora a qué está esperando.",
      },
    ],
  },
  "0-38-2": {
    title: "El envío automático se queda en las apps de IA",
    changes: [
      {
        title: "«Enviar automáticamente» solo funciona en apps de IA",
        description:
          "«Enviar automáticamente» está pensado para apps de IA, pero también pulsaba Return en cualquier app que Glyvox no reconociera como navegador, correo o chat, así que un mensaje podía salir antes de que lo leyeras. Ahora solo envía en las apps de IA que Glyvox conoce, los editores de código y las terminales. Para usarlo en otra app, como ChatGPT instalado como app web, añade una regla para esa app en «Perfil según la app» y elige el mismo perfil. En los navegadores y en las apps de correo y chat conocidas nunca se envía automáticamente, ni siquiera con una regla. En las demás apps, y en terminales que no pueden confirmar el pegado, como Warp, Glyvox pega el texto y te avisa una vez de que no se ha enviado.",
      },
      {
        title: "Puedes detener el envío hasta que se pulse Return",
        description:
          "Después de pegar, ahora puedes detener el envío hasta el momento en que Glyvox pulsa Return: con Esc, con «Cancelar dictado» en Atajos de Apple o con glyvox dictate cancel. El texto pegado se queda. Antes solo servía Esc, y no en el último momento. Una vez pulsado Return, ya no se puede deshacer. «Detener dictado» y «Cancelar dictado» devuelven además lo que han hecho. «Iniciar dictado» ya no indica que ha funcionado mientras termina la grabación anterior, y avisa si el modelo de voz aún se está cargando.",
      },
      {
        title: "El atajo de edición ya no comparte el nombre de la app",
        description:
          "Aunque «Leer el contexto de la app» estuviera desactivado, el atajo de edición también indicaba a tu proveedor de refinamiento el nombre y el tipo de la app donde estaba el texto. Ya no lo hace.",
      },
      {
        title: "El registro ya no muestra el nombre del micrófono",
        description:
          "El formulario para informar de errores pide el registro (log) de Glyvox. En él aparecían el nombre de tu micrófono, la app en la que dictabas y dónde está instalado Claude Code, datos que pueden incluir tu nombre. Ahora quedan ocultos. Las entradas de versiones anteriores pueden mostrarlos todavía, así que lee el registro antes de compartirlo.",
      },
      {
        title: "Menos conexiones y ajustes más claros",
        description:
          "Al abrir Nube en Modelos, Glyvox se conectaba a OpenRouter aunque no lo usaras. Ahora solo se conecta si eliges OpenRouter o ya lo usas. Cuando Glyvox ejecuta Claude Code para refinar tus palabras, desactiva sus estadísticas de uso y sus informes de errores. Ajustes explica ahora mejor qué envía «Leer el contexto de la app» y que el texto en directo de un modelo en línea envía tu audio mientras hablas, aunque después canceles.",
      },
      {
        title: "Los archivos y scripts indican lo que pasó de verdad",
        description:
          "Si otro programa mantiene ocupado un archivo, Glyvox deja de esperar a los 10 segundos y conserva el texto en Historial. Antes podía esperar sin límite, y si salías entonces, el texto podía perderse. Un script que ha terminado ya no aparece como fallido por algo que dejó en segundo plano. {app} en la ruta de un archivo es ahora el nombre de la app que estaba delante al empezar a grabar, no Unknown App.",
      },
      {
        title: "Los mensajes ya no te envían a buscar algo que no existe",
        description:
          "Glyvox podía pedirte que recuperaras una grabación que nunca empezó, o que copiaras de Historial un texto que no se había guardado allí. Al salir, ahora explica qué pasa con un archivo que estás añadiendo o un resumen en curso. Si no se pueden leer tus perfiles o tu vocabulario, «Volver a cargar» lee el archivo de nuevo. El botón «Reintentar guardar» que aparecía antes no hacía nada.",
      },
      {
        title: "Los comandos glyvox dicen lo que ya está hecho",
        description:
          "Cuando un comando se interrumpe o se queda a medias, el error indica ahora lo que ya está hecho, por ejemplo qué transcripción sigue en Glyvox. Así puedes recoger el resultado, tú o tu agente de IA, sin transcribir otra vez. Los comandos tampoco tocan una transcripción que tienes abierta en Glyvox con cambios sin guardar. Algunos resultados y códigos de salida han cambiado: por ejemplo, si el resultado que quieres recoger ya no está, el código es 7 y no 0. Si escribes tus propios scripts, docs/cli.md en GitHub enumera los códigos de salida que han cambiado. Si un agente de IA usa Glyvox, elige «Actualizar skill» en Ajustes.",
      },
    ],
  },
  "0-38-1": {
    title: "Las transcripciones terminadas siguen terminadas",
    changes: [
      {
        title: "Las transcripciones terminadas siguen terminadas",
        description:
          "Si Glyvox no podía eliminar la copia del audio en Soniox, una transcripción que ya tenía todo el texto podía aparecer como fallida. Ahora sigue terminada, y Glyvox elimina la copia más tarde. Las que se marcaron por error se corrigen al abrir Glyvox.",
      },
      {
        title: "La confirmación al eliminar dice lo que de verdad se conserva",
        description:
          "Al eliminar una transcripción, una grabación o un dictado, la confirmación solo menciona la grabación o la transcripción relacionada si existe. Antes podía decir que algo se conservaba aunque no quedara nada.",
      },
      {
        title: "Inicio e Historial muestran los dictados guardados más tarde",
        description:
          "Si un dictado no se podía guardar y un intento posterior funcionaba, podía faltar en Inicio y en la página Historial abierta. Ahora ambas se actualizan enseguida. Inicio también se actualiza cuando eliminas un dictado con el comando glyvox.",
      },
    ],
  },
  "0-38-0": {
    title: "Nuevos modelos de voz en línea que ya puedes elegir",
    changes: [
      {
        title: "Cinco nuevos modelos de voz en línea",
        description:
          "Modelos ofrece ahora Soniox v6, AssemblyAI-STT-3.7, Scribe v3 de ElevenLabs, Gemini Transcribe 1 y Voxtral Mini Transcribe 3 (Preview) de Mistral. Cada uno funciona con la clave de voz que ya guardaste para ese proveedor. En Transcribir, «Con marcas de tiempo» te deja elegir Soniox v6 o v5. Glyvox mantiene tu modelo actual hasta que elijas otro.",
      },
      {
        title: "Tu vocabulario, fuera de AssemblyAI-STT-3.7 si quieres",
        description:
          "AssemblyAI cobra 0,21 US$ por hora de audio con este modelo, o 0,26 US$ cuando Glyvox envía tu vocabulario. Para no enviarlo, desactiva «Vocabulario en el reconocimiento de voz» en Ajustes. Ese interruptor no cambia lo que reciben otros modelos en línea.",
      },
      {
        title: "Los avisos dicen qué modelo viene después",
        description:
          "Soniox sustituye la v5 el 1 de febrero de 2027, y AssemblyAI prevé sustituir Universal-3.5 Pro el 1 de marzo de 2027. Modelos dice ahora que puedes elegir ya el nuevo modelo o no hacer nada. GPT-4o Transcribe, GPT-4o Mini Transcribe y Voxtral Mini Transcribe, en cambio, dejarán de funcionar. Si usas uno de ellos con una clave de OpenAI o Mistral, el aviso indica ahora el sustituto del proveedor. AssemblyAI ya no incluye Universal-3.6 Pro (Preview) en su lista, así que Glyvox solo lo muestra si ya lo usas.",
      },
      {
        title: "Las listas se abren en el modelo que usas",
        description:
          "Si tu modelo de voz está muy abajo en una lista larga de Modelos, la lista se abre ahora en ese punto y no al principio. Los detalles de un modelo explican su precio por hora de audio, igual que la lista, y la fecha de retirada es más fácil de encontrar.",
      },
      {
        title: "Inicio muestra lo que falta",
        description:
          "Inicio te invita ahora a dictar solo cuando todo está listo. Hasta entonces, sus botones dicen adónde llevan: «Abrir Modelos», «Obtener modelo» o «Añadir clave de API».",
      },
      {
        title: "Más fácil de leer",
        description:
          "Los porcentajes de «Tiempos de dictado», en Inicio, se distinguen mejor, y las cifras de Inicio tienen más espacio con los tamaños de texto más grandes. Cuando «Revisar antes de pegar» encuentra más de cuatro puntos que comprobar, muestra en cuál estás, por ejemplo 3 de 12. Con «Neumorfismo» en modo oscuro, los interruptores desactivados se ven mucho mejor.",
      },
      {
        title: "Historial vuelve a abrirse sin perder tus palabras",
        description:
          "Si Glyvox no podía abrir Historial, por ejemplo porque el disco estaba lleno, un mensaje te pedía reiniciar. Con eso se habrían perdido los dictados que aún no se habían guardado. Ahora hay un solo mensaje, y «Reintentar guardar» abre Historial y los guarda. Después puedes grabar, importar y crear resúmenes sin reiniciar, y al eliminar una transcripción también se elimina su audio si sigue en Soniox.",
      },
      {
        title: "La configuración y la práctica respetan lo que elegiste",
        description:
          "La configuración guiada y la práctica ya no cambian el refinamiento, la salida ni el modelo de voz que elegiste. Si se descargan varios modelos de voz, se usa el último que elegiste.",
      },
      {
        title: "El restablecimiento comprueba que no queda nada",
        description:
          "Al restablecer la app, Glyvox comprueba ahora que tus ajustes, claves y archivos se han eliminado de verdad, y ofrece Reintentar cuando macOS no ha podido eliminarlos.",
      },
      {
        title: "Los ajustes coinciden con lo que hace Glyvox",
        description:
          "Claude Code y Codex siempre tienen al menos 60 segundos para refinar, pero «Tiempo de espera» podía mostrar menos. Ahora muestra el tiempo real. «Datos y restablecimiento» dice ahora que eliminar el historial y los archivos de audio también elimina tus dictados. Transcribir ya no dice que las grabaciones se quedan en este Mac, porque un modelo en línea recibe el audio que subes.",
      },
    ],
  },
  "0-37-7": {
    title: "Un aviso antes de que se retire tu modelo de refinamiento",
    changes: [
      {
        title: "Un aviso antes de que se retire un modelo de refinamiento",
        description:
          "OpenAI retira GPT-4o, GPT-4o Mini, GPT-4.1 y GPT-4.1 Mini el 14 de enero de 2027, y otros modelos más adelante. Si Glyvox refina con uno de ellos, Inicio ahora indica el día, y Modelos lo muestra debajo del modelo. Glyvox no cambia de modelo por ti. A partir de ese día, tus palabras se pegan sin refinar hasta que elijas otro modelo, y el mensaje dice que es posible que el modelo se haya retirado.",
      },
      {
        title: "Ninguna grabación empieza mientras no estás",
        description:
          "Con el Mac bloqueado, en reposo o en uso por otro usuario, ningún atajo ni comando inicia un dictado, y un agente de IA no puede iniciar una grabación. Una grabación de Transcribir sigue tras la pantalla de bloqueo, pero cambiar a otro usuario ahora la detiene y guarda lo grabado.",
      },
      {
        title: "El Nova-3 multilingüe de Deepgram acepta chino",
        description:
          "Nova-3 · Multilingual reconoce 54 idiomas, incluidos el mandarín y el cantonés, pero Glyvox solo conocía diez y rechazaba el chino. Ahora puedes usarlos todos. Nova-3 · Single language también ofrece 100 idiomas en lugar de 60.",
      },
      {
        title: "Precios al día de los modelos de voz en línea",
        description:
          "Los precios de Modelos se volvieron a comprobar con todos los proveedores el 24 de diciembre de 2026. ElevenLabs cuesta 0,20 US$ por hora, no 0,22 US$. Los modelos de Speechmatics, xAI y Gemini, y la mayoría de los de OpenRouter, ahora muestran un precio por hora en lugar de Ver precios. Precios y rendimiento también indica qué día se comprobó cada modelo.",
      },
      {
        title: "Esfuerzo de razonamiento y Modo rápido, según el modelo",
        description:
          "En algunos modelos de refinamiento recientes, Glyvox ofrecía un nivel de Esfuerzo de razonamiento o un interruptor de Modo rápido que el proveedor no acepta, o no mostraba un nivel que sí acepta. Ahora ambos siguen las listas de los propios proveedores. Tu elección guardada se mantiene, y Glyvox envía el nivel más cercano que acepta el modelo.",
      },
    ],
  },
  "0-37-6": {
    title: "Las grabaciones conservan su micrófono y tus palabras",
    changes: [
      {
        title: "Bloquear el Mac termina el dictado",
        description:
          "Antes, un dictado seguía grabando tras la pantalla de bloqueo. Ahora se detiene cuando bloqueas el Mac. Lo que dijiste se transcribe igualmente, se copia y se guarda en Historial, y nunca se envía por ti. Con el Mac bloqueado, en reposo o en uso por otro usuario, Atajos de Apple y el comando glyvox no pueden iniciar un dictado y explican el motivo. La pantalla ya no se apaga por inactividad mientras dictas. Las grabaciones de Transcribir continúan con el Mac bloqueado.",
      },
      {
        title: "Una grabación sigue con su micrófono",
        description:
          "Con Predeterminado del sistema, si tu micrófono dejaba de enviar audio después de que macOS cambiara a otro, la grabación seguía con el otro micrófono sin avisarte. Ahora Glyvox solo vuelve a abrir el micrófono con el que empezó. Si ya no está, te avisa y conserva lo que dijiste para que puedas reintentarlo.",
      },
      {
        title: "Los micrófonos que bajan su calidad siguen grabando",
        description:
          "Algunos micrófonos USB pasan a una calidad de sonido más baja durante una grabación. Glyvox podía creer que ese micrófono no enviaba sonido, reiniciarlo una y otra vez y acabar diciendo que no llegó audio. Ahora le da el tiempo que necesita.",
      },
      {
        title:
          "Si el micrófono se desconecta al terminar, ya no pierdes tus palabras",
        description:
          "Si el micrófono se desconectaba justo después de soltar el atajo, mientras Glyvox aún buscaba dónde poner el texto, lo que habías dicho desaparecía. Ahora se transcribe como siempre.",
      },
      {
        title: "Tu voz y el audio de la app van a la par",
        description:
          "Cuando Transcribir graba tu micrófono junto con una app, las pequeñas diferencias de tiempo podían acumularse hasta que los dos dejaban de coincidir. Ahora Glyvox las corrige mientras graba.",
      },
      {
        title:
          "Los modelos de voz en línea muestran una explicación, no un enlace",
        description:
          "En siete modelos de voz en línea, incluidos los de AssemblyAI, Gemini y Mistral, Precios y rendimiento, en Modelos, mostraba una dirección web en el lugar de la explicación. Ahora indica lo que conviene saber antes de elegir, por ejemplo cómo se elimina el audio que subes.",
      },
      {
        title: "Las descripciones coinciden con lo que hace Glyvox",
        description:
          "Algunas descripciones de Ajustes y Modelos no eran del todo correctas. Ahora indican que solo algunos servicios en línea reciben siempre tu Vocabulario, que un modelo también se descarga de la memoria cuando al Mac le queda poca y que puedes detener una limpieza interrumpida.",
      },
    ],
  },
  "0-37-5": {
    title: "Lo que escribes, salir y los atajos son más fiables",
    changes: [
      {
        title: "El texto sin guardar se conserva al salir de la página",
        description:
          "Si salías de Perfiles o Vocabulario mientras escribías, o cerrabas la ventana, se perdía lo que no habías guardado. Ahora sigue ahí cuando vuelves, y Glyvox pregunta antes de cerrarse. Un nombre de perfil que ya existe se queda en su campo con el motivo.",
      },
      {
        title: "Al salir se indica qué se perdería",
        description:
          "La pregunta antes de salir mencionaba todos los tipos de trabajo a la vez. Ahora solo muestra lo que está sin terminar, empezando por lo que se perdería, e indica si el dictado en curso se guardará en el Historial. Si al responder hay algo más que se perdería, vuelve a preguntar.",
      },
      {
        title: "Al salir se detiene un script que sigue en marcha",
        description:
          "Si envías los dictados a un script, el que seguía en marcha continuaba después de salir de Glyvox y su texto podía faltar en el Historial. Ahora Glyvox espera hasta cinco segundos, detiene el script y guarda el texto.",
      },
      {
        title: "La grabación termina cuando dejas el Mac",
        description:
          "Si el Mac entraba en reposo o cambiaba a otro usuario, una grabación podía continuar. Ahora todo dictado se detiene ahí y lo que dijiste se transcribe igualmente. Con la pantalla bloqueada, el texto se copia en lugar de pegarse. Si mantienes pulsado un atajo, la grabación también termina al cambiar el atajo o pasar a un campo de contraseña.",
      },
      {
        title: "Los atajos que comparten teclas funcionan juntos",
        description:
          "Atajos como ⌃⌥ y ⌃⌥E podían interrumpirse entre sí o iniciarse dos veces. Ahora cada pulsación ejecuta una sola acción, y soltar una combinación más larga ya no inicia un dictado. Ajustes también avisa cuando un atajo impide que otro se inicie.",
      },
      {
        title: "Vocabulario guarda una sola entrada por palabra",
        description:
          "Se podía añadir dos veces la misma palabra, y Deshacer podía recuperar más de lo que acababas de eliminar. Ahora una palabra que ya tienes se queda en su campo con el motivo, y Deshacer solo recupera lo último que eliminaste.",
      },
      {
        title:
          "El proveedor de refinamiento elegido en la práctica se mantiene",
        description:
          "Si elegías otro proveedor de refinamiento en la barra de menús durante la práctica, Glyvox volvía después al anterior. Ahora mantiene tu elección.",
      },
      {
        title: "Eliminar datos ya no bloquea Glyvox",
        description:
          "Si una limpieza no podía empezar, por ejemplo con el disco lleno, o la base de datos del Historial estaba dañada, Glyvox podía quedarse bloqueado incluso después de volver a abrirlo. Ahora indica qué se eliminó y qué queda, y puedes reintentar o detener la limpieza. También puedes restablecer la app con la base de datos dañada.",
      },
      {
        title: "Los comandos y los editores abiertos ya no se sobrescriben",
        description:
          "Al guardar un prompt o una nota de idioma se podía reemplazar lo que el comando glyvox había cambiado mientras tanto. Ahora Glyvox te avisa antes y guarda solo lo que editaste.",
      },
    ],
  },
  "0-37-4": {
    title: "Salir, usar servicios en línea y cambiar de modelo es más fiable",
    changes: [
      {
        title: "Al salir se conservan las palabras que ya son texto",
        description:
          "Si salías mientras Glyvox refinaba o pegaba un dictado, su texto podía faltar en el Historial. Ahora Glyvox lo guarda antes de cerrarse y, una vez que confirmas, ya no puede empezar otra grabación.",
      },
      {
        title: "El dictado con un servicio en línea llega antes",
        description:
          "Con Soniox, AssemblyAI, Speechmatics o Gemini, Glyvox esperaba a que el proveedor eliminara tu grabación antes de pegar el texto. Ahora pega el texto enseguida y elimina la grabación en segundo plano. Si no lo consigue, por ejemplo sin conexión, lo intenta más tarde, incluso después de volver a abrir Glyvox.",
      },
      {
        title: "Cambiar de modelo de voz ya no se queda atascado",
        description:
          "Si cambiabas a otro modelo y volvías enseguida, el primero podía fallar hasta que abrías Glyvox de nuevo. Ahora se carga con normalidad. Un modelo que termina de descargarse mientras dictas se carga después, y volver a pedir uno ya instalado no hace que parezca que falta.",
      },
      {
        title: "Eliminar un modelo libera su memoria",
        description:
          "Un modelo eliminado seguía en la memoria hasta que Glyvox lo descargaba más tarde. Ahora se libera al momento. Al eliminar el último modelo Whisper también se quita un archivo compartido que ningún otro usa.",
      },
      {
        title:
          "Transcribir conserva las grabaciones y transcripciones que aún necesita",
        description:
          "Si el Mac se quedaba sin espacio o Glyvox se cerraba de forma inesperada, una transcripción iniciada con el comando glyvox podía perderse o aparecer dos veces. Ahora cada resultado se conserva una sola vez. Si una grabación se detiene porque el disco está lleno, Glyvox indica correctamente que se ha guardado.",
      },
      {
        title: "Los hablantes sin nombre siguen tu idioma",
        description:
          "En Transcribir, un hablante sin nombre aparecía siempre en inglés como «Speaker 1». Ahora se muestra en el idioma de la app, también en lo que copias y exportas.",
      },
    ],
  },
  "0-37-3": {
    title: "Tus grabaciones y transcripciones, mejor protegidas",
    changes: [
      {
        title:
          "Volver a pulsar el atajo enseguida ya no te hace perder lo que dijiste",
        description:
          "Si soltabas el atajo mientras Glyvox aún buscaba dónde poner el texto y luego lo pulsabas y soltabas otra vez, tus palabras desaparecían sin ningún aviso. Ahora se conservan y se entregan como siempre. Esc sigue cancelando el dictado.",
      },
      {
        title: "Los fallos se explican aunque sigas dictando",
        description:
          "Si fallaba un script o «Añadir a un archivo» y ya habías empezado el siguiente dictado, no llegabas a ver el motivo. Ahora Glyvox te lo dice al terminar el dictado más reciente e indica la hora del que falló. También te avisa si el micrófono se queda sin sonido justo después de empezar.",
      },
      {
        title: "Perder los ajustes ya no elimina grabaciones",
        description:
          "Si los ajustes de Glyvox se perdían o se dañaban pero tus datos seguían ahí, «Conservar grabaciones» volvía a «Desactivado» y, al abrir Glyvox de nuevo, se eliminaban las grabaciones de tus dictados. Ahora solo se eliminan si tú has elegido «Desactivado» o un plazo.",
      },
      {
        title: "Las grabaciones se conservan al mover o restaurar datos",
        description:
          "Si faltaba la carpeta de grabaciones al abrir Glyvox, estas perdían su vínculo con el Historial y después se eliminaban. Si restaurabas una copia anterior del Historial, las grabaciones más recientes se eliminaban al volver a abrir Glyvox. Ahora se conservan. Devuelve la carpeta a su sitio y podrás reproducirlas de nuevo. Las que no figuran en la copia anterior siguen en tu Mac, pero no aparecen en Glyvox.",
      },
      {
        title: "Una transcripción ilegible ya no oculta las demás",
        description:
          "Si una transcripción estaba dañada o venía de una versión más reciente de Glyvox, Transcribir no podía mostrar ninguna y «Eliminar historial» fallaba. Ahora las demás aparecen como siempre y Transcribir te dice cuántas no se pudieron leer. Esas siguen guardadas hasta que las elimines.",
      },
      {
        title: "Las grabaciones largas dejan espacio para guardarse",
        description:
          "Guardar una grabación de Transcribir requiere espacio adicional en el disco. En un Mac casi lleno, una grabación larga podía agotar ese espacio y no se podía guardar hasta que liberabas más. Ahora se detiene cuando aún queda suficiente y te dice por qué.",
      },
      {
        title: "Las grabaciones vacías ya no se quedan en Transcribir",
        description:
          "Si una grabación se interrumpía antes de recibir sonido, se quedaba en Transcribir y «Recuperar grabación» solo mostraba un error. Ahora Glyvox te dice que no se grabó nada y la quita.",
      },
      {
        title:
          "Los perfiles y el vocabulario ya no se sustituyen si no se pueden abrir",
        description:
          "Si Glyvox no podía abrir tus perfiles o tu vocabulario, apartaba el archivo y empezaba de cero, aunque no tuviera ningún problema. Ahora lo deja en su sitio y no lo sobrescribe. También conserva lo que haya añadido una versión más reciente de Glyvox.",
      },
    ],
  },
  "0-37-2": {
    title: "Errores que te dicen qué hacer",
    changes: [
      {
        title: "Los errores explican qué pasó y qué hacer",
        description:
          "Algunos errores solo mostraban un código o un mensaje técnico en inglés. Ahora dicen qué falló, si tu texto o tu grabación están a salvo y qué hacer después. Los detalles técnicos van al final, entre paréntesis. Si falla el refinado y se pegan tus palabras originales, también ves el motivo, como una clave rechazada o una cuota agotada.",
      },
      {
        title: "Los dictados largos se unen mejor",
        description:
          "Los modelos de voz de este Mac transcriben los dictados largos por partes. Un corte podía caer en mitad de una palabra y perderla, y el texto en directo podía dejar un punto o un espacio de más entre dos partes. Ahora Glyvox corta en lugares más silenciosos y une las partes igual en todos los casos. Aún puede perderse una palabra en un corte, pero ocurre menos.",
      },
      {
        title: "Ajustes descansa cuando cambias a otra app",
        description:
          "Si dejabas Ajustes abierto en las vistas previas de la ventana de grabación o de la animación del texto, seguían moviéndose detrás de otras apps y usaban el procesador. Ahora se detienen hasta que vuelves. La ventana de grabación también trabaja menos mientras dictas, con el mismo aspecto.",
      },
      {
        title: "Nada se corta con el texto más grande",
        description:
          "Con un tamaño de texto mayor, algunos títulos, indicaciones y detalles se cortaban o se partían en varias líneas. Ahora los menús ocupan solo el espacio que necesitan y el texto largo pasa a la línea siguiente.",
      },
      {
        title: "Los precios y porcentajes siguen tu región",
        description:
          "Los precios, los porcentajes y los decimales siempre se escribían al estilo estadounidense. Ahora usan la región de tu Mac, como 0,27 US$ en España. El tiempo de la ventana de grabación también.",
      },
      {
        title: "«Detalles de la grabación» avisa si el micrófono no captó nada",
        description:
          "Si el micrófono solo enviaba silencio durante toda una grabación de Transcribir, nada te decía que faltaba tu voz. Ahora lo indica «Detalles de la grabación».",
      },
    ],
  },
  "0-37-1": {
    title: "Más claro cuando algo no se grabó o no se guardó",
    changes: [
      {
        title: "Una grabación que se detiene sola ahora te avisa",
        description:
          "Si una grabación de Transcribir se detenía por un error, por falta de audio, por el reposo del Mac o por el límite de dos horas, solo lo decía la página Transcribir. Ahora la ventana de grabación te explica por qué se detuvo y dónde está el audio, y el menú muestra «Grabación detenida» hasta que lo mires. Si una app que elegiste grabar solo envió silencio, «Detalles de la grabación» indica ahora que no se recibió audio.",
      },
      {
        title:
          "Los problemas se muestran aunque ocultes la ventana de grabación",
        description:
          "Con «Ventana de grabación» en «Ninguno», nada te avisaba cuando fallaba el dictado o no se podía pegar el texto. Ahora esos mensajes aparecen durante cinco segundos. Las grabaciones y los resultados normales siguen ocultos.",
      },
      {
        title: "Un aviso cuando el micrófono se corta",
        description:
          "Si el micrófono se quedaba en silencio un momento y volvía, faltaba lo que habías dicho y nada te avisaba. Ahora Glyvox te lo dice cuando se pierde un segundo o más. El texto se pega igualmente, pero no se envía de forma automática ni sustituye el texto seleccionado.",
      },
      {
        title: "Un aviso cuando no se puede guardar en el Historial",
        description:
          "Si un dictado no se podía guardar en el Historial, solo lo decían las páginas Inicio e Historial. Ahora también te avisa la ventana de grabación, para que puedas copiar el texto antes de salir de Glyvox.",
      },
      {
        title:
          "Reintentar una grabación tras eliminar el historial conserva el texto",
        description:
          "Si eliminabas el historial y después reintentabas una grabación que seguía pendiente, podían perderse tanto el texto como el audio. Ahora el texto se guarda en el Historial y el audio se conserva hasta entonces.",
      },
      {
        title: "Se conservan las palabras que repites de verdad",
        description:
          "Si decías la misma palabra o frase muchas veces seguidas, algunos modelos de este Mac la dejaban una sola vez. Ahora Glyvox vuelve a escuchar esa parte y conserva las repeticiones que oye. Esa parte tarda más en transcribirse, y aún pueden aparecer repeticiones largas inventadas por un modelo.",
      },
      {
        title: "El tiempo ahorrado es más preciso en chino y japonés",
        description:
          "Inicio contaba cada carácter chino o japonés como si fuera una palabra, así que el tiempo ahorrado era demasiado alto. Ahora usa una velocidad de escritura para cada idioma: 60 caracteres chinos, 90 caracteres japoneses o 40 palabras por minuto. Puede que tu cifra baje, pero no se ha perdido ningún dictado. Tras la actualización, puede quedar en blanco un momento mientras Glyvox cuenta los dictados anteriores.",
      },
      {
        title: "Claude Code y Codex no dejan nada en marcha",
        description:
          "Después de refinar el texto, los programas que Claude Code o Codex habían iniciado podían seguir funcionando en segundo plano. Ahora Glyvox también los detiene. Los que abriste tú no se ven afectados.",
      },
      {
        title: "Un chino simplificado más claro",
        description:
          "Los textos en chino simplificado de Glyvox y de este sitio web se entienden mejor y usan los términos habituales en China continental.",
      },
    ],
  },
  "0-37-0": {
    title: "Abre Glyvox al iniciar sesión",
    changes: [
      {
        title: "Abre Glyvox al iniciar sesión",
        description:
          "Glyvox ya puede abrirse solo cuando inicias sesión en el Mac. Espera tu atajo en la barra de menús, sin abrir ninguna ventana ni cargar un modelo de voz hasta que dictas. Activa «Abrir al iniciar sesión» en Ajustes, en la sección Comportamiento, o en el último paso de la configuración guiada. Está desactivado hasta que lo hagas.",
      },
      {
        title: "El icono de la barra de menús avisa si no puedes dictar",
        description:
          "Si falta un permiso, un modelo de voz o una clave, o si tu atajo no puede funcionar, el micrófono de la barra de menús muestra ahora un pequeño signo de exclamación. La primera línea del menú explica qué pasa y te lleva al lugar donde puedes resolverlo. El signo desaparece en cuanto el dictado vuelve a funcionar.",
      },
      {
        title: "Transcribir muestra el progreso y el tiempo restante",
        description:
          "Con los modelos de este Mac, «Solo texto» no mostraba ningún progreso en los archivos de menos de 10 minutos, y en los más largos solo avanzaba cada 10 minutos de audio. Ahora la barra avanza de forma continua con archivos de cualquier duración y, cuando Glyvox conoce la velocidad, muestra cuánto falta aproximadamente. Si después queda refinar o identificar hablantes, solo se muestra el progreso. Al reanudar, sigue desde la última parte guardada.",
      },
      {
        title: "Transcribe una grabación con un clic",
        description:
          "«Transcribir» en una grabación empieza ahora de inmediato, con el modelo de voz con el que dictas, y te da solo el texto. Glyvox solo pregunta antes si el audio va a salir de tu Mac, si el modelo no está listo o si la última vez elegiste «Con marcas de tiempo». Para otras opciones, abre «Opciones de transcripción» en el menú de la grabación. Las grabaciones terminadas tienen un botón «Copiar», así que ya no hace falta abrir la transcripción.",
      },
      {
        title: "Cambia el idioma mientras se descarga un modelo",
        description:
          "Si cambiabas el idioma de voz durante una descarga, Glyvox no pasaba al modelo nuevo ni explicaba por qué. Ahora lo hace si el modelo admite el idioma nuevo. Si no lo admite, Modelos te explica el motivo y qué puedes hacer.",
      },
      {
        title: "Elige tu propio modelo de voz en línea",
        description:
          "Glyvox ya no elige un modelo por ti cuando empiezas a usar un servicio de voz en línea que ofrece varios, o tu propio servidor. Elige uno en Modelos o durante la configuración. Si ya usas uno, no cambia nada.",
      },
      {
        title: "Modelos de Soniox y AssemblyAI que cambian solos",
        description:
          "Soniox sustituirá Soniox v5 por la v6 el 1 de febrero de 2027, y AssemblyAI prevé sustituir Universal-3.5 Pro por AssemblyAI-STT-3.7 el 1 de marzo de 2027. Modelos muestra ahora estas fechas. No tienes que hacer nada: el dictado debería seguir funcionando. Las versiones anteriores de Glyvox tratarán el cambio de AssemblyAI como un error, así que actualiza antes de esa fecha si lo usas. Si usas Voxtral Mini Transcribe a través de OpenRouter, Glyvox te avisa ahora de que puede dejar de funcionar el 30 de abril de 2027.",
      },
      {
        title: "Mensajes más breves y coherentes",
        description:
          "La misma situación se describe ahora con las mismas palabras, y los mensajes dicen qué puedes hacer. Además, Glyvox llama al permiso que necesita para pegar por lo que hace, insertar texto, porque las versiones más recientes de macOS lo han movido a otra página de Ajustes del Sistema.",
      },
      {
        title: "Mejor español y japonés",
        description:
          "Los textos en español y japonés de Glyvox y de este sitio web son más precisos y suenan más naturales. En japonés, las estadísticas indican ahora caracteres, que es lo que cuenta Glyvox, y no palabras.",
      },
      {
        title: "Una instrucción incompleta ya no sustituye tu texto",
        description:
          "Si editabas con la voz un texto seleccionado y la grabación se detenía al llegar al límite, Glyvox podía sustituirlo a partir de media instrucción. Ahora deja tu texto como estaba, copia el resultado y te explica el motivo.",
      },
      {
        title: "Aviso cuando el texto revisado no se pega",
        description:
          "Con «Revisar antes de pegar» activado, nada te avisaba si elegías «Pegar» pero el campo de texto había cambiado mientras tanto. Ahora la ventana de grabación vuelve a aparecer y te dice dónde está tu texto.",
      },
      {
        title: "Al salir de Glyvox también se detienen Claude Code y Codex",
        description:
          "Si salías de Glyvox mientras probaba el refinamiento o esperaba una respuesta, Claude Code o Codex podían seguir funcionando en segundo plano. Ahora Glyvox detiene los que ha iniciado. Los que abres tú no se ven afectados.",
      },
      {
        title: "Tu modelo de voz en línea guardado se respeta",
        description:
          "Si el modelo en línea que habías guardado ya no estaba en la lista de Glyvox, se usaba otro sin avisarte. Ahora se mantiene el modelo que elijas, y Modelos te indica si no está en la lista. Si Glyvox ya lo había sustituido, seguirá usando el sustituto; puedes cambiarlo en Modelos.",
      },
      {
        title:
          "Un breve problema de conexión ya no interrumpe una transcripción en línea",
        description:
          "Mientras AssemblyAI, Gemini, Speechmatics o Soniox procesaban una grabación, bastaba una consulta de estado rechazada o un breve corte de conexión para que fallara toda la transcripción. Ahora Glyvox espera y vuelve a consultar.",
      },
      {
        title: "Se acabó el «<unk>» en tu texto",
        description:
          "Algunos modelos de este Mac podían escribir «<unk>» cuando no reconocían un sonido. Ahora Glyvox lo elimina.",
      },
    ],
  },
  "0-36-0": {
    title: "Claude Code y Codex en la configuración guiada",
    changes: [
      {
        title: "Elige Claude Code o Codex en la configuración guiada",
        description:
          "Si tienes Claude Code o Codex instalado y con la sesión iniciada, el último paso de la configuración guiada ya puede usarlo para pulir tus palabras con tu suscripción a Claude o ChatGPT. Te dice adónde se envían tus palabras, manda un ejemplo y activa el refinamiento solo si funciona. Si no, te dice el motivo siempre que puede; por ejemplo, que falta iniciar sesión, que has alcanzado el límite de uso o que no tienes conexión. Cuando Apple Intelligence está disponible, sigue siendo la primera sugerencia. Con el refinamiento desactivado, «Abrir Modelos» en Inicio te lleva directamente a sus ajustes.",
      },
      {
        title: "Cuenta atrás antes de que se detenga la grabación",
        description:
          "Cuando un dictado se acerca al límite, la ventana de grabación muestra una cuenta atrás de los últimos 30 segundos. El límite es de 10 minutos, salvo que lo acortes en Ajustes. También puede ser menor si hay grabaciones pendientes en Inicio. Si la grabación se detiene ahí, Glyvox pega lo que dijiste hasta ese momento y te explica por qué se detuvo, para que sepas que el resto no se grabó. En ese caso no envía el mensaje por ti. Con un límite de menos de dos minutos, la cuenta atrás es más corta; con menos de 20 segundos, no aparece.",
      },
      {
        title: "Otro modelo cuando no se puede acceder a la descarga",
        description:
          "La mayoría de los modelos de voz que funcionan en tu Mac tienen una sola fuente de descarga, y algunas redes no pueden acceder a ella. Cuando eso pasa, la configuración guiada y Modelos ofrecen ahora SenseVoice, que también se puede descargar desde otra fuente. Reconoce chino, cantonés, inglés, japonés y coreano, así que el botón solo aparece si dictas en uno de esos idiomas. Nada cambia hasta que lo pulsas.",
      },
      {
        title: "Aviso antes de que se retire un modelo de voz en la nube",
        description:
          "OpenAI prevé retirar GPT-4o Transcribe y GPT-4o Mini Transcribe el 26 de febrero de 2027, y Mistral prevé retirar Voxtral Mini Transcribe el 30 de abril de 2027. Es posible que en OpenRouter también dejen de funcionar los dos modelos GPT-4o y Whisper 1. Modelos muestra ahora estas fechas, e Inicio te avisa si el dictado o alguno de tus perfiles usa uno de esos modelos. Glyvox nunca cambia tu modelo por su cuenta, así que elige otro antes de esa fecha.",
      },
      {
        title: "El refinamiento ya no te hace esperar sin conexión",
        description:
          "Sin conexión, el refinamiento con Claude Code podía hacerte esperar alrededor de un minuto antes de que apareciera el texto, y con Codex, más de diez segundos. Ahora Glyvox lo detecta, pega enseguida tus palabras sin refinar y te avisa de que no tienes conexión. Si usaste el atajo de edición, el texto seleccionado queda como estaba.",
      },
      {
        title: "Errores más claros de Claude Code y Codex",
        description:
          "Cuando Claude Code o Codex falla, Glyvox muestra ahora el mensaje de la propia herramienta en lugar de un código como «HTTP 1», que no decía nada sobre la causa.",
      },
      {
        title: "Cancelar durante el refinamiento conserva tus palabras",
        description:
          "Si cancelabas un dictado mientras se refinaba, se perdían las palabras ya reconocidas. Ahora quedan en Historial, marcadas como canceladas, y no se pega ni se copia nada. Si cancelas antes, mientras hablas o durante la transcripción, el dictado se descarta como hasta ahora.",
      },
      {
        title: "Transcribir termina el archivo aunque no reconozca una parte",
        description:
          "Si un modelo de este Mac no podía terminar una parte del archivo, toda la transcripción se detenía ahí, y con «Reanudar» volvía a detenerse en el mismo punto. Ahora Transcribir marca esa parte con su tiempo y termina el resto. La transcripción y el texto copiado muestran dónde faltan palabras, los subtítulos SRT exportados dejan esa parte vacía y los resúmenes avisan de que pueden estar incompletos. Para terminar un archivo que se quedó atascado, elige «Reanudar».",
      },
      {
        title: "Los modelos locales ya no omiten palabras sin avisar",
        description:
          "Muchos modelos locales solo pueden escribir cierta cantidad de texto por cada tramo de audio. Si se decía mucho en poco tiempo, o si el modelo se atascaba repitiendo una frase, podían faltar las palabras siguientes. Desde la versión 0.35.1, algunos modelos vuelven a transcribir ese tramo en fragmentos más cortos. Ahora también lo hacen Qwen3-ASR, Whisper y los demás modelos locales con ese límite. Si aun así no pueden terminar un dictado, Glyvox te avisa y conserva la grabación.",
      },
      {
        title: "GPT-4o Transcribe ya no corta las grabaciones largas",
        description:
          "GPT-4o Transcribe y GPT-4o Mini Transcribe, de OpenAI, solo pueden escribir cierta cantidad de texto por solicitud, así que podía faltar el final de un dictado o un archivo largo sin ningún aviso. Ahora Glyvox divide las grabaciones de más de cuatro minutos en momentos de silencio, las envía por partes y une el texto en orden. Lo mismo ocurre con estos modelos en OpenRouter. Si el texto sigue llegando incompleto, Glyvox te avisa y conserva la grabación.",
      },
    ],
  },
  "0-35-2": {
    title: "Tú eliges el modelo de refinamiento",
    changes: [
      {
        title: "Tú eliges el modelo de refinamiento",
        description:
          "Antes, Glyvox ponía un modelo por ti en cada proveedor de refinamiento. No los ha comparado ni recomienda uno sobre otro, así que ahora, la primera vez que usas un proveedor, eliges entre los modelos que ofrece. Claude Code y Codex también pueden usar su propio modelo predeterminado. El proveedor y el modelo que ya usas no cambian, y Glyvox recuerda tu modelo en cada proveedor.",
      },
      {
        title: "El refinamiento empieza desactivado en instalaciones nuevas",
        description:
          "En una instalación nueva, Glyvox inserta el texto tal como lo reconoce el modelo de voz hasta que eliges un proveedor de refinamiento en Modelos. La configuración guiada sigue ofreciendo Apple Intelligence si tu Mac es compatible.",
      },
      {
        title: "Glyvox avisa si un modelo no está disponible",
        description:
          "Si un proveedor no ofrece tu modelo, por ejemplo porque lo ha retirado, Glyvox te dice cuál es y te pide que elijas otro. El dictado se inserta igualmente, sin refinar. Modelos también indica si tu modelo no aparece en la lista del proveedor.",
      },
    ],
  },
  "0-35-1": {
    title: "Las descargas de modelos continúan donde se quedaron",
    changes: [
      {
        title: "Las descargas continúan donde se quedaron",
        description:
          "Si cancelas la descarga de un modelo, pierdes la conexión o sales de Glyvox, al descargarlo de nuevo continúa en lugar de empezar de cero. Los cortes breves se reintentan automáticamente y, durante la descarga, ves cuánto falta aproximadamente. Si una descarga no avanza en siete días, Glyvox elimina la parte incompleta la próxima vez que se abra.",
      },
      {
        title: "Las descargas fallidas dicen por qué",
        description:
          "Glyvox te avisa si no tienes conexión, si falta espacio en el disco o si tu red no puede acceder a la descarga. Si volver a intentarlo puede servir, muestra «Reintentar»; si no, te pide que elijas otro modelo. El espacio en el disco se comprueba antes de empezar. En la configuración guiada, una descarga fallida ya no desaparece sin avisar cuando estás en otro paso.",
      },
      {
        title: "Elimina una descarga incompleta",
        description:
          "En Modelos, las descargas en pausa o fallidas tienen ahora un botón de papelera que elimina la parte descargada y libera ese espacio. La siguiente descarga empezará desde cero.",
      },
      {
        title: "Una edición fallida ya no reemplaza tu texto",
        description:
          "Si el refinamiento fallaba al usar el atajo de edición, Glyvox pegaba la instrucción que habías dicho sobre el texto seleccionado. Ahora ese texto queda como estaba, la ventana de grabación explica el motivo e Historial conserva tu instrucción. Con «Leer el contexto de la app» activado, si el refinamiento falla al dictar con texto seleccionado, Glyvox copia lo que dijiste en lugar de pegarlo encima.",
      },
      {
        title: "Editar un texto largo ya no borra el resto",
        description:
          "Glyvox puede editar hasta 4000 caracteres a la vez. Si seleccionabas más, el resto desaparecía aunque la edición saliera bien. Ahora el atajo de edición te avisa del límite antes de empezar a grabar. Con «Leer el contexto de la app» y el refinamiento activados, si dictas con una selección más larga, Glyvox copia el resultado en lugar de pegarlo.",
      },
      {
        title: "El dictado ya no reemplaza texto seleccionado en otro lugar",
        description:
          "Si empiezas a dictar sin haber hecho clic en un campo de texto, Glyvox vuelve a buscar uno justo antes de pegar. Si en ese campo había texto seleccionado, lo reemplazaba. Ahora copia el dictado y no toca ese texto.",
      },
      {
        title: "Las grabaciones sin palabras reconocidas ya no se pierden",
        description:
          "Cuando el modelo de voz no reconocía ninguna palabra, Glyvox terminaba sin avisar y la grabación se perdía. Ahora las grabaciones de tres segundos o más se conservan en Inicio, donde puedes reintentarlas o descartarlas. Si no hay ningún sonido, Glyvox te pide que revises el micrófono. Si al reintentar tampoco se reconocen palabras, la grabación se conserva.",
      },
      {
        title:
          "Repetir una frase ya no estropea el dictado con tanta facilidad",
        description:
          "Algunos modelos locales, como Cohere Transcribe 2 Nano, podían atascarse si repetías la misma frase durante varios segundos. Entonces fallaba todo el dictado con un mensaje en inglés, y reintentarlo daba el mismo resultado. Ahora Glyvox vuelve a transcribir esa parte en fragmentos más cortos y puede dejar la frase repetida una sola vez. Si aun así el modelo no termina, la grabación se conserva y te pide que elijas otro modelo.",
      },
      {
        title:
          "La configuración ya no sustituye a la ventana principal tras actualizar",
        description:
          "Si ya dictas con Glyvox y macOS 27.3 solo le permite controlar algunas apps, Glyvox abre su ventana habitual en lugar de la configuración guiada. Inicio explica qué está limitado y te ayuda a cambiarlo.",
      },
      {
        title: "Mensajes más claros",
        description:
          "Varios mensajes te dicen ahora qué hacer. Si no se puede leer una grabación, Glyvox te avisa de que «Eliminar archivos de audio» también borra todo el audio guardado. Si una grabación de Transcribir se detiene antes de tiempo, indica que lo grabado está guardado. Si el atajo de edición no encuentra texto seleccionado, añade que Glyvox puede no tener permiso en esa app.",
      },
      {
        title: "Logotipo más nítido en el instalador",
        description:
          "El logotipo de Glyvox en la ventana del instalador ya no se ve borroso.",
      },
    ],
  },
  "0-35-0": {
    title: "Configuración más clara en macOS 27.3 y aspecto plano",
    changes: [
      {
        title: "Configuración más clara en macOS 27.3",
        description:
          "macOS 27.3 permite que Glyvox controle solo algunas apps. En ese caso, el atajo predeterminado no responde y solo se puede pegar en esas apps, pero la configuración guiada podía darlo por terminado. Ahora te dice qué botón pulsar y te anticipa que macOS mostrará una advertencia y pedirá la contraseña del Mac. Si solo has permitido algunas apps, Glyvox te avisa y explica cómo cambiarlo. Si Glyvox solo copió el texto y no intentó pegarlo, la ventana de grabación ahora te indica que pulses ⌘V.",
      },
      {
        title: "«Plano» es ahora el estilo predeterminado",
        description:
          "Glyvox se abre con el estilo «Plano»: superficies lisas con bordes finos en lugar de relieves con sombras. Si alguna vez elegiste un estilo, no cambia nada. Si nunca lo hiciste, Glyvox se verá distinta después de actualizar. Para volver al anterior, elige «Neumorfismo» en Ajustes > Aspecto > Estilo de interfaz.",
      },
      {
        title: "Bordes más claros y botones iguales en «Plano»",
        description:
          "Con el estilo «Plano», el selector de micrófono y la ventana de «Revisar antes de pegar» se distinguen mejor del fondo, las ventanas de prompts y permisos usan los mismos botones que el resto de la app y un interruptor activado ya no deja un contorno sobrante.",
      },
      {
        title: "Contornos más marcados con «Aumentar contraste»",
        description:
          "Si activas «Aumentar contraste» en macOS, el estilo «Plano» dibuja un contorno claro alrededor de la página seleccionada, la onda de Inicio y la ventana de «Revisar antes de pegar».",
      },
      {
        title: "Textos de la interfaz más naturales",
        description:
          "Hemos revisado los textos en español, japonés, chino simplificado y chino tradicional, y algunos botones y ajustes tienen otro nombre. Por ejemplo, «Descargar de memoria» ahora es «Quitar de la memoria», para que no parezca una descarga, y «Apariencia» ahora es «Aspecto».",
      },
      {
        title: "Parakeet TDT v3 (ONNX) vuelve a descargarse",
        description:
          "A mediados de diciembre, el archivo de este modelo se reemplazó en su origen, y desde entonces toda descarga nueva fallaba en la comprobación final. Ahora Glyvox descarga los modelos de voz desde versiones fijas, así que un archivo reemplazado ya no les afecta. Si ya tenías Parakeet, sigue funcionando. Además, si no se puede conectar con Hugging Face, SenseVoice, FireRedASR2 y Haas-ja se descargan de GitHub.",
      },
      {
        title: "Las claves de API ya no aparecen cortadas",
        description:
          "«Obtener una clave» y los mensajes sobre una clave guardada ahora están debajo del campo. Al lado, podían dejar muy poco espacio para los nombres largos de proveedor.",
      },
      {
        title: "El progreso de las descargas, en tu idioma",
        description:
          "Al descargar un modelo, los pasos de conexión, verificación y descompresión ya no aparecen en inglés.",
      },
    ],
  },
  "0-34-0": {
    title: "Revisar antes de pegar te muestra qué comprobar",
    changes: [
      {
        title: "La revisión solo se detiene cuando hay algo que mirar",
        description:
          'Con Revisar antes de pegar activado, Glyvox solo se detiene si el pulido cambió un número, un "no" o un nombre, si aparece una palabra de código desconocida o si el modelo de voz no estaba seguro de alguna palabra. Todo lo demás se pega directamente. También revisa chino y japonés, y compara los números dichos por su valor, así que 三百 y 300 coinciden.',
      },
      {
        title: "Las respuestas ya están ahí",
        description:
          "Cada punto muestra su frase con la palabra marcada y dos respuestas lado a lado: el texto pulido y lo que dijiste. Pulsa 1 o 2 para elegir y pasar al siguiente. Las palabras de las que el modelo no estaba seguro se abren seleccionadas para que escribas la corrección, y puedes reproducir ese momento de la grabación. Return pega; Escape guarda el borrador en el Historial.",
      },
      {
        title: "Los modelos de voz señalan las palabras dudosas",
        description:
          "Parakeet, Whisper Large v3 Turbo y Qwen3-ASR 1.7B ahora marcan las palabras de las que estaban menos seguros, con límites medidos en grabaciones reales. Tu texto no cambia; solo lo usa la revisión.",
      },
    ],
  },
  "0-33-5": {
    title: "El pulido mantiene el idioma en que hablas",
    changes: [
      {
        title: "Apple Intelligence ya no traduce al inglés",
        description:
          "Apple Intelligence a veces reescribía en inglés dictados cortos en otros idiomas. Glyvox ahora le indica el idioma en que hablaste y le pide que no traduzca, y las palabras de otro idioma que mezclas se quedan como las dijiste.",
      },
      {
        title: "Las frases cortas también pasan la comprobación de idioma",
        description:
          "Si cualquier proveedor devuelve una frase corta en un idioma distinto del que hablaste, Glyvox pega tu transcripción original. Antes solo se comprobaban las frases de unas 30 letras o más.",
      },
    ],
  },
  "0-33-4": {
    title: "Solo el texto pulido, con cualquier proveedor",
    changes: [
      {
        title: "El razonamiento del modelo nunca se pega",
        description:
          "Algunos modelos escribían a veces su razonamiento, una etiqueta o un segundo borrador junto al texto pulido. Glyvox ahora los reconoce en muchos idiomas y con cualquier proveedor, y pega tu transcripción original. Los resúmenes de transcripciones pasan la misma comprobación y conservan el resumen anterior.",
      },
      {
        title: "Claude Code y Codex solo ven tu dictado",
        description:
          "Codex ya no lee tu propio AGENTS.md, ajustes, habilidades ni memorias al pulir un dictado, así que no puede cambiar tu texto según esas reglas. A Claude Code se le indica que ignore el texto de identidad y entorno que añade, y ambos envían menos datos de uso y análisis.",
      },
      {
        title: "Sin esperas largas cuando una suscripción llega a su límite",
        description:
          "Cuando Claude Code o Codex informan de un límite de frecuencia o de uso, Glyvox pega tus palabras al instante en lugar de esperar hasta 90 segundos.",
      },
    ],
  },
  "0-33-3": {
    title: "Más ligero y pegado más fiable",
    changes: [
      {
        title: "Sin trabajo en segundo plano",
        description:
          "Con la ventana de Glyvox abierta, una ventana de configuración oculta se redibujaba sin parar y usaba cerca del 15 % de un núcleo. Ya no se crea, así que Glyvox queda en reposo cuando no dictas.",
      },
      {
        title: "Se confirma el pegado en apps ocupadas",
        description:
          "Glyvox espera hasta 2 segundos a que una app lenta muestre el texto pegado y acepta los cuadros de chat como Claude, ChatGPT y Codex, que unen las líneas en blanco. Menos dictados terminan en Dictado copiado cuando el texto sí se pegó.",
      },
    ],
  },
  "0-33-2": {
    title: "Botones de perfil más claros",
    changes: [
      {
        title: "Nuevo perfil y Usar perfil destacan",
        description:
          "En la página Perfiles, Nuevo perfil y Usar perfil ahora son azules. Elegir un perfil solo lo abre para editarlo; pulsa Usar perfil para que el dictado lo use.",
      },
    ],
  },
  "0-33-1": {
    title: "Horas que siempre caben",
    changes: [
      {
        title: "Horas completas en el historial",
        description:
          "La línea de tiempo del Historial muestra ahora cada hora completa. Antes, en los Mac con formato de 12 horas, los minutos podían quedar cortados.",
      },
      {
        title: "Un mismo formato en todos los idiomas",
        description:
          "Las horas de toda la app usan el formato de 24 horas, como 13:32, sin a. m., p. m. ni otras palabras. Las fechas conservan el formato de tu región.",
      },
    ],
  },
  "0-33-0": {
    title: "Usa Glyvox desde la línea de comandos y con agentes de IA",
    changes: [
      {
        title: "Deja el trabajo a un agente de IA",
        description:
          "Pide a Claude Code o Codex que cree un perfil, transcriba una carpeta y exporte subtítulos. El texto que lee el agente puede enviarse al servicio de IA que usa.",
      },
      {
        title: "Desactivado hasta que lo permitas",
        description:
          "Activa «Permitir control desde la línea de comandos» en Ajustes → Línea de comandos y agentes de IA, e instala ahí el comando y la skill. Iniciar grabaciones requiere otro interruptor.",
      },
      {
        title: "Transcribe muchos archivos de una vez",
        description:
          "Los archivos esperan en una cola y se procesan de uno en uno. Si uno falla, los demás continúan. La cola se pausa mientras dictas.",
      },
      {
        title: "Tú decides qué se elimina",
        description:
          "Los comandos solo eliminan con --yes. La limpieza completa y el restablecimiento solo se confirman en la app, y las claves de API guardadas no se pueden leer.",
      },
      {
        title: "Subtítulos más cortos",
        description:
          "Los archivos SRT y VTT se dividen ahora en subtítulos de pocos segundos, tanto al exportar desde la app como con un comando. Los cortes siguen la puntuación y las pausas.",
      },
    ],
  },
  "0-32-0": {
    title: "Prueba la identificación de hablantes en Funciones experimentales",
    changes: [
      {
        title: "Elige en qué grabaciones identificar a los hablantes",
        description:
          "En Ajustes → Funciones experimentales, activa «Identificar hablantes». Al transcribir, elige «Con marcas de tiempo» y activa la opción para esa grabación. El número de hablantes y sus etiquetas pueden ser incorrectos, por eso está desactivada de forma predeterminada.",
      },
      {
        title: "Conserva las transcripciones",
        description:
          "Si desactivas la función, podrás seguir viendo los nombres, corrigiendo las intervenciones y exportando las transcripciones.",
      },
    ],
  },
  "0-31-0": {
    title: "Revisión por perfil y corrección de hablantes en reuniones",
    changes: [
      {
        title: "Elige cuándo revisar",
        description:
          "En Perfiles, activa Revisar antes de pegar solo en los perfiles que prefieras. Todos empiezan con la revisión desactivada, aunque antes usaras la opción global. También puedes activarla desde la barra de menús.",
      },
      {
        title: "Revisa un cambio a la vez",
        description:
          "Una ventana más pequeña resalta las palabras en contexto. Puedes escuchar el fragmento si hay una grabación, recuperar el original, editarlo o guardar un borrador. Si cambia el destino, Glyvox conserva el texto.",
      },
      {
        title: "Corrige hablantes en varias páginas",
        description:
          "Si sabes cuántas personas hablaron, puedes indicar el número al transcribir en local. Selecciona varias intervenciones, asígnalas al hablante correcto y deshaz el cambio si hace falta.",
      },
      {
        title: "Escritura y clics en otras apps",
        description:
          "Si la escucha de atajos agota el tiempo de espera, Glyvox comprueba que responda antes de reactivarla. Las vistas previas ocultas también se pausan.",
      },
    ],
  },
  "0-30-0": {
    title: "Revisión antes de pegar",
    changes: [
      {
        title: "Compara el texto y escucha el fragmento",
        description:
          "Activa la revisión en Ajustes > Enviar después de pegar. Si Glyvox detecta un cambio dudoso, se detiene antes de pegar para que compares la transcripción con el texto refinado. Si hay una grabación, puedes escuchar el fragmento correspondiente. A veces el punto de inicio es aproximado.",
      },
      {
        title: "Decide qué pegar",
        description:
          "Edita el texto o recupera las palabras originales. Puedes pegar el texto revisado sin enviarlo o guardar un borrador en el Historial sin pegarlo.",
      },
      {
        title: "Cifras intercambiadas y negaciones fuera de lugar",
        description:
          "Glyvox ahora puede detener el envío automático si el refinamiento intercambia dos importes, omite una cifra repetida o traslada una negación de una acción a otra. Algunos errores pueden pasar inadvertidos, sobre todo si ya estaban en la transcripción y se mantienen al refinar el texto.",
      },
      {
        title: "Recupera el último dictado",
        description:
          "Antes de empezar otro dictado, elige Copiar último dictado en la barra de menús para copiar el texto sin pegarlo. El Historial ahora muestra el destino del texto y si Glyvox pulsó Return cuando pediste enviarlo.",
      },
      {
        title: "Ajustes e Historial",
        description:
          "Abre Ajustes directamente desde la barra de menús aunque no hayas terminado la configuración. En Ajustes > Permisos > Configuración guiada puedes ver cómo añadir Glyvox a Accesibilidad. Al desplazarte por el Historial, se mantiene un espacio entre los filtros y las entradas.",
      },
      {
        title: "Escritura y clics en otras apps",
        description:
          "Glyvox ahora procesa los atajos globales por separado de las actualizaciones de sus ventanas. Así es menos probable que una ventana ocupada retrase las pulsaciones de teclas o los clics en otras apps.",
      },
    ],
  },
  "0-29-0": {
    title: "Tu primer dictado, paso a paso",
    changes: [
      {
        title: "Configuración guiada",
        description:
          "La primera vez que abres Glyvox, la configuración tiene su propia ventana. Elige un modelo de voz para tu idioma, te muestra dónde permitir el micrófono y Accesibilidad en Ajustes del Sistema y termina con un dictado real. Si más adelante falta algo, se abre en ese paso.",
      },
      {
        title: "Una interfaz plana",
        description:
          "Ajustes > Aspecto > Estilo de interfaz ofrece la nueva opción «Plano» para todas las ventanas y la ventana de grabación. «Neumorfismo» sigue siendo la opción predeterminada.",
      },
      {
        title: "Transcripción de solo texto",
        description:
          "Las grabaciones importadas pueden usar el modelo, el idioma y el diccionario de tus dictados, con refinamiento opcional, sin marcas de tiempo ni hablantes. Elige «Con marcas de tiempo» cuando las necesites.",
      },
      {
        title: "Notarizada por Apple",
        description:
          "Glyvox está ahora firmada con un Developer ID y notarizada por Apple, así que se abre sin pasar por Ajustes del Sistema. Si usabas una versión anterior, permite de nuevo el micrófono y Accesibilidad, y autoriza el acceso a tus claves API guardadas o vuelve a escribirlas.",
      },
      {
        title: "Selectores de estilo más breves",
        description:
          "Los ajustes de la ventana de grabación, el estilo del texto en vivo y la animación del texto se abren con tres opciones, incluida la que usas. «Mostrar todo» enseña las demás.",
      },
      {
        title: "Primera transcripción más rápida con Whisper Turbo",
        description:
          "Al importar una grabación con Whisper Turbo, el primer uso ya no te hace esperar minutos, y Transcribir indica cuándo se está cargando el modelo. Si una parte tarda demasiado, se conservan las ya terminadas y puedes reanudar.",
      },
      {
        title: "Ventana de grabación más nítida",
        description:
          "El cubo ya no tiene un anillo alrededor y las barras de la onda se alinean con los píxeles de la pantalla.",
      },
    ],
  },
  "0-28-0": {
    title: "Glyvox",
    changes: [
      {
        title: "La primera versión con el nombre Glyvox",
        description:
          "La app, sus descargas y sus actualizaciones usan ahora el nombre Glyvox y una dirección propia. macOS la trata como una app nueva, así que permite el micrófono y Accesibilidad cuando te lo pida.",
      },
      {
        title: "Oruk Fourier 2B",
        description:
          "Un nuevo modelo de voz en inglés, marcado como Experimental, que funciona en tu Mac; la descarga ocupa 2,2 GB. Su licencia solo permite el uso no comercial.",
      },
    ],
    thanks: ["por añadir el modelo de voz Oruk Fourier 2B."],
  },
  "0-27-1": {
    title: "Una app más ligera",
    changes: [
      {
        title: "Solo los componentes de voz que Glyvox usa",
        description:
          "La app ya no incluye los componentes de síntesis de voz ni los datos de pronunciación que venían con una de sus bibliotecas de voz y que nunca se usaron. El dictado y tus modelos instalados siguen igual.",
      },
      {
        title: "Agradecimientos corregidos",
        description:
          "La lista de software de terceros en Ajustes > Actualizaciones ahora coincide con los componentes que incluye la app.",
      },
    ],
  },
  "0-27-0": {
    title: "Sin datos de uso",
    changes: [
      {
        title: "Tu uso no sale de tu Mac",
        description:
          "Glyvox ya no recopila datos de uso ni informes de fallos. La pregunta para compartirlos desaparece de Inicio, la configuración inicial y Ajustes, y lo que una versión anterior guardó para ello se elimina al abrir la app.",
      },
      {
        title: "Un sitio web sin analíticas",
        description:
          "glyvox.com no carga analíticas ni rastreo y no te pide consentimiento. La página de privacidad explica qué se queda contigo.",
      },
    ],
  },
  "0-26-1": {
    title: "Sombras más suaves",
    changes: [
      {
        title: "Sombras más cortas y uniformes",
        description:
          "Las tarjetas, el resumen de Inicio y los botones proyectan sombras más cortas, y toda superficie elevada recibe ahora la luz por igual desde arriba a la izquierda, así que las páginas se ven más tranquilas.",
      },
    ],
  },
  "0-26-0": {
    title: "Gratis para todos",
    changes: [
      {
        title: "Sin prueba ni clave de licencia",
        description:
          "Glyvox ahora es gratuito y de código abierto bajo GPL-3.0. La prueba, las claves de licencia y la ventana de licencia ya no existen, y cada copia tiene todas las funciones.",
      },
      {
        title: "Un enlace a la app más reciente",
        description:
          "Cada versión publica también Glyvox.dmg, así que el botón Descargar para Mac del sitio web siempre obtiene la compilación más reciente.",
      },
      {
        title: "El texto llega al campo en el que haces clic",
        description:
          "Si ningún campo de texto tenía el cursor cuando empezaste a dictar, Glyvox vuelve a comprobarlo justo antes de pegar, así el texto llega al campo en el que hiciste clic mientras tanto.",
      },
    ],
  },
  "0-25-0": {
    title: "Siete modelos nuevos en tu Mac",
    changes: [
      {
        title: "Siete modelos de voz locales nuevos",
        description:
          "Modelos añade Cohere Transcribe 2 y 2 Nano, GigaAM v4 y GigaAM Multilingual v2, Granite Speech 5.0 470M TurboCTC, Nemotron Labs Unified 0.6B y Haas-ja v1.0 para japonés. Cada uno se ejecuta en este Mac después de descargarlo.",
      },
      {
        title: "El nombre del perfil encabeza Perfiles",
        description:
          "El nombre del perfil seleccionado es ahora el título de la página y el menú para cambiar de perfil. Muestra En uso o el botón Usar perfil, y el lápiz lo renombra ahí mismo. Elegir un perfil para editarlo no lo activa.",
      },
    ],
  },
  "0-24-0": {
    title: "Respuestas más rápidas cuando quieras",
    changes: [
      {
        title: "Modo rápido para el refinamiento",
        description:
          "El interruptor Modo rápido, bajo Esfuerzo de razonamiento, usa el nivel de pago más rápido del proveedor cuando el modelo elegido lo ofrece. Viene desactivado y se guarda por proveedor, Ajustes indica cuánto cuesta y una petición rápida rechazada se reenvía una vez a velocidad normal.",
      },
      {
        title: "Un prompt de refinamiento más corto",
        description:
          "Las variantes mal oídas de Vocabulario ya no se envían al modelo de refinamiento; Glyvox las sigue reemplazando después. La nota de idioma para chino también es mucho más corta.",
      },
    ],
  },
  "0-23-0": {
    title: "El razonamiento, junto a cada modelo",
    changes: [
      {
        title: "Esfuerzo de razonamiento por modelo",
        description:
          "Esfuerzo de razonamiento está ahora junto al modelo en todos los proveedores de refinamiento y ofrece solo los niveles que ese modelo acepta, o indica No compatible.",
      },
      {
        title: "Ajustes en la nube que sí se aplican",
        description:
          "Antes, el selector de la nube ignoraba el modelo, y con el modelo Claude Haiku predeterminado el ajuste no hacía nada. Ahora cada petición sigue las reglas del modelo.",
      },
    ],
  },
  "0-22-0": {
    title: "Notas de idioma editables",
    changes: [
      {
        title: "Edita la nota de cada idioma",
        description:
          "En Perfiles, abre Prompt de sistema base y Notas de idioma para editar, vaciar o restaurar las instrucciones de cada idioma. Una nota vacía no envía nada para ese idioma.",
      },
      {
        title: "Un prompt base más ligero",
        description:
          "El prompt de sistema base predeterminado mide poco más de la mitad que antes, con las mismas reglas. Si nunca lo editaste, se actualiza solo; tu texto se conserva.",
      },
    ],
  },
  "0-21-9": {
    title: "Solo el micrófono que elegiste",
    changes: [
      {
        title: "La grabación no toca el dispositivo por defecto",
        description:
          "Glyvox ahora captura directamente el micrófono elegido. Unos auriculares Bluetooth que sean la entrada por defecto del Mac ya no pasan a calidad de llamada en cada dictado ni le quitan la grabación a tu micrófono.",
      },
    ],
  },
  "0-21-8": {
    title: "Términos confusos, según el contexto",
    changes: [
      {
        title: "El refinamiento corrige según el tema",
        description:
          "Antes de arreglar un término que el reconocimiento partió en palabras que suenan parecido, el refinamiento lee todo el dictado para entender el tema, y escribe igual cada mención de ese término o de un nombre repetido.",
      },
    ],
  },
  "0-21-7": {
    title: "Superficies más planas",
    changes: [
      {
        title: "Un solo tono en cada superficie",
        description:
          "Las teclas, el botón de micrófono de la barra lateral, la onda de Inicio, los medidores y la ventana de grabación usan un color plano en lugar de un degradado. La luz y la sombra siguen dando volumen.",
      },
    ],
  },
  "0-21-6": {
    title: "El historial vuelve a nombrar la app",
    changes: [
      {
        title: "La app de destino, sin leer el contexto",
        description:
          "Con Leer el contexto de la app desactivado, que es lo predeterminado, el historial mostraba App desconocida. Ahora anota la app a la que dictaste, y el refinamiento sigue sin recibir nada de ella salvo que actives ese ajuste.",
      },
      {
        title: "Un micrófono mudo se reinicia solo",
        description:
          "Si macOS inicia una entrada que no entrega audio, Glyvox la reinicia, conserva lo ya capturado y te avisa si no llega audio.",
      },
    ],
  },
  "0-21-5": {
    title: "El primer dictado, a la primera",
    changes: [
      {
        title: "Reintento al cambiar de micrófono",
        description:
          "Cambiar al micrófono elegido podía fallar en el primer dictado mientras macOS aún preparaba el audio. Glyvox ahora lo reintenta y muestra los códigos de error de Core Audio en su forma legible de cuatro caracteres.",
      },
    ],
  },
  "0-21-4": {
    title: "Micrófonos con formatos distintos",
    changes: [
      {
        title: "Cada micrófono usa su propio formato",
        description:
          "Con una interfaz de audio multicanal como entrada por defecto, elegir otro micrófono podía dejar el medidor vacío, no capturar nada o cerrar la app. Glyvox ahora usa el formato del micrófono elegido.",
      },
    ],
  },
  "0-21-3": {
    title: "Notas escritas en cada idioma",
    changes: [
      {
        title: "Muletillas y correcciones en más idiomas",
        description:
          "Las instrucciones de refinamiento sobre muletillas, autocorrecciones, listas y puntuación usan ahora palabras de cada idioma. A chino, japonés y español se suman inglés, coreano, francés, alemán, italiano, portugués, ruso, árabe, hindi e indonesio.",
      },
    ],
  },
  "0-21-2": {
    title: "Detalles de cada modelo",
    changes: [
      {
        title: "Un botón de información en cada modelo",
        description:
          "Cada modelo local y en la nube de Modelos tiene un botón de información. Pasa el puntero o haz clic para ver el desarrollador o proveedor, cómo se ejecuta, tamaño o precio, nivel de prueba, valoraciones e idiomas.",
      },
    ],
  },
  "0-21-1": {
    title: "El silencio no escribe nada",
    changes: [
      {
        title: "Sin texto inventado en silencio",
        description:
          "Las grabaciones sin voz ya no se envían al modelo de voz, y Glyvox descarta los fragmentos de Groq Whisper marcados como sin voz o que repiten su propio prompt, así que ya no aparecen frases de subtítulos.",
      },
    ],
  },
  "0-21-0": {
    title: "Mira en qué se va el tiempo",
    changes: [
      {
        title: "Tiempos de dictado en Inicio",
        description:
          "Una tarjeta nueva divide un dictado medio en habla, transcripción y refinamiento, con los segundos por cada 100 palabras. Mostrar estadísticas avanzadas lista la velocidad de cada modelo de voz y de refinamiento que has usado.",
      },
      {
        title: "Filas de modelos más limpias",
        description:
          "Modelos deja más espacio a los nombres, quita la etiqueta Verificado de las filas, hunde la fila del modelo en uso y marca un modelo cargado como En uso.",
      },
    ],
  },
  "0-20-0": {
    title: "Tu idioma, tus luces disco",
    changes: [
      {
        title: "Elige el idioma de Glyvox",
        description:
          "Ajustes > Aspecto > Idioma ofrece Predeterminado del sistema y English, Español, 日本語, 简体中文 y 繁體中文. Elige uno y pulsa Reiniciar para cambiar. Los idiomas de voz, las recomendaciones de modelos y el refinamiento siguen los idiomas de tu Mac.",
      },
      {
        title: "Intensidad de las luces disco",
        description:
          "Con «Luces disco» activado, el control «Intensidad de las luces disco» va de Suave a Vivo. Suave mantiene colores pastel, tenues y lentos; Vivo satura antes, reparte más de la paleta por la figura y se mueve más rápido. El punto medio es el aspecto que tenían antes.",
      },
      {
        title: "Diez minutos por defecto",
        description:
          "Grabación máxima empieza ahora en 600 segundos si nunca la cambiaste. El límite que ya elegiste se mantiene.",
      },
    ],
  },
  "0-19-1": {
    title: "Un aviso más corto cuando no se puede pegar",
    changes: [
      {
        title: "Solo “Dictado copiado”",
        description:
          "Cuando Glyvox no puede pegar, porque el destino cambió o no se pudo identificar, el pegado no se pudo enviar o confirmar, o un reintento copió en lugar de pegar, la ventana de grabación se ensanchaba con una explicación completa. Ahora muestra solo el aviso breve “Dictado copiado”, y el motivo queda en Historial.",
      },
    ],
  },
  "0-19-0": {
    title: "El texto en directo pasa a ser tu transcripción",
    changes: [
      {
        title: "Sin segunda pasada cuando el texto en directo coincide",
        description:
          "Cuando el texto en directo viene del modelo con el que dictas, ahora es la transcripción que se refina y se pega. Parakeet, SenseVoice y Orukeet conservan lo ya decodificado mientras hablas y solo decodifican el resto al terminar, y Apple Speech termina en su propio idioma. Si al texto en directo le faltó algo, Glyvox transcribe la grabación como antes.",
      },
      {
        title: "Texto en directo para modelos en la nube",
        description:
          "Con Modelo de voz seleccionado como fuente de la vista previa en directo, los modelos en la nube cuyo proveedor tiene una API en tiempo real muestran texto mientras hablas. Soniox, Deepgram Nova-3 con un idioma elegido, xAI, Cartesia y Speechmatics transmiten el mismo modelo, así que no se vuelve a enviar nada. AssemblyAI, ElevenLabs, OpenAI, Mistral y Gemini transmiten otro modelo, así que la grabación se sigue enviando al terminar y se cobra dos veces; Ajustes y la etiqueta Texto en directo de Modelos indican cuál es cuál.",
      },
      {
        title: "El audio se envía mientras grabas",
        description:
          "El texto en directo en la nube envía el audio al proveedor mientras hablas, también en las grabaciones que luego cancelas. Groq, OpenRouter y los endpoints personalizados no muestran texto en directo, y la transcripción en directo de Transcribir sigue en este Mac.",
      },
    ],
  },
  "0-18-3": {
    title: "Fija los modelos que usas",
    changes: [
      {
        title: "Fija modelos de voz arriba",
        description:
          "Cada modelo local y en la nube de Modelos tiene ahora un botón para fijarlo. Los modelos fijados suben al principio de su lista, en Fijados en este Mac y primero entre los modelos en la nube, para que encuentres fácilmente los modelos que ya usaste. La búsqueda mantiene su orden habitual.",
      },
      {
        title: "Pequeñas correcciones en Modelos",
        description:
          "Los botones de descargar, eliminar y fijar muestran ahora su propia ayuda, las etiquetas de idiomas largas pasan a otra línea en lugar de ensanchar la tabla con tamaños de texto grandes, y las etiquetas de un solo idioma escriben el nombre del idioma en minúscula.",
      },
    ],
  },
  "0-18-2": {
    title: "Modelos muestra los idiomas de un vistazo",
    changes: [
      {
        title: "Los idiomas en una etiqueta, para cada modelo",
        description:
          "Cada modelo en Modelos, también los modelos en la nube, muestra ahora sus idiomas en una etiqueta breve como 30 idiomas. Pasa el puntero para ver la lista completa o haz clic para ver una lista con tus idiomas primero y un campo de búsqueda.",
      },
      {
        title: "Haz clic en cualquier parte de una fila para elegir un modelo",
        description:
          "Para elegir un modelo ya no hace falta hacer clic en su nombre o icono. Descargar, eliminar y la etiqueta de idiomas mantienen su propio clic.",
      },
    ],
  },
  "0-18-1": {
    title: "Transcribir aguanta más reuniones",
    changes: [
      {
        title: "Las reuniones con Parakeet vuelven a transcribirse",
        description:
          "Transcribir con un modelo Parakeet de Core ML podía fallar en toda una reunión cuando alguien decía algo muy breve. Ahora los fragmentos cortos se transcriben como el resto.",
      },
      {
        title: "Transcripciones más limpias en chino y japonés",
        description:
          "Transcribir ya no añade un espacio tras cada frase en chino y japonés, y las respuestas breves en japonés como うん ya no se escriben como el chino 嗯.",
      },
      {
        title: "Sin guion suelto de Apple Intelligence",
        description:
          "Al refinar con Apple Intelligence, a veces el texto empezaba con un guion, como si fuera una lista de un solo elemento. Ya no ocurre.",
      },
    ],
  },
  "0-18-0": {
    title: "Reuniones pasa a ser Transcribir",
    changes: [
      {
        title: "Una sola página para cualquier grabación",
        description:
          "Reuniones ahora se llama Transcribir, con Grabar audio como acción principal. Sigue grabando una app o todas, con tu micrófono si quieres, o importando un archivo, y lo transcribe con hablantes. Acta de reunión sigue siendo una de las plantillas de resumen.",
      },
      {
        title: "La transcripción en directo ya no corta la grabación",
        description:
          "Grabar con Transcripción en directo activada podía cerrar Glyvox a los diez segundos. Ahora dura toda la grabación.",
      },
    ],
  },
  "0-17-0": {
    title:
      "Texto en directo que no se queda atrás y palabras que llegan con estilo",
    changes: [
      {
        title: "El texto en directo sigue avanzando",
        description:
          "Con varias líneas, cada línea nueva empuja hacia arriba a las anteriores. Antes, en dictados largos las primeras líneas se quedaban fijas y la última se reescribía tras unos puntos suspensivos.",
      },
      {
        title: "Elige cómo aparecen las palabras",
        description:
          "Ajustes > Vista previa en directo > Animación del texto ofrece Fundido, Ascenso, Enfoque, Rebote, Máquina de escribir, Ola, Brillo o Ninguna, cada una con una vista previa en bucle. Solo se animan las palabras nuevas, y con Reducir movimiento los efectos con desplazamiento se convierten en un fundido.",
      },
      {
        title: "Vistas previas más sencillas",
        description:
          "Las vistas previas de los estilos del texto en directo están sobre un fondo gris liso en lugar de uno dividido entre claro y oscuro.",
      },
    ],
  },
  "0-16-2": {
    title: "Un poco más de borde",
    changes: [
      {
        title: "Bordes que vuelven a verse",
        description:
          "Los controles y las tarjetas mantienen sus caras planas y recuperan un borde tenue, la mitad de intenso que antes de la 0.16.1.",
      },
    ],
  },
  "0-16-1": {
    title: "Controles más serenos",
    changes: [
      {
        title: "Caras planas, bordes más suaves",
        description:
          "Los botones, campos, menús y tarjetas ya no tienen sombreado en su cara ni un contorno claro alrededor, así que solo la luz y la sombra los elevan, en apariencia clara y oscura.",
      },
    ],
  },
  "0-16-0": {
    title: "Texto en directo a tu gusto y una sola lista de modelos de voz",
    changes: [
      {
        title: "Elige cómo se ve el texto en directo",
        description:
          "«Ajustes» > «Vista previa en directo» ofrece cinco estilos («Cristal», «Sólido», «Escarcha», «Subtítulo» y «Solo texto»), de una a cuatro líneas y tres tamaños de texto, cada uno con su vista previa.",
      },
      {
        title: "Mira qué modelos muestran texto en directo",
        description:
          "Los modelos locales que pueden mostrar texto mientras hablas llevan la etiqueta «Texto en directo» en «Modelos».",
      },
      {
        title: "Una sola lista de modelos de voz",
        description:
          "«Modelos» reúne la voz local y en la nube en una sección, «Modelos de voz»: elige «En este Mac» o «Nube» y luego el proveedor. Al elegir un proveedor local se muestran todos sus modelos.",
      },
      {
        title: "Un aviso más breve",
        description:
          "Si el modelo elegido no puede mostrar texto en directo, la ventana de grabación lo dice en una línea durante 1,2 segundos, una vez por perfil y modelo.",
      },
    ],
  },
  "0-15-0": {
    title: "Enviar tras pegar, palabras señaladas y atajos de perfil",
    changes: [
      {
        title: "Pulsa Return cuando el texto ya está pegado",
        description:
          "Mantén Shift mientras grabas, o activa «Enviar automáticamente» en un perfil que uses con chats y agentes de IA, y Glyvox pulsa Return una vez cuando el campo original confirma el texto pegado. El envío automático no se hace en navegadores, correo ni apps de chat, el correo nunca se envía, y Esc durante la breve espera deja el texto sin enviar.",
      },
      {
        title: "Palabras que conviene revisar",
        description:
          "Si el refinamiento cambia un número o una negación, añade un nombre o escribe algo con aspecto de código que no está en tu «Vocabulario», Glyvox pega el texto pero no lo envía, y la ventana de grabación muestra hasta tres de esas palabras.",
      },
      {
        title: "Perfiles que copian o escriben en un archivo",
        description:
          "Un perfil puede «Insertar en el cursor», «Solo copiar» o «Añadir a un archivo» cada dictado como una línea, con {date}, {time} y {app} en la línea.",
      },
      {
        title: "Atajos de perfil y de edición",
        description:
          "Hasta dos perfiles pueden tener su propio atajo, y el atajo de edición reescribe el texto seleccionado con tu voz.",
      },
    ],
  },
  "0-14-1": {
    title: "Una ventana de texto en directo más ligera",
    changes: [
      {
        title: "Texto en directo translúcido",
        description:
          "La ventana de texto en directo sobre la cápsula de grabación es ahora una tarjeta compacta de cristal ahumado: una línea hasta que el texto se ajusta y luego las dos líneas más recientes. Con «Reducir transparencia» es opaca.",
      },
      {
        title: "Un aviso breve en su lugar",
        description:
          "Los modelos que no pueden mostrar texto en directo ya no abren la ventana; un aviso breve nombra el modelo mientras la grabación continúa.",
      },
    ],
  },
  "0-14-0": {
    title: "Español, japonés y mejores valores predeterminados en cada idioma",
    changes: [
      {
        title: "Usa Glyvox en español o japonés",
        description:
          "La interfaz, los menús nativos y las frases de Atajos de Apple están disponibles en español y japonés, según el idioma de tu Mac. Las instrucciones de los atajos son frases completas en cada idioma, y los controles se ensanchan para que quepan etiquetas más largas.",
      },
      {
        title: "Valores predeterminados adaptados a tu idioma",
        description:
          "Una configuración nueva en un Mac sin chino ya no empieza con la escritura china tradicional ni con una configuración regional de Taiwán para Apple Speech; el ajuste de escritura china solo se aplica al mandarín y al cantonés, y solo aparece con ellos. La vista previa en directo muestra todos los idiomas que admite tu Mac.",
      },
      {
        title: "Modelos locales recomendados para siete idiomas más",
        description:
          "La configuración inicial y Modelos recomiendan según la medición propia de Glyvox en español, francés, portugués, ruso, árabe, hindi e indonesio: Qwen3-ASR 1.7B, con opciones más ligeras en Macs con 8 GB de memoria o menos (Parakeet TDT v3, GigaAM v3 o Whisper Large v3 Turbo, según el idioma).",
      },
      {
        title: "El refinamiento respeta tu idioma",
        description:
          "Si el refinamiento cambia el idioma en el que hablaste, en cualquier escritura, se descarta y se usa la transcripción sin procesar. Los dictados en tailandés, lao, jemer y birmano ya no se omiten por demasiado cortos, y la configuración ya no ofrece Apple Intelligence para un idioma que no puede escribir.",
      },
    ],
  },
  "0-13-0": {
    title: "Datos de uso anónimos e informes de fallos opcionales",
    changes: [
      {
        title: "Elige si compartes datos de uso anónimos",
        description:
          "Las descargas de glyvox.com preguntan una vez si quieres compartir recuentos de uso anónimos e informes de fallos, con la lista de lo que se comparte y lo que nunca se comparte. No se envía nada antes de que elijas, puedes desactivarlo cuando quieras en Ajustes > Comportamiento, y las versiones compiladas desde el código nunca envían nada. Nunca se envían tus palabras, transcripciones, audio, vocabulario, nombres de apps, títulos de ventana, URL, rutas de archivo ni claves.",
      },
      {
        title: "Texto en directo de Apple Speech como modelo seleccionado",
        description:
          "Cuando Apple Speech es tu modelo de voz y la vista previa en directo usa el modelo seleccionado, el texto en directo aparece ahora en la ventana de grabación y durante las reuniones.",
      },
    ],
  },
  "0-12-1": {
    title: "Inserción más estable en Macs ocupados",
    changes: [
      {
        title: "Confirma el destino de forma más fiable",
        description:
          "Antes de grabar, Glyvox comprueba que el campo de texto y el cursor han dejado de cambiar. Ahora también los lee dos veces seguidas, para que un Mac lento u ocupado no acepte un campo que aún se mueve y luego informe de que el destino cambió.",
      },
    ],
  },
  "0-12-0": {
    title: "Perfiles según la app, texto en directo y chino simplificado",
    changes: [
      {
        title: "Elige un perfil para cada app",
        description:
          "Perfiles > Perfil según la app asigna una app, o una familia como editores de código, terminales, correo, chat o documentos, a uno de tus perfiles. Está desactivado por defecto, e Inicio indica qué regla tiene un perfil que aún necesita configuración.",
      },
      {
        title: "Mira el texto en directo de tu modelo local",
        description:
          "La vista previa en directo puede usar el modelo de voz seleccionado (Parakeet, SenseVoice u Orukeet) además de Apple Speech, en la ventana de grabación y al grabar una reunión. La transcripción final no cambia.",
      },
      {
        title: "Usa Glyvox en chino simplificado",
        description:
          "La interfaz, los menús nativos y las frases de Atajos de Apple están disponibles en chino simplificado. Una configuración nueva en un Mac en chino simplificado empieza con la escritura simplificada.",
      },
      {
        title: "Un mejor primer modelo para inglés, japonés y coreano",
        description:
          "La configuración inicial recomienda Parakeet TDT v2 para inglés y Qwen3-ASR 1.7B para japonés y coreano, según la medición propia de Glyvox. SenseVoice instala ahora el modelo multilingüe original; el ajuste fino para cantonés que instalaban la 0.11.0 y anteriores sigue funcionando como SenseVoice Cantonese.",
      },
      {
        title: "Tu vocabulario ayuda al reconocimiento en el dispositivo",
        description:
          "Qwen3-ASR, Parakeet y Orukeet usan las grafías del Vocabulario mientras reconocen la voz. Puedes desactivarlo en Ajustes > Comportamiento.",
      },
      {
        title: "Transcripciones locales más limpias",
        description:
          "Se cortan las repeticiones en bucle, se reintenta cuando se detecta mal el idioma, y SenseVoice y FireRedASR2 escriben el inglés con mayúsculas normales y puntuación. Los kanji japoneses ya no se convierten a escritura china, y si el refinamiento convierte japonés o coreano en chino, se vuelve a tu transcripción.",
      },
      {
        title: "Reuniones que recuerdan los nombres de los hablantes",
        description:
          "Los nombres de hablante que escribes se sugieren en reuniones posteriores, y «Resumir» ofrece «Resumen breve», «Tareas pendientes», «Decisiones y seguimientos» y «Acta de reunión».",
      },
      {
        title: "Una página Modelos más sencilla",
        description:
          "Modelos se abre con la recomendación para tu idioma y algunas alternativas, con «Mostrar todos los modelos» para la lista completa y los nombres completos de los idiomas en cada fila.",
      },
      {
        title: "Pega en Ghostty 1.3 sin errores",
        description:
          "Ghostty 1.3 muestra a Glyvox un cursor de texto, lo que hacía que cada pegado informara de que no se pudo confirmar. Ahora recibe un solo pegado y ningún aviso, como otras terminales que dibujan su propio texto.",
      },
      {
        title: "Menos uso de memoria",
        description:
          "Cuando macOS informa de presión de memoria, se descargan de memoria los modelos de voz locales inactivos y los modelos de LM Studio que cargó Glyvox. Un dictado en curso conserva su modelo.",
      },
    ],
  },
  "0-11-0": {
    title: "Interfaz en chino tradicional y entrega fiable",
    changes: [
      {
        title: "Usa Glyvox en chino tradicional",
        description:
          "La interfaz, los menús nativos y las frases de Atajos de Apple están disponibles en chino tradicional (Taiwán) y siguen el idioma de macOS. Los nombres de los perfiles integrados aparecen en el idioma de la interfaz hasta que los renombras.",
      },
      {
        title: "Dicta de nuevo justo después de pegar",
        description:
          "Un atajo pulsado mientras se restauraba el portapapeles o se guardaba el Historial podía ignorarse. Ahora Glyvox está listo en cuanto se confirma la entrega, y un pegado más reciente nunca recupera un portapapeles anterior.",
      },
      {
        title: "Pega en terminales que dibujan su propio texto",
        description:
          "Warp, Zed, Ghostty, kitty, Alacritty y WezTerm reciben un solo pegado sin errores, y el Historial lo marca como «Pegado, sin confirmar». Tu portapapeles vuelve a los dos segundos. Otras apps sin un cursor visible siguen dejando el texto en el portapapeles con un aviso de recuperación.",
      },
      {
        title: "Sigue dictando mientras esperan grabaciones",
        description:
          "Una grabación guardada tras un fallo de voz ya no bloquea nuevos dictados. Pueden esperar hasta tres grabaciones o 15 minutos de audio para reintentarlas o descartarlas; cuando queda poco espacio, la siguiente grabación se detiene antes y explica por qué.",
      },
      {
        title: "Configuración más clara en Inicio y en la bienvenida",
        description:
          "Inicio da por listo un modelo de voz instalado aunque aún no se haya cargado, e indica los bloqueos por prueba, licencia o grabaciones guardadas. «Pruébalo» se completa ahora con un dictado real, y «Listo» ofrece el refinamiento con Apple Intelligence cuando el Mac lo admite.",
      },
      {
        title: "Modelos locales recomendados y verificados",
        description:
          "A un Mac en chino se le recomienda Qwen3-ASR 1.7B, o primero SenseVoice con 8 GB de memoria o menos. Modelos se abre con esa recomendación y los modelos verificados, y el resto queda en «Experimental». Las descargas de Qwen3-ASR y Whisper están fijadas y se comprueban por tamaño y SHA-256 antes de instalarlas.",
      },
      {
        title: "Ajusta el tamaño del texto",
        description:
          "Ajustes > Aspecto > Tamaño del texto ofrece Normal, Grande y Máximo, y en los tamaños mayores el texto pasa a otra línea en lugar de cortarse. Cada control tiene ahora un nombre y un estado para VoiceOver.",
      },
      {
        title: "Empieza y guarda dictados más rápido",
        description:
          "El micrófono se abre en cuanto pasan las comprobaciones de configuración, el refinamiento se prepara mientras hablas y guardar un dictado ya no recorre el audio guardado. Una grabación larga mantiene cargado su modelo de voz local hasta que termina el procesamiento.",
      },
      {
        title: "Compila Glyvox desde el código más fácilmente",
        description:
          "Ajustes > Actualizaciones > Agradecimientos muestra los avisos de terceros, y las versiones compiladas desde el código se abren ahora sin el equipo de firma del proyecto.",
      },
    ],
  },
  "0-10-2": {
    title: "Llega la versión preliminar de AssemblyAI Universal-3.6 Pro",
    changes: [
      {
        title: "Elige la versión preliminar por lotes de 3.6 Pro",
        description:
          "Modelos y Perfiles ofrecen ahora Universal-3.6 Pro (Preview) mediante la API preliminar de audio pregrabado de AssemblyAI. Universal-3.5 Pro sigue disponible y conserva las selecciones guardadas. La disponibilidad de la versión preliminar y la calidad de la transcripción aún deben verificarse con una cuenta de AssemblyAI.",
      },
      {
        title: "La solicitud usa el modelo de voz seleccionado",
        description:
          "Las solicitudes a AssemblyAI usan el modelo que eliges. Los fallos de la versión preliminar no se reintentan con 3.5 Pro, y una respuesta que indica otra versión del modelo se rechaza en lugar de registrarse como una transcripción correcta de 3.6 Pro.",
      },
    ],
  },
  "0-10-1": {
    title: "Recupera modelos atascados y añade luces disco",
    changes: [
      {
        title: "Cambia de un modelo de voz atascado",
        description:
          "La carga de modelos tiene ahora un límite de dos minutos. Al cancelar o cambiar de modelo, la siguiente selección queda libre mientras el trabajo nativo pendiente se limpia de forma segura. Un modelo que aún se está limpiando queda protegido de cargas duplicadas y de la eliminación.",
      },
      {
        title: "Colores de grabación que responden a tu voz",
        description:
          "El nuevo interruptor «Luces disco» añade colores fluidos a Clásico, Cubo, Sónico, Órbita y Seda. La energía de la voz y los acentos de las sílabas dan forma a la paleta, que se asienta en las pausas y se congela durante la entrega. Con «Reducir movimiento», los colores quedan quietos.",
      },
    ],
  },
  "0-10-0": {
    title: "Más modelos de voz locales y configuración guiada",
    changes: [
      {
        title: "Estilos animados para la ventana de grabación",
        description:
          "Mini pasa a llamarse Clásico, con una vista previa animada en Ajustes y el mismo tamaño de cápsula que los demás estilos. Las vistas previas, más grandes, muestran los cinco estilos, incluidos los anillos plateados entrelazados de Órbita y la cinta metálica plegada de Seda.",
      },
      {
        title: "Más modelos de voz en el dispositivo",
        description:
          "El catálogo local añade Whisper Large v3, Turbo comprimido, opciones GGUF y Core ML fijadas, Distil-Whisper y Orukeet. Modelos, Perfiles y Reuniones comparten la selección exacta del modelo, los límites de idioma y las comprobaciones de descarga.",
      },
      {
        title: "Aprende a dictar paso a paso",
        description:
          "Seis pasos de configuración opcionales te guían para elegir la voz, conceder permisos, practicar el atajo y hacer tu primer dictado. Las descargas de modelos continúan entre pasos, y la práctica del atajo pausa la grabación.",
      },
      {
        title: "Reuniones más claras y controles coherentes",
        description:
          "Las tarjetas de reunión mantienen la siguiente acción junto a un reproductor compacto. La edición de transcripciones tiene acciones fijas en la cabecera y el pie, y botones, selectores y campos de texto comparten una misma forma redondeada.",
      },
    ],
  },
  "0-9-1": {
    title: "Corrige el audio y los controles de las reuniones",
    changes: [
      {
        title: "Lee y elige apps para la reunión",
        description:
          "El selector de apps da ahora a cada app una fila de altura completa, crece a medida que se cargan las fuentes y desplaza las listas más largas. «Actualizar», los estados vacíos y los errores siguen visibles.",
      },
      {
        title: "Escucha las nuevas grabaciones en ambos canales",
        description:
          "Las reuniones nuevas y recuperadas mezclan el micrófono y el audio de las apps en canales izquierdo y derecho idénticos. Los archivos guardados antes no cambian. Los medidores de las reuniones usan ahora la misma respuesta lineal y la misma escala de diez celdas que el selector de micrófono.",
      },
      {
        title: "Controles principales coherentes",
        description:
          "Las acciones de grabar, transcribir y guardar la transcripción usan cápsulas azules en relieve con los mismos estados de pulsado y desactivado que los demás botones neumórficos de Glyvox.",
      },
    ],
  },
  "0-9-0": {
    title: "Un espacio propio para las reuniones",
    changes: [
      {
        title: "Encuentra cada reunión y transcripción",
        description:
          "Reuniones tiene ahora su propia página en la barra lateral. Cada grabación tiene una acción directa para transcribirla, versiones guardadas de la transcripción, controles de recuperación, acceso desde el Finder y exportación de audio. El Historial se centra en el dictado.",
      },
      {
        title: "Elige entre más modelos de transcripción locales",
        description:
          "La transcripción de archivos con etiquetas de hablante admite ocho modelos locales, entre ellos los dos tamaños de Qwen3-ASR, Cohere, SenseVoice, FireRed, Parakeet y Apple Speech, además de Whisper Turbo. Los motores añadidos muestran marcas de tiempo por segmento; Whisper conserva las marcas de tiempo por palabra.",
      },
      {
        title: "Empieza a grabar con menos pasos",
        description:
          "Una hoja de reunión compacta te permite elegir el audio de las apps e incluir tu micrófono. El selector de apps se abre al instante, y las grabaciones guardadas siguen visibles tras reiniciar. Modelos aparece ahora encima de Ajustes, el nuevo nombre de Configuración.",
      },
      {
        title: "Más opciones de voz en la nube y una recuperación más clara",
        description:
          "Las integraciones de voz nativas añaden AssemblyAI, Cartesia, Speechmatics, xAI, Mistral y Gemini. Las pantallas de datos bloqueados y de recuperación permiten ahora salir con normalidad, y la limpieza en curso sigue protegida.",
      },
    ],
  },
  "0-8-1": {
    title: "Recupera el texto cuando no se puede confirmar un pegado",
    changes: [
      {
        title: "El texto sin confirmar sigue disponible",
        description:
          "Glyvox comprueba ahora el texto del destino antes de dar por bueno un pegado. Si un editor ignora el pegado o no puede exponer su texto, tu transcripción se queda en el portapapeles y aparece un aviso de recuperación. Revisa el destino antes de volver a pegar; Glyvox nunca reintenta por sí solo un pegado dudoso.",
      },
      {
        title: "Los detalles de recuperación se guardan en el Historial",
        description:
          "El Historial guarda la transcripción y el diagnóstico de la entrega cuando no se puede confirmar un pegado, también después de un refinamiento correcto. Si otra app cambia el portapapeles, su contenido más reciente se conserva y el aviso te remite al Historial.",
      },
    ],
  },
  "0-8-0": {
    title: "Grabaciones, captura de reuniones y búsqueda en Configuración",
    changes: [
      {
        title: "Conserva el audio con independencia de las transcripciones",
        description:
          "Explora y exporta grabaciones, importa archivos multimedia, edita transcripciones con hablantes y captura el audio de reuniones. El audio guardado sigue disponible para transcribirlo y recuperarlo, con controles de limpieza separados para grabaciones y texto.",
      },
      {
        title: "Encuentra ajustes y elige tu ventana de grabación",
        description:
          "Busca en Configuración por nombre o descripción del ajuste. Elige las ventanas de grabación Mini, Cubo o Sónico, activa un temporizador opcional y elige iconos de app distintos para el modo claro y el oscuro.",
      },
      {
        title: "Protección de la privacidad y del trabajo interrumpido",
        description:
          "Las comprobaciones de redirección de proveedores, los límites del contexto del navegador y la recuperación de limpiezas interrumpidas son más estrictos. Las comprobaciones compartidas de ocupación protegen las operaciones en curso, y el desplazamiento del Historial y los avisos de recuperación reciben correcciones de fiabilidad.",
      },
    ],
  },
  "0-7-0": {
    title: "Mantén pulsado para empezar con «Retardo de activación»",
    changes: [
      {
        title: "Evita dictados accidentales",
        description:
          "Ajusta «Retardo de activación» de 0 a 1000 ms en Configuración. Las pulsaciones cortas conservan la acción normal de la tecla del atajo; mantenerla más allá del retardo inicia el dictado. Por defecto está desactivado, y la detención sigue siendo inmediata.",
      },
      {
        title: "Grabaciones de diez minutos como máximo",
        description:
          "El límite de grabación va ahora de 10 segundos a 10 minutos. Los límites guardados más largos se reducen a diez minutos, y se conservan las opciones más cortas y el valor predeterminado de cinco minutos. El audio importado mantiene sus propios límites.",
      },
    ],
  },
  "0-6-2": {
    title: "Los idiomas de voz siguen a cada modelo",
    changes: [
      {
        title: "Elige un idioma compatible",
        description:
          "Las opciones de idioma siguen ahora al modelo de voz activo, incluidos los modelos propios de cada perfil. Las combinaciones no compatibles se detienen antes de grabar, con una explicación. Parakeet no admite chino.",
      },
      {
        title: "Fija el idioma para Cohere",
        description:
          "El modelo local Cohere Transcribe necesita ahora que elijas un idioma. La detección automática no está disponible en este entorno porque puede convertir la voz en chino en un texto en inglés incorrecto.",
      },
      {
        title: "Opciones de idioma aplicadas de forma coherente",
        description:
          "SenseVoice recibe el idioma elegido, Qwen usa los nombres de idioma esperados y Apple Speech muestra las configuraciones regionales disponibles en el sistema. Cambiar de modelo conserva tu preferencia compartida.",
      },
    ],
  },
  "0-6-1": {
    title: "El contexto de la app pasa a ser opcional",
    changes: [
      {
        title: "Elige cuándo compartir el contexto de la app",
        description:
          "«Leer el contexto de la app» está ahora desactivado por defecto cuando no hay ninguna preferencia guardada. Las elecciones existentes se conservan, y la inserción en el cursor sigue funcionando de forma independiente.",
      },
      {
        title: "Un icono de app neutro",
        description:
          "El icono de la app usa ahora los mismos grises neutros, la misma onda en relieve y el mismo cursor grafito que la ventana de la app.",
      },
    ],
  },
  "0-6-0": {
    title: "Un modelo de voz para cada perfil",
    changes: [
      {
        title: "Elige la voz en cada perfil",
        description:
          "Asigna un modelo de voz a un perfil de escritura o sigue usando el predeterminado de la app. Al cambiar de perfil, esa elección se aplica a la siguiente grabación.",
      },
      {
        title: "Lee un dictado desde Inicio",
        description:
          "Haz clic en una barra de la onda para abrir su transcripción. Despliega el texto largo, cópialo o pasa a otro dictado sin salir de Inicio.",
      },
      {
        title: "Encuentra modelos más fácilmente",
        description:
          "Explora los modelos de voz por proveedor, con iconos de marca y etiquetas del servicio que los aloja. Filtrar la lista no cambia tu modelo activo.",
      },
      {
        title: "Progreso y controles más claros",
        description:
          "Las barras y los porcentajes de descarga avanzan a la vez. Las cabeceras de página, más cortas, dejan más espacio al contenido, y el menú agrupa los controles de modelos y las acciones de recuperación.",
      },
    ],
  },
  "0-5-1": {
    title: "Modelos listos cuando tú lo estás",
    changes: [
      {
        title: "Empieza tras una pausa de inactividad",
        description:
          "Al empezar un dictado se vuelve a cargar automáticamente un modelo de voz instalado. Por defecto, los modelos inactivos se quitan de la memoria a los 30 minutos, y puedes elegir 5, 10 o 30 minutos, o «Nunca».",
      },
      {
        title: "Mira el progreso real de las descargas",
        description:
          "Las descargas de modelos informan de los bytes recibidos a lo largo de cada archivo. La preparación y la descompresión muestran actividad en lugar de un porcentaje inventado.",
      },
      {
        title: "Los mensajes se cierran solos",
        description:
          "Los errores, los avisos de recuperación y las confirmaciones se muestran durante cinco segundos y luego se desvanecen. Los detalles de recuperación siguen disponibles en Inicio y en el Historial cuando corresponde.",
      },
      {
        title: "Una barra lateral más precisa",
        description:
          "Un icono en relieve sigue al hueco de selección deslizante. El botón del micrófono, el botón de la barra lateral y las sombras de las tarjetas mantienen una posición y una profundidad coherentes.",
      },
    ],
  },
  "0-5-0": {
    title: "La app cambia de forma",
    changes: [
      {
        title: "Un solo material en toda la ventana",
        description:
          "Islas de página redondeadas, tarjetas y controles en relieve, selecciones hundidas y una onda neutra en Inicio comparten la misma luz y sombra en las dos apariencias.",
      },
      {
        title: "Una navegación que se mueve contigo",
        description:
          "El hueco seleccionado de la barra lateral se desliza entre páginas. La marca tallada y el marco de ventana opaco completan la nueva interfaz.",
      },
      {
        title: "El inglés se queda en inglés",
        description:
          "Las indicaciones de escritura china solo se envían cuando el chino está seleccionado, lo que evita traducciones no deseadas al detectar automáticamente el idioma de voz.",
      },
      {
        title: "Confirmaciones del portapapeles más discretas",
        description:
          "Las confirmaciones del portapapeles se cierran solas. La siguiente versión, la 0.5.1, extiende el cierre temporizado a todos los mensajes de la ventana de grabación.",
      },
    ],
  },
  "0-4-6": {
    title: "Conserva las palabras que acabas de decir",
    changes: [
      {
        title: "Los dictados anteriores no se cuelan en los nuevos",
        description:
          "El refinamiento separa el contexto de la transcripción actual y comprueba la fidelidad para reducir las frases reutilizadas y las traducciones no deseadas.",
      },
      {
        title: "Un menú compacto y una selección más clara",
        description:
          "Los títulos dinámicos largos del menú caben en su anchura, y el destino activo de la barra lateral se asienta en un hueco más hundido.",
      },
    ],
  },
  "0-4-5": {
    title: "Compatibilidad con editores que no exponen el cursor",
    changes: [
      {
        title: "Pega a través de la app activa",
        description:
          "Los editores que no exponen un cursor de texto accesible pueden usar el pegado a través de la ventana de la app, y los cambios de destino siguen activando la recuperación.",
      },
    ],
  },
  "0-4-4": {
    title: "Lee el error completo",
    changes: [
      {
        title: "Espacio para los diagnósticos",
        description:
          "La cápsula de grabación se amplía para mostrar los mensajes de error y de recuperación completos. Los mensajes demasiado largos se desplazan dentro de la pantalla.",
      },
      {
        title: "Copia el mensaje completo",
        description:
          "La acción «Copiar mensaje», al final, copia el diagnóstico sin quitar el foco a la app que estabas usando.",
      },
    ],
  },
  "0-4-3": {
    title: "Te sigue entre apps",
    changes: [
      {
        title: "Espera a que el destino se asiente",
        description:
          "Glyvox espera a la app, el campo de texto y el cursor seleccionados cuando hay un cambio de app en curso. Las lecturas de foco transitorias pueden asentarse antes de la entrega.",
      },
    ],
  },
  "0-4-2": {
    title: "Una sola vía de pegado, más segura",
    changes: [
      {
        title: "Sin intentos de inserción en conflicto",
        description:
          "La entrega del texto usa una única vía de pegado normal en lugar de una escritura especulativa por Accesibilidad seguida de un pegado.",
      },
      {
        title: "El texto se conserva al cancelar",
        description:
          "Si se cancela después de que empiece la entrega, el texto dictado se queda en el portapapeles el tiempo suficiente para que el destino lo lea.",
      },
    ],
  },
  "0-4-1": {
    title: "Un dictado diario más fiable",
    changes: [
      {
        title: "Los iPhone no seleccionados siguen desconectados",
        description:
          "Al abrir el selector de micrófono, solo se previsualiza un micrófono de Continuidad cuando está seleccionado, también a través de «Predeterminado del sistema».",
      },
      {
        title: "Recorre el Historial con accesibilidad",
        description:
          "Las marcas de tiempo visibles siguen la navegación por la línea de tiempo, y las entradas fuera de pantalla salen de la representación accesible cuando vuelves arriba.",
      },
      {
        title: "Recuperación del foco y de fallos del proveedor",
        description:
          "La inserción espera al foco y la selección del editor. Los fallos de Claude conservan la transcripción original con un diagnóstico útil; la hoja de licencia usa menos controles.",
      },
    ],
  },
  "0-4-0": {
    title: "Un primer dictado guiado",
    changes: [
      {
        title: "Aprende haciendo",
        description:
          "Una bienvenida opcional te guía por los permisos y la configuración de la voz, y luego te deja probar un dictado real.",
      },
      {
        title: "Prueba y activa la versión oficial",
        description:
          "Las versiones oficiales añaden una prueba de 14 días con todas las funciones, que inicias tú, y la activación de la licencia. Las ediciones compiladas por ti siguen totalmente desbloqueadas.",
      },
      {
        title: "El texto largo se queda dentro del Historial",
        description:
          "Las transcripciones largas y las selecciones de texto se quedan dentro de sus tarjetas. La cápsula de grabación se ajusta a su etiqueta y se desvanece tras una entrega correcta.",
      },
      {
        title: "Una licencia de código abierto explícita",
        description:
          "El repositorio adopta GPL-3.0-only, con la licencia enlazada desde el sitio web.",
      },
    ],
  },
  "0-3-0": {
    title: "Inteligencia local, reproducción y automatización",
    changes: [
      {
        title: "Refina con Apple Intelligence",
        description:
          "En los Macs compatibles con macOS 26 o posterior, una sesión de Foundation Models en el dispositivo limpia cada dictado. Si el refinamiento no está disponible o falla, se conserva la transcripción sin procesar.",
      },
      {
        title: "Más formas de oír y revisar la voz",
        description:
          "Parakeet TDT v3 se suma al reconocimiento de voz local. Las vistas previas opcionales de transcripción en directo muestran palabras provisionales mientras grabas.",
      },
      {
        title: "Guarda y reproduce el audio",
        description:
          "Activa la conservación del audio de los dictados, reprodúcelo desde el Historial y reintenta la transcripción a partir de la grabación guardada.",
      },
      {
        title: "Conecta el dictado con tu flujo de trabajo",
        description:
          "Inicia y detén el dictado con Atajos, y envía el texto entregado a un script configurado.",
      },
      {
        title: "Mejor fidelidad del texto y un mejor Historial",
        description:
          "El refinamiento corrige términos y conserva el texto literal. El Historial limita el trabajo durante el desplazamiento, añade fechas a su línea de tiempo y gana un desenfoque progresivo en la cabecera.",
      },
    ],
  },
  "0-2-0": {
    title: "Nuevos controles de voz y una interfaz renovada",
    changes: [
      {
        title: "Comprueba tu conexión",
        description:
          "Prueba el acceso a la API de Soniox, Groq, ElevenLabs, OpenAI y Deepgram antes de dictar. OpenRouter añade controles de modelo y de proveedor.",
      },
      {
        title: "Compara los modelos de voz compatibles",
        description:
          "Explora los modelos de cada proveedor con sus precios y la información de calidad y velocidad disponible, enlazada a la documentación oficial. Las métricas no publicadas quedan señaladas.",
      },
      {
        title: "Una interfaz nativa renovada",
        description:
          "Una barra lateral contraíble, medidores de micrófono en directo y una línea de tiempo desplazable en el Historial se suman a ajustes y listas de modelos coherentes.",
      },
      {
        title: "Recupera el trabajo interrumpido",
        description:
          "Los requisitos de grabación se comprueban antes de capturar. El audio de voz que falla sigue disponible para reintentarlo o descartarlo, y los errores de refinamiento conservan la transcripción sin procesar.",
      },
      {
        title: "Un número de versión para la versión con funciones",
        description:
          "Esta versión tiene las mismas funciones que la 0.1.9, compilación 44, con un nuevo número de versión menor. Su instalador está firmado con Apple Development y no está notarizado.",
      },
    ],
  },
  "0-1-9": {
    title: "Toman forma los controles de escritorio",
    changes: [
      {
        title: "Elige y prueba un micrófono",
        description:
          "El panel del micrófono añade una vista previa del nivel de entrada en directo. Los controles de la barra lateral y de los perfiles se vuelven más compactos a lo largo de esta serie de compilaciones.",
      },
      {
        title: "Edita las reglas de refinamiento compartidas",
        description:
          "La edición del prompt base se suma a la personalización de perfiles, para que las instrucciones compartidas se puedan guardar o restaurar.",
      },
      {
        title: "Un sitio web y un instalador con marca",
        description:
          "El sitio web en Astro y una imagen de disco propia para arrastrar a Aplicaciones se suman al proyecto. Las compilaciones posteriores de esta serie desembocan en la versión con funciones 0.2.0.",
      },
    ],
  },
  "0-1-8": {
    title: "Haz tuyos los perfiles de escritura",
    changes: [
      {
        title: "Edita, duplica y restablece",
        description:
          "Los perfiles ganan un editor abierto, cambio de nombre en línea y duplicación, incluido el comportamiento de «Literal». Las reglas compartidas ofrecen «Guardar», «Cancelar» y «Restaurar valores predeterminados».",
      },
    ],
  },
  "0-1-7": {
    title: "Menos interrupciones durante la configuración",
    changes: [
      {
        title: "Pide acceso a las claves solo cuando hace falta",
        description:
          "La navegación entre páginas y las comprobaciones en segundo plano dejan de pedir permiso al Llavero. Las claves protegidas tienen una acción de acceso explícita, y las lecturas denegadas conservan las credenciales guardadas.",
      },
      {
        title: "Captura el canal de entrada seleccionado",
        description:
          "La captura del micrófono usa el canal elegido. Soltar el atajo mientras el permiso está pendiente impide que empiece una grabación con retraso.",
      },
    ],
  },
  "0-1-6": {
    title: "Más proveedores de refinamiento",
    changes: [
      {
        title: "Usa Cerebras o Groq",
        description:
          "Elige Cerebras o Groq para refinar el texto, con independencia de tu proveedor de reconocimiento de voz.",
      },
    ],
  },
  "0-1-5": {
    title: "Una identidad estable para las actualizaciones",
    changes: [
      {
        title: "Una firma coherente",
        description:
          "Las versiones firmadas con certificado sustituyen a la identidad ad hoc anterior. El proceso de actualización comprueba la continuidad de la firma; al actualizar desde compilaciones antiguas puede que tengas que volver a conceder los permisos.",
      },
    ],
  },
  "0-1-4": {
    title: "Recuperación tras interrupciones del micrófono",
    changes: [
      {
        title: "Reanuda una entrada interrumpida",
        description:
          "La captura del micrófono se recupera de las interrupciones de la entrada, y el espaciado de los ajustes es más coherente.",
      },
    ],
  },
  "0-1-3": {
    title: "Apps de desarrollo e instaladas por separado",
    changes: [
      {
        title: "Se reconoce la app correcta",
        description:
          "Las compilaciones de desarrollo y las instaladas usan identidades distintas, con el estado de los permisos actualizado para que las comprobaciones de acceso se apliquen a la app correcta.",
      },
    ],
  },
  "0-1-2": {
    title: "Respeta el micrófono del sistema",
    changes: [
      {
        title: "Se conserva la ruta seleccionada",
        description:
          "La captura mantiene la ruta del micrófono del sistema en lugar de sustituir inesperadamente la entrada que elegiste.",
      },
    ],
  },
  "0-1-1": {
    title: "Las primeras compilaciones empaquetadas",
    changes: [
      {
        title: "Recuerda tu elección de micrófono",
        description:
          "El micrófono predeterminado pasa a formar parte de la configuración, y las versiones compiladas localmente llegan como DMG con un canal de actualizaciones de Sparkle firmado.",
      },
    ],
  },
  "initial-source": {
    title: "Glyvox llega a GitHub",
    changes: [
      {
        title: "Habla en la app que usas",
        description:
          "Mantén pulsado un atajo, habla y suelta para insertar texto en el cursor. Glyvox se queda en la barra de menús entre grabaciones.",
      },
      {
        title: "Elige cada paso por separado",
        description:
          "Usa reconocimiento de voz local o en la nube y elige el refinamiento por separado. Los perfiles de escritura editables, las correcciones de vocabulario y el Historial local forman parte de la versión compilada desde el código.",
      },
    ],
  },
};
