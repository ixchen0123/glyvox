import { locales, type Locale } from "../i18n";

/**
 * What the pictures in the guides say (components/figures), in the order of
 * `locales`: English, Traditional Chinese, Simplified Chinese, Spanish,
 * Japanese. A plain string is the same everywhere.
 *
 * Glyvox's own labels are the app's (Sources/App/Localizable.xcstrings and
 * GlyvoxCore's catalog); macOS, Google and Chrome names are the ones their
 * makers use in that language, as the guide beside the picture quotes them.
 */
export type Words = string | readonly [string, string, string, string, string];
export const say = (words: Words, locale: Locale) =>
  typeof words === "string" ? words : words[locales.indexOf(locale)];

const glyvox = "Glyvox";
const systemSettings: Words = [
  "System Settings",
  "系統設定",
  "系统设置",
  "Ajustes del Sistema",
  "システム設定",
];
const keyboard: Words = ["Keyboard", "鍵盤", "键盘", "Teclado", "キーボード"];
const dictation: Words = ["Dictation", "聽寫", "听写", "Dictado", "音声入力"];
const privacy: Words = [
  "Privacy & Security",
  "隱私權與安全性",
  "隐私与安全",
  "Privacidad y seguridad",
  "プライバシーとセキュリティ",
];
const microphone: Words = [
  "Microphone",
  "麥克風",
  "麦克风",
  "Micrófono",
  "マイク",
];
const accessibility: Words = [
  "Accessibility",
  "輔助使用",
  "无障碍",
  "Accesibilidad",
  "アクセシビリティ",
];
const settings: Words = ["Settings", "設定", "设置", "Ajustes", "設定"];
const models: Words = ["Models", "模型", "模型", "Modelos", "モデル"];
const profiles: Words = ["Profiles", "模式", "模式", "Perfiles", "モード"];
const speechModel: Words = [
  "Speech model",
  "語音模型",
  "语音模型",
  "Modelo de voz",
  "音声モデル",
];
const recording: Words = ["Recording", "錄音", "录音", "Grabación", "録音"];
export const terminal: Words = [
  "Terminal",
  "終端機",
  "终端",
  "Terminal",
  "ターミナル",
];
const clean: Words = ["Clean", "整理", "整理", "Limpio", "クリーン"];
const speechModels: Words = [
  "Speech models",
  "語音模型",
  "语音模型",
  "Modelos de voz",
  "音声モデル",
];
const onThisMac: Words = [
  "On this Mac",
  "在這台 Mac 上",
  "在这台 Mac 上",
  "En este Mac",
  "この Mac",
];
const refinement: Words = [
  "Refinement",
  "潤稿",
  "润色",
  "Refinamiento",
  "整形",
];
const provider: Words = [
  "Provider",
  "供應商",
  "提供商",
  "Proveedor",
  "プロバイダ",
];
const download: Words = [
  "Download",
  "下載",
  "下载",
  "Descargar",
  "ダウンロード",
];
const off: Words = ["Off", "關閉", "关闭", "Desactivado", "オフ"];
const commandLine: Words = [
  "Command line and AI agents",
  "命令列與 AI 代理程式",
  "命令行与 AI 智能体",
  "Línea de comandos y agentes de IA",
  "コマンドラインと AI エージェント",
];
const installSkill: Words = [
  "Install Skill",
  "安裝技能",
  "安装技能",
  "Instalar skill",
  "スキルをインストール",
];
const transcribe: Words = [
  "Transcribe",
  "轉錄",
  "转录",
  "Transcribir",
  "文字起こし",
];
const recordAudio: Words = [
  "Record Audio",
  "錄製音訊",
  "录制音频",
  "Grabar audio",
  "音声を録音",
];

/** Spoken beside a drawn switch, for people who cannot see it. */
export const switchState: Record<"on" | "off", Words> = {
  on: ["on", "開啟", "打开", "activado", "オン"],
  off: ["off", "關閉", "关闭", "desactivado", "オフ"],
};

export interface SettingRow {
  /** Left out, the row's name is a plain stroke. */
  label?: Words;
  /** What the row stands under: a model's size, the app it is about. */
  note?: Words;
  /** The control at its end. `true` for a menu draws one with no words. */
  switch?: "on" | "off";
  menu?: Words | true;
  button?: Words;
  level?: boolean;
  /** Checked and ready. */
  tick?: boolean;
  /** How much of it is done, 0 to 100. */
  progress?: number;
  /** Lines of writing under the name. */
  lines?: number;
  /** An open menu: the first choice is the one in use. */
  choices?: Words[];
}
export interface SettingPicture {
  app: Words;
  path: Words[];
  /** `null` is a row the reader passes over. */
  rows: (SettingRow | null)[];
}

export const settingPictures = {
  /* ---- macOS Dictation ---- */
  "mac-on": {
    app: systemSettings,
    path: [keyboard],
    rows: [null, { label: dictation, switch: "on" }, null],
  },
  "mac-shortcut": {
    app: systemSettings,
    path: [keyboard, dictation],
    rows: [
      {
        label: ["Shortcut", "快速鍵", "快捷键", "Atajo", "ショートカット"],
        menu: true,
      },
      {
        label: [
          "Press fn key to",
          "按下 fn 鍵來",
          "按下 fn 键时",
          "Pulsar la tecla fn para",
          "fnキーを押して",
        ],
        menu: true,
      },
    ],
  },
  "mac-voice-control": {
    app: systemSettings,
    path: [accessibility],
    rows: [
      null,
      {
        label: [
          "Voice Control",
          "語音控制",
          "语音控制",
          "Control por voz",
          "音声コントロール",
        ],
        switch: "off",
      },
      null,
    ],
  },
  "mac-screen-time": {
    app: systemSettings,
    path: [
      [
        "Screen Time",
        "螢幕使用時間",
        "屏幕时间",
        "Tiempo de uso",
        "スクリーンタイム",
      ],
      [
        "Content & Privacy",
        "內容與隱私權",
        "内容与隐私",
        "Contenido y privacidad",
        "コンテンツとプライバシー",
      ],
      [
        "App & Feature Restrictions",
        "App 與功能限制",
        "App 与功能限制",
        "Restricciones de apps y de funciones",
        "アプリと機能の制限",
      ],
    ],
    rows: [
      null,
      {
        label: [
          "Siri & Dictation",
          "Siri 與聽寫",
          "Siri 与听写",
          "Siri y Dictado",
          "Siriと音声入力",
        ],
        switch: "on",
      },
    ],
  },
  "mac-microphone": {
    app: systemSettings,
    path: [keyboard, dictation],
    rows: [
      null,
      {
        label: [
          "Microphone source",
          "麥克風來源",
          "麦克风来源",
          "Fuente del micrófono",
          "マイクの入力元",
        ],
        menu: ["Automatic", "自動", "自动", "Automático", "自動"],
      },
    ],
  },
  "mac-input": {
    app: systemSettings,
    path: [
      ["Sound", "聲音", "声音", "Sonido", "サウンド"],
      ["Input", "輸入", "输入", "Entrada", "入力"],
    ],
    rows: [
      null,
      {
        label: [
          "Input volume",
          "輸入音量",
          "输入音量",
          "Volumen de entrada",
          "入力音量",
        ],
        level: true,
      },
    ],
  },
  "mac-languages": {
    app: systemSettings,
    path: [keyboard, dictation],
    rows: [
      {
        label: ["Languages", "語言", "语言", "Idiomas", "言語"],
        button: ["Edit", "編輯", "编辑", "Editar", "編集"],
      },
      null,
    ],
  },
  "mac-chrome": {
    app: systemSettings,
    path: [privacy, microphone],
    rows: [null, { label: "Google Chrome", switch: "on" }, null],
  },
  "chrome-site": {
    app: "Chrome",
    path: [
      ["Settings", "設定", "设置", "Configuración", "設定"],
      [
        "Privacy and security",
        "隱私權和安全性",
        "隐私和安全",
        "Privacidad y seguridad",
        "プライバシーとセキュリティ",
      ],
      [
        "Site settings",
        "網站設定",
        "网站设置",
        "Configuración de sitios",
        "サイトの設定",
      ],
    ],
    rows: [
      {
        label: microphone,
        menu: ["Allow", "允許", "允许", "Permitir", "許可"],
      },
      null,
    ],
  },

  /* ---- Glyvox ---- */
  access: {
    app: systemSettings,
    path: [privacy],
    rows: [
      { label: microphone, note: glyvox, switch: "on" },
      {
        label: [
          "Accessibility",
          "輔助使用",
          "辅助功能",
          "Accesibilidad",
          "アクセシビリティ",
        ],
        note: glyvox,
        switch: "on",
      },
    ],
  },
  "speech-model": {
    app: glyvox,
    path: [models, speechModels, onThisMac],
    rows: [
      {
        label: "Cohere Transcribe 2 Nano",
        note: "528 MB",
        button: download,
      },
      null,
      null,
    ],
  },
  "refine-here": {
    app: glyvox,
    path: [models, refinement],
    rows: [
      {
        label: provider,
        choices: [
          off,
          [
            "Apple Intelligence",
            "Apple Intelligence",
            "Apple 智能",
            "Apple Intelligence",
            "Apple Intelligence",
          ],
          [
            "Local / self-hosted",
            "本機／自行架設",
            "本地／自托管",
            "Local / autoalojado",
            "ローカル / セルフホスト",
          ],
        ],
      },
    ],
  },
  "profile-speech": {
    app: glyvox,
    path: [profiles, clean],
    rows: [
      null,
      {
        label: speechModel,
        menu: [
          "Use App Default",
          "使用 App 預設值",
          "使用 App 默认设置",
          "Predeterminado de la app",
          "アプリのデフォルトを使用",
        ],
      },
    ],
  },
  review: {
    app: glyvox,
    path: [profiles, clean],
    rows: [
      null,
      {
        label: [
          "Review before pasting",
          "貼上前確認",
          "粘贴前确认",
          "Revisar antes de pegar",
          "ペースト前に確認",
        ],
        switch: "on",
      },
    ],
  },
  "mixed-model": {
    app: glyvox,
    path: [models, speechModels, onThisMac],
    rows: [
      {
        label: "Qwen3-ASR 1.7B",
        note: ["2.44 GB", "2.44 GB", "2.44 GB", "2,44 GB", "2.44 GB"],
        button: download,
      },
      {
        label: "SenseVoice",
        note: ["239.5 MB", "239.5 MB", "239.5 MB", "239,5 MB", "239.5 MB"],
        button: download,
      },
    ],
  },
  "mixed-language": {
    app: glyvox,
    path: [
      models,
      [
        "Speech options",
        "語音選項",
        "语音选项",
        "Opciones de voz",
        "音声のオプション",
      ],
    ],
    rows: [
      {
        label: ["Language", "語言", "语言", "Idioma", "言語"],
        menu: [
          "Detect Automatically",
          "自動偵測",
          "自动检测",
          "Detectar automáticamente",
          "自動検出",
        ],
      },
      {
        label: [
          "Chinese script",
          "中文繁簡體",
          "中文简繁体",
          "Escritura china",
          "中国語の表記",
        ],
        menu: ["繁體中文", "繁體中文", "简体中文", "繁體中文", "繁體中文"],
      },
    ],
  },
  "mixed-refine": {
    app: glyvox,
    path: [profiles, clean],
    rows: [
      {
        label: [
          "Refine transcript",
          "為逐字稿潤稿",
          "润色转录文本",
          "Refinar transcripción",
          "文字起こしを整形",
        ],
        switch: "on",
      },
      null,
    ],
  },
  "cli-choose": {
    app: glyvox,
    path: [models, refinement],
    rows: [
      { label: provider, menu: "Claude Code" },
      { label: ["Model", "模型", "模型", "Modelo", "モデル"], menu: true },
      {
        label: [
          "Thinking effort",
          "思考強度",
          "思考强度",
          "Esfuerzo de razonamiento",
          "推論の強度",
        ],
        menu: off,
      },
    ],
  },
  "app-rules": {
    app: glyvox,
    path: [
      profiles,
      [
        "Profile by app",
        "依 App 套用模式",
        "各 App 的模式",
        "Perfil según la app",
        "アプリごとのモード",
      ],
    ],
    rows: [
      {
        label: [
          "Choose profile by app",
          "依 App 選擇模式",
          "按 App 选择模式",
          "Elegir perfil según la app",
          "アプリごとにモードを選択",
        ],
        switch: "on",
      },
      {
        label: terminal,
        menu: ["Verbatim", "逐字", "逐字", "Literal", "逐語"],
      },
      { label: ["Mail", "郵件", "邮件", "Mail", "メール"], menu: clean },
    ],
  },
  "cloud-speech": {
    app: glyvox,
    path: [models],
    rows: [
      {
        label: speechModels,
        menu: ["Cloud", "雲端", "云端", "Nube", "クラウド"],
      },
      {
        label: ["API key", "API 金鑰", "API 密钥", "Clave de API", "API キー"],
        button: [
          "Add API Key",
          "加入 API 金鑰",
          "添加 API 密钥",
          "Añadir clave de API",
          "API キーを追加",
        ],
      },
      null,
    ],
  },
  speakers: {
    app: glyvox,
    path: [
      transcribe,
      [
        "Transcription Options…",
        "轉錄選項⋯",
        "转录选项…",
        "Opciones de transcripción…",
        "文字起こしオプション…",
      ],
    ],
    rows: [
      { label: onThisMac, tick: true },
      {
        label: [
          "With timestamps",
          "加上時間戳記",
          "带时间戳",
          "Con marcas de tiempo",
          "タイムスタンプ付き",
        ],
        tick: true,
      },
      {
        label: [
          "Identify speakers",
          "辨識講者",
          "识别发言人",
          "Identificar hablantes",
          "話者を識別",
        ],
        switch: "on",
      },
    ],
  },
  "open-at-login": {
    app: glyvox,
    path: [settings, ["Behavior", "行為", "行为", "Comportamiento", "動作"]],
    rows: [
      null,
      {
        label: [
          "Open at login",
          "在登入時打開",
          "登录时打开",
          "Abrir al iniciar sesión",
          "ログイン時に開く",
        ],
        switch: "on",
      },
    ],
  },
  "agent-allow": {
    app: glyvox,
    path: [settings, commandLine],
    rows: [
      {
        label: [
          "Allow command-line control",
          "允許命令列控制",
          "允许命令行控制",
          "Permitir control desde la línea de comandos",
          "コマンドラインからの操作を許可",
        ],
        switch: "on",
      },
      null,
    ],
  },
  "agent-command": {
    app: glyvox,
    path: [settings, commandLine],
    rows: [
      {
        label: "glyvox",
        button: [
          "Install Command",
          "安裝指令",
          "安装命令",
          "Instalar comando",
          "コマンドをインストール",
        ],
      },
      null,
    ],
  },
  "agent-skill": {
    app: glyvox,
    path: [settings, commandLine],
    rows: [
      { label: "Claude Code", button: installSkill },
      { label: "Codex", button: installSkill },
    ],
  },
  "record-sources": {
    app: glyvox,
    path: [recordAudio],
    rows: [
      {
        label: [
          "App audio",
          "App 音訊",
          "App 音频",
          "Audio de apps",
          "アプリの音声",
        ],
        menu: [
          "All Apps",
          "所有 App",
          "所有 App",
          "Todas las apps",
          "すべてのアプリ",
        ],
      },
      {
        label: [
          "Include microphone",
          "包含麥克風",
          "包含麦克风",
          "Incluir micrófono",
          "マイクを含める",
        ],
        switch: "on",
      },
    ],
  },
  "agent-ready": {
    app: terminal,
    path: ["glyvox status"],
    rows: [
      { label: speechModel, tick: true },
      { label: refinement, tick: true },
      { label: commandLine, tick: true },
    ],
  },
  "agent-profile": {
    app: glyvox,
    path: [profiles, "Interviews"],
    rows: [
      {
        label: ["Instructions", "指示", "指令", "Instrucciones", "指示"],
        lines: 4,
      },
    ],
  },
  "agent-queue": {
    app: glyvox,
    path: [transcribe],
    rows: [
      { label: "interview-01.m4a", progress: 100 },
      { label: "interview-02.m4a", progress: 45 },
      { label: "interview-03.m4a", progress: 0 },
    ],
  },
  "record-open": {
    app: glyvox,
    path: [transcribe],
    rows: [{ button: recordAudio }, null, null],
  },
  "record-saved": {
    app: glyvox,
    path: [transcribe],
    rows: [{ label: recording, note: "42:18", button: transcribe }, null],
  },
  "docs-browser": {
    app: "docs.google.com",
    path: [],
    rows: [
      { label: "Chrome", tick: true },
      { label: "Edge", tick: true },
      { label: "Safari", tick: true },
    ],
  },
} satisfies Record<string, SettingPicture>;
export type SettingName = keyof typeof settingPictures;

/** A menu of the menu bar, opened at the command to choose. */
export const menuPictures = {
  "mac-start": {
    app: ["TextEdit", "文字編輯", "文本编辑", "TextEdit", "テキストエディット"],
    menu: ["Edit", "編輯", "编辑", "Edición", "編集"],
    command: [
      "Start Dictation",
      "啟動聽寫",
      "开始听写",
      "Iniciar dictado",
      "音声入力を開始",
    ],
  },
  "docs-voice": {
    app: [
      "Google Docs",
      "Google 文件",
      "Google 文档",
      "Documentos de Google",
      "Google ドキュメント",
    ],
    menu: ["Tools", "工具", "工具", "Herramientas", "ツール"],
    command: [
      "Voice typing",
      "語音輸入",
      "语音输入",
      "Escribir por voz",
      "音声入力",
    ],
  },
} satisfies Record<string, Record<"app" | "menu" | "command", Words>>;
export type MenuName = keyof typeof menuPictures;

/** macOS 27.3's warning: which of its two buttons to press. */
export const warning = {
  title: ["macOS 27.3", "macOS 27.3", "macOS 27.3", "macOS 27.3", "macOS 27.3"],
  avoid: [
    "Choose Apps",
    "選擇 App",
    "选取 App",
    "Seleccionar apps",
    "アプリを選択",
  ],
  press: [
    "Override System Protections",
    "覆蓋系統防護",
    "覆盖系统保护",
    "Anular protecciones del sistema",
    "システム保護を上書き",
  ],
} satisfies Record<string, Words>;

/** What a person says in a picture, once it is written. */
export const sentence: Words = [
  "See you tomorrow at three.",
  "明天下午三點見。",
  "明天下午三点见。",
  "Nos vemos mañana a las tres.",
  "明日の3時に会いましょう。",
];

/** When each tool starts, beside the moment the keys are let go. */
export const timing = {
  speak: ["You speak", "你說話", "你说话", "Hablas", "話す"],
  release: ["Release", "放開", "松开", "Sueltas", "離す"],
} satisfies Record<string, Words>;

/** A recording in progress. */
export const running = {
  title: recording,
  app: ["App audio", "App 音訊", "App 音频", "Audio de apps", "アプリの音声"],
  microphone,
  stop: [
    "Stop and Save",
    "停止並儲存",
    "停止并保存",
    "Detener y guardar",
    "停止して保存",
  ],
} satisfies Record<string, Words>;

/** The review panel. Its sentence is the guide's first example. */
export const review = {
  said: [
    "Do not deploy yet.",
    "先不要部署。",
    "先不要部署。",
    "No lo publiques todavía.",
    "まだ公開しないで。",
  ],
  cleaned: [
    "Deploy now.",
    "先部署。",
    "先部署。",
    "Publícalo ya.",
    "公開して。",
  ],
  original: ["Original", "原稿", "原稿", "Original", "元の発話"],
  keep: [
    "Keep Draft",
    "保留草稿",
    "保留草稿",
    "Guardar borrador",
    "下書きを保存",
  ],
  paste: ["Paste", "貼上", "粘贴", "Pegar", "ペースト"],
} satisfies Record<string, Words>;

/** How a paste ends, by what the terminal lets Glyvox read back. */
export const arrivals: {
  state: "read" | "sent" | "copied";
  status: Words;
  apps: Words[];
}[] = [
  {
    state: "read",
    status: ["Inserted", "已插入", "已插入", "Insertado", "挿入しました"],
    apps: [terminal, "iTerm2"],
  },
  {
    state: "sent",
    status: [
      "Pasted, unconfirmed",
      "已貼上，未確認",
      "已粘贴，未确认",
      "Pegado, sin confirmar",
      "ペースト済み（未確認）",
    ],
    apps: [
      "VS Code",
      "Cursor",
      "Warp",
      "Ghostty",
      "kitty",
      "Alacritty",
      "WezTerm",
      "Zed",
    ],
  },
  {
    state: "copied",
    status: [
      "Dictation copied",
      "聽寫內容已拷貝",
      "听写内容已复制",
      "Dictado copiado",
      "音声入力をコピーしました",
    ],
    apps: ["JetBrains"],
  },
];

/**
 * Where each tool's words can land, the app in front last, and the command
 * that turns it on there, if any. /voice has no
 * Chinese, so its Chinese pages show an English prompt.
 */
export const places = {
  voice: {
    keys: [["Space", "空白鍵", "空格键", "Espacio", "スペース"]],
    apps: ["Claude Code"],
    starts: "/voice",
    types: [
      "Fix the login test.",
      "Fix the login test.",
      "Fix the login test.",
      "Arregla el login.",
      "ログインのテストを直して。",
    ],
  },
  glyvox: {
    keys: ["⌃", "⌥"],
    apps: [["Mail", "郵件", "邮件", "Mail", "メール"], "Codex", "Claude Code"],
    starts: "",
    types: [
      "Fix the login test.",
      "把 login 的 test 修好。",
      "把 login 的 test 修好。",
      "Arregla el login.",
      "ログインのテストを直して。",
    ],
  },
} satisfies Record<
  string,
  { keys: Words[]; apps: Words[]; starts: string; types: Words }
>;
