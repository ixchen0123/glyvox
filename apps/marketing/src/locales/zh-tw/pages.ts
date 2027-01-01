import type { PageCopy } from "../types";

export const zhTw: PageCopy = {
  chrome: {
    breadcrumb: "導覽路徑",
    home: "首頁",
    guides: "指南",
    related: "相關指南",
    onThisPage: "本頁內容",
  },
  notFound: {
    title: "找不到頁面｜Glyvox",
    heading: "這個頁面不存在",
    action: "回到首頁",
  },
  hub: {
    title: "Mac 語音輸入設定與模型指南｜Glyvox",
    description:
      "Glyvox 實用指南：離線語音輸入、中英混合、Claude Code 與終端機、隱私與本機模型、會議逐字稿、錄音檔轉文字，以及語音輸入 App 比較。",
    heading: "聽寫指南",
    help: ["設定好了卻出問題？", "檢查權限、快速鍵與常見問題。"],
    get: "取得 Glyvox",
    changes: "查看更新紀錄",
  },
  support: {
    title: "Glyvox 支援：權限、快速鍵與模型",
    description:
      "解決 Glyvox 安裝、權限、聽寫、模型與更新的常見問題，或回報錯誤。",
    heading: "支援",
  },
  privacy: {
    title: "Glyvox 隱私：哪些資料留在 Mac",
    description:
      "瞭解 Glyvox 如何處理聽寫、意見回饋與網站匿名統計，哪些資料留在 Mac，以及 Cloudflare 可能統計哪些資訊。",
    heading: "隱私",
  },
  feedback: {
    title: "Glyvox 意見回饋：回報問題或提出建議",
    description:
      "不需要帳號，就能把問題或想法告訴 Glyvox 的開發者，只有開發者會看到。也可以到 GitHub 公開討論。",
    heading: "意見回饋",
    send: "告訴開發者",
    public: "公開討論",
    intro:
      "回報問題或提出想法。不需要帳號，你送出的內容只有 Glyvox 的開發者會看到。",
    kind: "這是關於什麼？",
    problem: "問題",
    idea: "想法",
    problemLabel: "發生了什麼事？",
    problemHint: "你做了什麼、預期會怎樣、實際發生什麼。",
    ideaLabel: "你希望 Glyvox 能做什麼？",
    ideaHint: "你想完成什麼，目前卡在哪裡。",
    optional: "（選填）",
    version: "Glyvox 版本",
    versionHint: "「設定」▸「更新」會顯示版本。",
    mac: "macOS 版本與 Mac 機型",
    macPlaceholder: "macOS 26.1、MacBook Air M3",
    email: "電子郵件",
    emailHint: "想收到回覆時再填。",
    images: "截圖",
    imagesHint:
      "最多 3 張圖片：PNG、JPEG、WebP 或 GIF。也可以直接貼上或拖曳到這裡。",
    addImages: "加入圖片",
    removeImage: (name) => `移除 ${name}`,
    imageCount: (count) => `已附加 ${count} 張圖片（最多 3 張）`,
    imagesFull: "最多只能附加 3 張圖片。",
    imageUnreadable:
      "表單無法讀取這個檔案。請使用 PNG、JPEG、WebP 或 GIF 圖片。",
    imageTooLarge: "這張圖片縮小後仍然太大，請換一張較小的圖片。",
    imagesInvalid:
      "有一張圖片無法使用。請使用 PNG、JPEG、WebP 或 GIF，最多 3 張。",
    note: [
      "請不要附上 API 金鑰，或任何你不想給別人看的聽寫內容，文字和截圖都一樣。",
      "意見回饋如何保存",
      "。",
    ],
    submit: "送出意見",
    sending: "傳送中…",
    sentTitle: "已送出，謝謝你的意見",
    sentBody: "如果你留了電子郵件，回覆會寄到那裡。",
    another: "再寫一則",
    failed: "無法送出。請一分鐘後再試，或到 GitHub 開一個 issue。",
    busy: "這個網路送出的訊息太多了，請一分鐘後再試。",
    invalid: "請檢查下方標示的欄位。",
    publicBody:
      "問題和想法也在 GitHub 上追蹤，任何人都能關注與留言。請先搜尋，也許已經有人回報過。Issue 是公開的。",
    searchIssues: "搜尋 Issue",
    newIssue: "建立 Issue",
  },
  changelog: {
    title: "Glyvox 更新紀錄：每一版的變更",
    description:
      "Glyvox 的版本歷史：從第一個原始碼版本，到各模式專屬的語音模型、本機智慧功能與全新的原生介面。",
    heading: "更新紀錄",
    nav: "各版本",
    versions: "版本",
    latest: "最新版本",
    source: "原始碼",
    releaseNotes: "版本說明",
    sourceCode: "原始碼",
    initialSource: "原始碼",
    sourceFor: (label, version) =>
      `${version}${/[0-9A-Za-z]$/.test(version) ? " " : ""}的${label}`,
    firstBuild: "第一個原始碼版本",
    thanks: "感謝",
    profile: (name) => `${name} 的 GitHub 個人頁面`,
    thanked: (words) => words,
    availability: [
      "0.29.0 起的安裝檔都以 Developer ID 簽署，並已通過 Apple 公證。請參閱",
      "安裝說明",
      "。",
    ],
  },
  guides: {
    "review-dictation-before-pasting": {
      title: "Mac 聽寫如何在貼上前確認 AI 潤稿？",
      description:
        "在 Glyvox 為模式開啟貼上前確認：數字或名字被改動等值得確認的地方才停下來，讓你選對字再貼上。",
      summary: "有疑點才停下來，選對字再貼上。",
    },
    "offline-dictation-on-mac": {
      title: "在 Mac 上設定離線語音輸入",
      description:
        "不連網也能在 Mac 上把語音轉成文字：Glyvox 的本機模型怎麼選、需要什麼 Mac、權限怎麼設，AI 潤稿也能留在本機。附英文、日文與韓文實測。",
      summary: "依語言選語音模型，潤稿也留在本機，完成第一次聽寫。",
    },
    "mixed-chinese-english-dictation": {
      title: "中英混合語音輸入：Mac 本機模型怎麼選",
      description:
        "一句話夾著英文術語，不用切換語言也能辨識。Glyvox 自行測量各本機語音模型的錯誤率、英文詞保留率、下載大小、記憶體與速度。",
      summary: "中英混說該用哪個本機模型，附 Glyvox 的實測取捨。",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Claude Code 中文語音輸入，Codex 與終端機也能用",
      description:
        "Claude Code 內建的 /voice 沒有列出中文。說明如何在 Mac 上用 Glyvox 以中文語音輸入 Claude Code、Codex 與終端機，並在貼上前確認。",
      summary: "比較內建 /voice 與 Glyvox，貼上前確認改動，依 App 切換模式。",
    },
    "let-ai-agents-use-glyvox": {
      title: "用 Claude Code 或 Codex 把錄音檔轉成文字",
      description:
        "請 Claude Code 或 Codex 用 Glyvox 把整個資料夾的錄音檔轉成文字並匯出字幕。說明怎麼開啟、agent 看得到什麼，以及使用限制。",
      summary: "一句話就能建立模式、轉錄整個資料夾並拿到字幕。",
    },
    "local-vs-cloud-dictation": {
      title: "語音輸入的隱私與資安：本機或雲端怎麼選",
      description:
        "語音輸入時，聲音和文字會送到哪裡？逐一說明 Glyvox 本機與雲端的每種組合送出什麼、送給誰，以及怎麼讓兩者都留在 Mac 上。",
      summary: "每種模型組合下，音訊與文字分別送到哪裡。",
    },
    "free-source-or-official-app": {
      title: "下載 Glyvox 還是自行編譯？",
      metaTitle: "免費開源的 Mac 語音輸入：下載 Glyvox 或自行編譯",
      description:
        "Glyvox 免費且開放原始碼。比較已簽署、會檢查更新的下載版，以及用 Xcode 自行編譯、可以修改程式碼或參與開發的版本。",
      summary: "兩種都免費。比較安裝、第一次打開、更新與能修改的範圍。",
    },
    "private-meeting-transcription": {
      title: "Mac 會議錄音轉逐字稿，在本機處理",
      description:
        "在 Mac 上錄下會議的 App 音訊與麥克風，或匯入錄音檔、影片，在本機轉成逐字稿，可選擇標出講者。另說明所需權限、限制與匯出格式。",
      summary: "錄下會議或匯入檔案，標出講者，再匯出字幕。",
    },
    "mac-dictation-not-working": {
      title: "Mac 聽寫沒反應、無法使用怎麼辦？",
      description:
        "Mac 內建的聽寫（語音輸入）按了沒反應，或打不出字？依序檢查設定、快捷鍵、語音控制與麥克風，再看終端機、Google 文件和 Chrome 怎麼處理。",
      summary: "依序檢查 Mac 的設定，再看終端機、Google 文件與 Chrome。",
    },
    "compare-mac-dictation-apps": {
      title: "十款 Mac 語音輸入 App 比較",
      metaTitle: "Mac 語音輸入 App 比較：Typeless、Wispr Flow、Glyvox 等",
      description:
        "比較 Mac 內建聽寫、Typeless、Wispr Flow、Superwhisper、VoiceInk、MacWhisper、Glyvox 等十款工具的費用、本機處理、檔案轉錄與支援裝置。",
      summary: "比較十款工具的費用、本機處理、檔案轉錄與支援裝置。",
    },
  },
};
