import type { Messages } from "./types";

// Traditional Chinese (Taiwan). App labels quoted here follow the app's
// zh-Hant catalog (src/data/app.ts).
export const zhTw: Messages = {
  gap: "",
  layout: { skip: "跳到主要內容", rss: "Glyvox 版本更新" },
  header: {
    guides: "指南",
    support: "支援",
    changelog: "更新紀錄",
    home: "Glyvox 首頁",
    nav: "主要導覽",
    github: "Glyvox 的 GitHub",
    source: "GitHub 原始碼",
    get: "取得 Glyvox",
    menu: "選單",
    language: "語言",
    appearance: "切換淺色與深色",
  },
  footer: {
    nav: "頁尾",
    build: "自行編譯說明",
    guides: "指南",
    support: "支援",
    feedback: "意見回饋",
    changelog: "更新紀錄",
    rss: "RSS",
    privacy: "隱私",
    license: "授權條款",
  },
  home: {
    featureList: [
      "在游標處插入聽寫文字",
      "讓腳本與 AI agent 用命令列操作",
      "依 App 套用聽寫模式",
      "辨識與潤稿可各自選用本機或雲端模型",
      "搜尋聽寫記錄與自訂詞彙",
      "將影音檔轉成逐字稿，可標示講者",
      "選用的貼上前確認：有疑點才跳出來",
    ],
    title: "Glyvox｜你和 AI agent 都能用的 Mac 聽寫工具",
    description:
      "按住一個鍵，在任何 App 裡說話，整理好的文字直接出現在游標處。Claude Code、Codex 也能用它轉錄錄音、調整設定。可在 Mac 上執行或用你選的服務，免費開源。",
    headline: {
      written:
        '你用它<br class="phone">聽寫，<br>AI agent <br><span class="keep">也能用。</span>',
      spoken: "你用它{，呃，}聽寫，|AI agent{ 喔，其實}|{也，}也能用{啦}。",
      phone: "你用它{，呃，}|聽寫，{然後}|AI agent{ 喔}|{也，}也能用。",
    },
    lede: [
      "按住一個鍵，在任何 App 裡說話，整理好的文字就出現在游標處。可以在 Mac 上執行，也能用你選的服務。免費開源。",
      "{就}按住一個鍵，在任何{，呃，任何} App 裡說話，{然後}整理好的文字就出現在游標處。可以在 Mac 上執行，{不然}也能用你選的服務。{對了，}免費開源。",
    ],
    hold: {
      idle: "按住，看原話",
      again: "換你按住",
      held: "放開",
      name: "按住就會顯示這個頁面原本說的樣子。只有畫面會變，朗讀的文字不變。",
    },
    get: "免費下載 Mac 版",
    copyLink: "複製 Mac 下載頁連結",
    copied: "已複製，在 Mac 上開啟",
    source: "在 GitHub 查看原始碼",
    requirements: "Apple 晶片、macOS 15 以上 · 已通過 Apple 公證",
    ways: {
      title: ["一句話，<wbr>三種寫法", "{就}一句話{喔}，{呃，}三種寫法"],
      lead: [
        "每個 App 都能用自己的模式。",
        "{然後}每個 App{ 喔，}都能用自己的{那個}模式。",
      ],
      spoken:
        "{呃，}嗨 Maya，我明天早上會把 draft 寄給你。{然後那個，}check-in 可以改到兩點嗎？",
      once: "只說了一次：「呃，嗨 Maya，我明天早上會把 draft 寄給你。然後那個，check-in 可以改到兩點嗎？」",
      apps: [
        [
          "郵件",
          "clean",
          '嗨 Maya，我明天早上會把 draft 寄給你。check-in 可以<span class="keep">改到兩點嗎？</span>',
        ],
        [
          "訊息",
          "concise",
          'Maya，draft 明早寄給你。check-in 能<span class="keep">改到兩點嗎？</span>',
        ],
        [
          "備忘錄",
          "summary",
          '<span class="item">• 明天早上把 draft 寄給 Maya</span><span class="item">• 問 Maya 能不能把 check-in 改到兩點</span>',
        ],
      ],
      note: "示範例句是預先寫好的。開啟潤稿後，才會拿掉贅字。",
      review: "貼上前先確認改了什麼",
    },
    words: {
      title: [
        "中英混著說，<wbr>名字也寫對",
        "中英{，呃，}混著說，名字{喔，}也寫對",
      ],
      lead: [
        "人名和術語加進「詞彙」，Glyvox 就知道你要怎麼寫。",
        "人名和{那個，}術語加進「詞彙」，{呃，}Glyvox 就知道你{，你}要怎麼寫。",
      ],
      lines: [
        [
          "zh-Hant",
          "明天 demo 前先把 API key 換掉，再 push 到 main。",
          "{呃，}明天 demo 前先把{那個} API key 換掉，{然後}再 push 到 main。",
        ],
        [
          "zh-Hans",
          '这个 PR 先不要 merge，等<span class="keep">测试跑完再说。</span>',
          "{嗯，}这个 PR 先不要{，不要} merge，等{那个}测试跑完再说。",
        ],
        [
          "ja",
          "demo の前に API key を差し替えてください。",
          "{えっと、}demo の前に{、あの、}API key を差し替えてください。",
        ],
      ],
      heard: "聽成",
      names: [
        ["cooper tino", "Cupertino"],
        ["克勞 code", "Claude Code"],
        ["post grass", "Postgres"],
      ],
    },
    where: {
      title: [
        "每個步驟<wbr>在哪裡執行，<wbr>由你決定",
        "每個步驟{喔，}在哪裡執行，{就，}由你決定",
      ],
      speech: "語音辨識",
      refinement: "潤稿",
      mac: "這台 Mac",
      plan: "訂閱方案",
      cloud: "雲端",
      speechMac: "音訊不離開這台 Mac。",
      speechCloud: "音訊送到供應商，使用你自己的 API 金鑰。",
      refinementMac:
        '由本機模型潤稿，<span class="keep">文字不離開 Mac。</span>',
      refinementPlan: "沿用你已付費的 Claude 或 ChatGPT 訂閱。",
      refinementCloud: "逐字稿送到你選的供應商。",
    },
    agent: {
      title: ["AI agent <wbr>也能用", "{然後 }AI agent{ 喔，其實}也能用"],
      lead: [
        '告訴 Claude Code 或 Codex 你要什麼。你允許後，<span class="keep">它就能操作 Glyvox。</span>',
        "{就}告訴 Claude Code 或{，或} Codex 你要什麼。你允許後，它就能{，呃，}操作 Glyvox。",
      ],
      ask: [
        '把訪談資料夾<span class="keep">轉成文字和字幕。</span>',
        "{欸，}把{那個}訪談資料夾{，呃，}轉成文字和字幕。",
      ],
      files: [
        [
          "別人跟我說過的事，我老是忘記。",
          "{就，}別人跟我說過的事{喔，}我老是忘記。",
        ],
        ["上線改到星期四。", "{那個}上線改到{星期三，呃，不對，}星期四。"],
        ["第二版比較好讀。", "{就是}第二版{，嗯，}比較好讀{啦}。"],
        ["demo 結束再問我一次。", "{欸，}demo 結束{，呃，}再問我一次。"],
      ],
      note: "示範用的虛構檔案。需要 Glyvox 0.33.0 以上，這項功能預設關閉。",
      guides: ["讓 AI agent 操作 Glyvox", "對 Claude\u00a0Code、Codex 口述"],
    },
    record: {
      title: [
        "任何錄音，<wbr>都能變成<wbr>逐字稿",
        "任何錄音{喔，呃，}都能變成{那個}逐字稿",
      ],
      lead: [
        "在 Glyvox 裡錄音，或匯入音訊與影片。",
        "{就}在 Glyvox 裡錄音，或{，或是}匯入音訊與影片。",
      ],
      name: "Podcast 訪談",
      meta: "10 月 21 日 · 42:18",
      speakers: ["主持人", "來賓"],
      turns: [
        '所以你為什麼每段對話<span class="keep">都要錄？</span>',
        '別人跟我說過的事，<span class="keep">我老是忘記。</span>',
        "那現在呢？",
        '現在直接搜尋，就像<span class="keep">找 email 一樣。</span>',
      ],
    },
    download: {
      title: ["取得 Glyvox", "{呃，}取得{，取得} Glyvox"],
      app: "下載 App",
      note: "免費使用，適用於搭載 Apple 晶片、macOS 15 以上的 Mac。打開 DMG，把 Glyvox 拖進「應用程式」，再開啟 App 跟著引導練習聽寫。",
      notarized:
        "已通過 Apple 公證：經過惡意軟體檢查，並以 Developer ID 簽署。",
      help: "如何安裝",
      action: "下載 Mac 版",
      setup: "第一次設定會遇到",
      facts: [
        [
          "一個語音模型",
          '設定時會下載，約 528 MB，依語言可能不同。之後<span class="keep">不用網路也能聽寫。</span>',
        ],
        [
          "兩項權限",
          "「麥克風」用來聽你說話，「輔助使用」用來把字貼到游標處。",
        ],
        ["一次等待", "第一次要等模型下載和載入。"],
      ],
      window: "Glyvox 的「設定」視窗：側邊欄旁是麥克風與外觀的卡片。",
      build: "自行編譯",
      buildNote:
        "同一個 App，從 GPL-3.0 原始碼編譯，可以閱讀、修改或參與開發。需要 Xcode，自行編譯的版本不會自動更新。",
      buildAction: "編譯說明",
    },
    faqTitle: "常見問題",
    faq: {
      agents: [
        "Claude Code 或 Codex 可以操作 Glyvox 嗎？",
        [
          "可以，需要 0.33.0 以上版本。到「設定 → 命令列與 AI 代理程式」允許命令列控制，再安裝指令與技能。之後 AI agent 就能建立模式、轉錄整個資料夾，並匯出文字或字幕。這項功能預設關閉，agent 讀到的文字可能會送到它背後的 AI 服務。詳見",
          { link: "aiAgentsGuide", text: "如何讓 AI agent 使用 Glyvox" },
          "。",
        ],
      ],
      profiles: [
        "不同 App 可以自動套用不同的聽寫模式嗎？",
        [
          "可以。在「模式」開啟依 App 選擇模式，讓 Mail 自動整理語句，終端機則保留原話。參考",
          { link: "agentGuide", text: "如何口述指令給程式助理" },
          "。",
        ],
      ],
      review: [
        "貼上前可以先看 AI 改了哪些字嗎？",
        [
          "可以。到「模式」為需要的模式開啟「貼上前確認」。這些模式在游標處貼上前，如果 Glyvox 找到值得再看一眼的地方，就會停下來，直接在句子裡標出：潤稿改動的數字、否定詞、名字與程式碼詞，或語音模型沒把握的字（模型有提供把握程度時）。中文和日文也會檢查。每個標示都有潤稿與原稿兩個選項，點一下選定，再按 Return 貼上。沒有疑點就直接貼上，不打擾你。確認過的文字不會自動送出。語音模型很有把握地聽錯、潤稿又沒改到的字，不會被標出來。",
        ],
      ],
      free: [
        "Glyvox 免費嗎？",
        [
          "是的。Glyvox 免費開源（GPL-3.0-only），沒有付費版，也不需要 Glyvox 帳號。本機聽寫不收費，選用雲端服務時，供應商可能另外計費。詳見",
          { link: "downloadGuide", text: "下載版和自行編譯的差別" },
          "。",
        ],
      ],
      macs: [
        "哪些 Mac 可以用？",
        [
          "搭載 Apple 晶片、macOS 15 以上的 Mac。本機語音模型下載一次就能在 Mac 上執行，下載前會先顯示每個模型的大小。",
        ],
      ],
      offline: [
        "可以離線使用嗎？",
        [
          "可以。先下載本機語音模型，關閉潤稿就能離線聽寫。想整理文字，也可以選用本機潤稿模型。看看",
          { link: "offlineGuide", text: "哪個模型適合你的語言" },
          "。",
        ],
      ],
      data: [
        "哪些資料會離開我的 Mac？",
        [
          "用本機模型辨識和潤稿，處理都在 Mac 上完成。雲端辨識會把音訊傳給供應商，雲端潤稿會傳送文字與你開啟的情境資訊。貼上文字的 App 也可能自行同步。詳見",
          { link: "localGuide", text: "本機或雲端聽寫" },
          "。",
        ],
      ],
      apple: [
        "和 Apple 聽寫有什麼不同？",
        [
          "可以自選語音模型，用可編輯的模式整理你說的話，記住人名和專有名詞，還有可搜尋的歷史紀錄。請看附日期的",
          { link: "comparison", text: "比較" },
          "，也寫了其他 App 比較好的地方。",
        ],
      ],
    },
  },
  guideLinks: {
    labels: {
      "review-dictation-before-pasting": "貼上前確認",
      "offline-dictation-on-mac": "離線聽寫",
      "mixed-chinese-english-dictation": "中英混著講",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code、Codex",
      "let-ai-agents-use-glyvox": "讓 AI 操作",
      "local-vs-cloud-dictation": "本機或雲端",
      "free-source-or-official-app": "下載或自行編譯",
      "private-meeting-transcription": "會議轉成逐字稿",
      "compare-mac-dictation-apps": "聽寫比較",
    },
  },
};
