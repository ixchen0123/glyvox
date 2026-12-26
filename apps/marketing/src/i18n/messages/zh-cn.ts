import type { Messages } from "./types";

// Simplified Chinese (Mainland interface terms: 设置, 快捷键, 润色, 模式).
// App labels follow the app's zh-Hans catalog (src/data/app.ts).
export const zhCn: Messages = {
  gap: "",
  layout: { skip: "跳到主要内容", rss: "Glyvox 版本更新" },
  header: {
    guides: "指南",
    support: "支持",
    changelog: "更新日志",
    home: "Glyvox 首页",
    nav: "主导航",
    github: "Glyvox 的 GitHub",
    source: "GitHub 源代码",
    get: "获取 Glyvox",
    menu: "菜单",
    language: "语言",
    appearance: "切换浅色与深色",
  },
  footer: {
    nav: "页脚",
    build: "自行编译说明",
    guides: "指南",
    support: "支持",
    feedback: "意见反馈",
    changelog: "更新日志",
    rss: "RSS",
    privacy: "隐私",
    license: "许可协议",
  },
  home: {
    featureList: [
      "在光标处插入听写文本",
      "让脚本和 AI 智能体用命令行操作",
      "按 App 选择听写模式",
      "识别和润色可分别使用本地或云端模型",
      "搜索听写记录和自定义词汇",
      "将音视频文件转成文字，可标注发言人",
      "可选的粘贴前确认：发现疑点才弹出",
    ],
    title: "Glyvox｜你和 AI 智能体都能用的 Mac 听写工具",
    description:
      "按住一个键，在任何 App 里说话，整理好的文字直接出现在光标处。Claude Code、Codex 也能用它转录录音、调整设置。可在 Mac 上运行或使用你选择的服务，免费开源。",
    headline: {
      written:
        '你用它<br class="phone">听写，<br>AI 智能体<br><span class="keep">也能用。</span>',
      spoken: "你用它{，呃，}听写，|AI 智能体{啊，其实}|{也，}也能用。",
      phone: "你用它{，呃，}|听写，{然后}|AI 智能体{啊}|{也，}也能用。",
    },
    lede: [
      "按住一个键，在任何 App 里说话，整理好的文字就会出现在光标处。可以在 Mac 上运行，也可以用你选择的服务。免费开源。",
      "{就}按住一个键，在任何{，呃，任何} App 里说话，{然后}整理好的文字就会出现在光标处。可以在 Mac 上运行，{或者}也可以用你选择的服务。{对了，}免费开源。",
    ],
    hold: {
      idle: "按住，看原话",
      again: "换你按住",
      held: "松开",
      name: "按住就会显示这个页面原本说的样子。只有画面会变，朗读的文字不变。",
    },
    get: "免费下载 Mac 版",
    copyLink: "复制 Mac 下载页链接",
    shareLink: "把链接传到 Mac",
    linkReason: "要装在 Mac 上",
    copied: "链接已复制，请在 Mac 上打开",
    source: "在 GitHub 查看源码",
    requirements: "macOS 15 及以上、Apple 芯片 · 已通过 Apple 公证",
    next: "下载完成后，打开 Glyvox.dmg，把 Glyvox 拖进“应用程序”。",
    ways: {
      title: ["一句话，<wbr>三种写法", "{就}一句话{啊}，{呃，}三种写法"],
      lead: [
        "每个 App 都能设置自己的写法，也就是“模式”。",
        "{然后}每个 App{ 啊，}都能设置自己的{那个}写法，也就是“模式”。",
      ],
      spoken:
        "{呃，}嗨 Maya，我明天早上把 draft 发给你。{然后那个，}check-in 可以改到两点吗？",
      once: "只说了一次：“呃，嗨 Maya，我明天早上把 draft 发给你。然后那个，check-in 可以改到两点吗？”",
      apps: [
        [
          "邮件",
          "clean",
          '嗨 Maya，我明天早上把 draft 发给你。check-in 可以<span class="keep">改到两点吗？</span>',
        ],
        [
          "信息",
          "concise",
          'Maya，draft 明早发你。check-in 能<span class="keep">改到两点吗？</span>',
        ],
        [
          "备忘录",
          "summary",
          '<span class="item">• 明天早上把 draft 发给 Maya</span><span class="item">• 问 Maya 能不能把 check-in 改到两点</span>',
        ],
      ],
      note: "示例是预先写好的。开启“润色”后，AI 才会整理文字、去掉口头语。",
      review: "粘贴前先确认改了什么",
    },
    words: {
      title: [
        "中英混着说，<wbr>名字也写对",
        "中英{，呃，}混着说，名字{啊，}也写对",
      ],
      lead: [
        "人名和术语加进“词汇”，Glyvox 就知道你要怎么写。",
        "人名和{那个，}术语加进“词汇”，{呃，}Glyvox 就知道你{，你}要怎么写。",
      ],
      lines: [
        [
          "zh-Hans",
          "明天 demo 前先把 API key 换掉，再 push 到 main。",
          "{呃，}明天 demo 前先把{那个} API key 换掉，{然后}再 push 到 main。",
        ],
        [
          "zh-Hant",
          '這個 PR 先不要 merge，等<span class="keep">測試跑完再說。</span>',
          "{嗯，}這個 PR 先不要{，不要} merge，等{那個}測試跑完再說。",
        ],
        [
          "ja",
          'demo の前に API key を<span class="keep">差し替えて</span>ください。',
          "{えっと、}demo の前に{、あの、}API key を差し替えてください。",
        ],
      ],
      heard: "听成",
      names: [
        ["cooper tino", "Cupertino"],
        ["克劳 code", "Claude Code"],
        ["post grass", "Postgres"],
      ],
    },
    where: {
      title: [
        "每一步<wbr>在哪里运行，<wbr>由你决定",
        "每一步{啊，}在哪里运行，{就是，}由你决定",
      ],
      speech: "语音识别",
      refinement: "润色",
      mac: "这台 Mac",
      plan: "订阅套餐",
      cloud: "云端",
      speechMac: "音频不会离开你的 Mac。",
      speechCloud: "音频会发送到服务商，使用你自己的 API 密钥。",
      refinementMac:
        '本地模型整理<span class="keep">转录文本，</span><span class="keep">文字留在这里。</span>',
      refinementPlan: "转录文本会发送到 Claude 或 ChatGPT，使用你自己的套餐。",
      refinementCloud: "转录文本会发送到你选的服务商。",
    },
    agent: {
      title: ["AI 智能体<wbr>也能用", "{然后 }AI 智能体{啊，其实}也能用"],
      lead: [
        '<span class="keep">跟 Claude Code 或 Codex 说一声。</span><span class="keep">你允许后，它就能操作 Glyvox。</span>',
        "{就}跟 Claude Code 或{，或} Codex 说一声。你允许后，它就能{，呃，}操作 Glyvox。",
      ],
      ask: [
        '把访谈文件夹<span class="keep">转成文字和字幕。</span>',
        "{哎，}把{那个}访谈文件夹{，呃，}转成文字和字幕。",
      ],
      files: [
        ["我每天都先打开日历。", "{就是，}我每天{啊，}都先打开日历。"],
        ["上线改到星期四。", "{那个}上线改到{星期三，呃，不对，}星期四。"],
        ["第二版更好读。", "{就是}第二版{，嗯，}更好读。"],
        ["demo 结束后再问我一次。", "{哎，}demo 结束后{，呃，}再问我一次。"],
      ],
      note: "示例文件均为虚构。此功能默认关闭。",
      guides: ["让 AI 智能体操作 Glyvox", "对 Claude\u00a0Code、Codex 口述"],
    },
    record: {
      title: [
        "任何录音，<wbr>都能变成<wbr>转录稿",
        "任何录音{啊，呃，}都能变成{那个}转录稿",
      ],
      lead: [
        "在 Glyvox 里录音，或导入音频和视频。",
        "{就}在 Glyvox 里录音，或{，或者}导入音频和视频。",
      ],
      name: "播客访谈",
      meta: "10 月 21 日 · 42:18",
      speakers: ["主持人", "嘉宾"],
      turns: [
        '所以你为什么<span class="keep">每段对话都要录？</span>',
        '别人跟我<span class="keep">说过的事，</span><span class="keep">我总是忘。</span>',
        "那现在呢？",
        '现在直接搜索，<span class="keep">就像找邮件一样。</span>',
      ],
    },
    download: {
      title: ["获取 Glyvox", "{呃，}获取{，获取} Glyvox"],
      app: "下载 App",
      note: "Glyvox 是免费开源的听写 App，适用于搭载 Apple 芯片、macOS 15 及以上的 Mac。打开 DMG，把 Glyvox 拖进“应用程序”，再打开 App 跟随引导练习听写。",
      notarized:
        "已通过 Apple 公证：经过恶意软件检查，并以 Developer ID 签名。",
      help: "如何安装",
      action: "下载 Mac 版",
      setup: "首次设置会遇到",
      facts: {
        model: [
          "一个语音模型",
          '设置时会下载，约 528 MB，不同语言可能不同。之后<span class="keep">不用联网也能听写。</span>',
        ],
        permissions: [
          "两项权限",
          "“麦克风”用来听你说话，“辅助功能”用来检测快捷键，并把文字粘贴到光标处。后者从 macOS 27.3 起叫“系统与 App 保护覆盖”，macOS 会显示严重警告，并要求输入 Mac 的登录密码。",
        ],
        refinement: [
          "整理文字（可选）",
          "“润色”会去掉口头语。默认关闭，可以在最后一步或以后开启。在 macOS 26 及以上、支持 Apple Intelligence 的 Mac 上可以免费使用；其他情况需要你自己的 AI 服务、已安装的 Claude Code 或 Codex，或本地模型。",
        ],
      },
      permissionsHelp: "如何开启权限",
      window: "Glyvox 的“设置”窗口：边栏旁是麦克风和外观的卡片。",
      build: "自己编译",
      buildNote:
        "同一个 App，从 GPL-3.0 源代码编译，可以阅读、修改或参与贡献。需要 Xcode，自己编译的版本不会自动更新。",
      buildAction: "自行编译说明",
    },
    faqTitle: "常见问题",
    faq: {
      agents: [
        "Claude Code 或 Codex 可以操作 Glyvox 吗？",
        [
          "可以，需要 0.33.0 或更高版本。在“设置 → 命令行与 AI 智能体”中允许命令行控制，再安装命令和技能。之后 AI 智能体就能创建模式、转录整个文件夹，并导出文本或字幕。此功能默认关闭，智能体读到的文字可能会发送到它背后的 AI 服务。详见",
          { link: "aiAgentsGuide", text: "如何让 AI 智能体使用 Glyvox" },
          "。",
        ],
      ],
      review: [
        "粘贴前可以先看 AI 改了哪些字吗？",
        [
          "可以。在“模式”中为需要的模式开启“粘贴前确认”。这些模式在光标处粘贴前，如果 Glyvox 发现值得再看一眼的地方，就会停下来，直接在句子里标出：润色改动的数字、单位、否定词、名字和代码词，或语音模型没把握的字（模型提供把握程度时）。中文和日文也会检查。每个标记都有润色和原稿两个选项，点一下选定，再按 Return 粘贴。没有疑点就直接粘贴，不打扰你。确认后的文字不会自动发送。语音模型很有把握地听错、润色也没改到的字，不会被标出。",
        ],
      ],
      offline: [
        "可以离线使用吗？",
        [
          "可以。先下载本地语音模型，关闭润色就能离线听写。需要整理文字时，也可以选择本地润色模型。如果用在线服务、Claude Code 或 Codex 润色，没有网络时会直接粘贴未润色的文字。看看",
          { link: "offlineGuide", text: "哪个模型适合你的语言" },
          "。",
        ],
      ],
      data: [
        "哪些数据会离开我的 Mac？",
        [
          "本地识别和润色都在 Mac 上完成。云端识别会把音频发给服务商，云端润色会发送文字、词汇、模式指令和你启用的上下文信息。粘贴文字的 App 也可能自行同步。详见",
          { link: "localGuide", text: "本地或云端听写" },
          "。",
        ],
      ],
      apple: [
        "和 Apple 听写有什么不同？",
        [
          "可以自选语音模型，用可编辑的模式整理你说的话，记住人名和专有名词，还有可搜索的历史记录。请看附日期的",
          { link: "comparison", text: "对比" },
          "，其中也写明其他 App 做得更好的地方。",
        ],
      ],
    },
  },
  guideLinks: {
    labels: {
      "review-dictation-before-pasting": "粘贴前确认",
      "offline-dictation-on-mac": "离线听写",
      "mixed-chinese-english-dictation": "中英混着说",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code、Codex",
      "let-ai-agents-use-glyvox": "让 AI 操作",
      "local-vs-cloud-dictation": "本地还是云端",
      "free-source-or-official-app": "下载或自己编译",
      "private-meeting-transcription": "在本地转录会议",
      "mac-dictation-not-working": "自带听写没反应",
      "compare-mac-dictation-apps": "对比 Glyvox",
    },
  },
};
