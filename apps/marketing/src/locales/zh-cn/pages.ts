import type { PageCopy } from "../types";

export const zhCn: PageCopy = {
  chrome: {
    breadcrumb: "面包屑导航",
    home: "首页",
    guides: "指南",
    related: "相关指南",
    onThisPage: "本页内容",
  },
  notFound: {
    title: "找不到页面 | Glyvox",
    heading: "这个页面不存在",
    action: "返回首页",
  },
  hub: {
    title: "Mac 听写设置与模型指南 | Glyvox",
    description:
      "Glyvox 实用指南：离线听写、中英混说、Claude Code 和终端、本机或云端模型、会议转录、App 对比，以及下载还是自己编译怎么选。",
    heading: "听写指南",
    help: ["已经设置好却出了问题？", "检查权限、快捷键和常见问题。"],
    get: "获取 Glyvox",
    changes: "查看更新内容",
  },
  support: {
    title: "Glyvox 支持：权限、快捷键与模型",
    description:
      "解决 Glyvox 在安装、权限、听写、模型和更新方面的常见问题，或者报告错误。",
    heading: "支持",
  },
  privacy: {
    title: "Glyvox 隐私：哪些数据留在 Mac",
    description:
      "了解 Glyvox 如何处理听写、意见反馈和网站匿名统计，哪些数据留在 Mac 上，以及 Cloudflare 可能统计哪些信息。",
    heading: "隐私",
  },
  feedback: {
    title: "Glyvox 意见反馈：报告问题或提出建议",
    description:
      "无需账号，就能把问题或想法告诉 Glyvox 的开发者，只有开发者会看到。也可以在 GitHub 上公开讨论。",
    heading: "意见反馈",
    send: "告诉开发者",
    public: "公开讨论",
    intro:
      "报告问题或提出想法。无需账号，你发送的内容只有 Glyvox 的开发者会看到。",
    kind: "这是关于什么的？",
    problem: "问题",
    idea: "想法",
    problemLabel: "发生了什么？",
    problemHint: "你做了什么、预期结果和实际结果。",
    ideaLabel: "你希望 Glyvox 能做什么？",
    ideaHint: "你想完成什么，目前卡在哪里。",
    optional: "（选填）",
    version: "Glyvox 版本",
    versionHint: "「设置」▸「更新」中会显示版本。",
    mac: "macOS 版本和 Mac 机型",
    macPlaceholder: "macOS 26.1，MacBook Air M3",
    email: "电子邮件",
    emailHint: "想收到回复时再填。",
    images: "截图",
    imagesHint:
      "最多 3 张图片：PNG、JPEG、WebP 或 GIF。也可以直接粘贴或拖到这里。",
    addImages: "添加图片",
    removeImage: (name) => `移除 ${name}`,
    imageCount: (count) => `已附加 ${count} 张图片（最多 3 张）`,
    imagesFull: "最多只能附加 3 张图片。",
    imageUnreadable:
      "表单无法读取这个文件。请使用 PNG、JPEG、WebP 或 GIF 图片。",
    imageTooLarge: "这张图片缩小后仍然太大，请换一张较小的图片。",
    imagesInvalid:
      "有一张图片无法使用。请使用 PNG、JPEG、WebP 或 GIF，最多 3 张。",
    note: [
      "请不要附上 API 密钥，或任何你不想给别人看的听写内容，文字和截图都一样。",
      "意见反馈如何保存",
      "。",
    ],
    submit: "发送反馈",
    sending: "正在发送…",
    sentTitle: "已发送，谢谢你的反馈",
    sentBody: "如果你留了电子邮件，回复会发到那里。",
    another: "再写一条",
    failed: "发送失败。请一分钟后再试，或在 GitHub 提交 issue。",
    busy: "这个网络发送的消息太多了，请一分钟后再试。",
    invalid: "请检查下方标出的字段。",
    publicBody:
      "问题和想法也在 GitHub 上跟踪，任何人都可以关注和评论。请先搜索，也许已经有人报告过。Issue 是公开的。",
    searchIssues: "搜索 Issue",
    newIssue: "提交 Issue",
  },
  changelog: {
    title: "Glyvox 更新日志：每个版本的变化",
    description:
      "Glyvox 的版本历史：从第一个源代码版本，到按模式选择语音模型、本机智能和全新的原生界面。",
    heading: "更新日志",
    nav: "发布版本",
    versions: "版本",
    latest: "最新版本",
    source: "源代码",
    releaseNotes: "发布说明",
    sourceCode: "源代码",
    initialSource: "初始源代码",
    sourceFor: (label, version) => `${version} 的${label}`,
    firstBuild: "第一个源代码版本",
    thanks: "致谢",
    profile: (name) => `${name} 的 GitHub 主页`,
    thanked: (words) => words,
    availability: [
      "0.29.0 起的安装包都以 Developer ID 签名，并已通过 Apple 公证。请参阅",
      "安装说明",
      "。",
    ],
  },
  guides: {
    "review-dictation-before-pasting": {
      title: "Mac 听写如何在粘贴前核对 AI 润色？",
      description:
        "在 Glyvox 中为模式开启粘贴前确认：数字、否定词、名字或代码词被改动时才停下来，让你选对字再粘贴。",
      summary: "发现疑点才停下来，选对字再粘贴。",
    },
    "offline-dictation-on-mac": {
      title: "在 Mac 上设置离线听写",
      description:
        "为 Glyvox 设置本机语音识别和可选的本机 AI 润色。了解 Mac 的要求、该选哪个模型、Glyvox 自己对英语、日语和韩语的测量，以及权限和模式。",
      summary: "为你的语言选一个语音模型，让润色也留在本机，完成第一次听写。",
    },
    "mixed-chinese-english-dictation": {
      title: "在 Mac 上中英混着说：本机模型怎么选",
      description:
        "一句话里夹着英文术语，该选哪个本机语音模型？Glyvox 自行测量了各模型的错误率、英文词保留率、下载大小、内存和速度。",
      summary: "中英混说该用哪个本机模型，附 Glyvox 的实测取舍。",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "用语音给 Claude Code、Codex 和终端输入提示词",
      description:
        "在 Mac 上用语音输入 Claude Code 和 Codex 提示词。对比内置 /voice 与 Glyvox，按 App 设置模式，粘贴前确认改动。",
      summary: "对比内置 /voice 与 Glyvox，粘贴前确认改动，按 App 切换模式。",
    },
    "let-ai-agents-use-glyvox": {
      title: "让 AI 智能体使用 Glyvox",
      metaTitle: "让 AI 智能体用命令行操作 Glyvox 转录录音",
      description:
        "让 Claude Code 或 Codex 创建 Glyvox 模式、转录整个文件夹并导出字幕。说明怎么打开、智能体能看到什么，以及使用限制。",
      summary: "一句话就能创建模式、转录整个文件夹并拿到字幕。",
    },
    "local-vs-cloud-dictation": {
      title: "听写用本机还是云端",
      description:
        "比较 Glyvox 的本机与云端语音识别和润色选项。选择设置之前，先看清音频、转录文本和已开启的 App 上下文会去哪里。",
      summary: "看清每种模型组合下，你的音频和文字会去哪里。",
    },
    "free-source-or-official-app": {
      title: "下载 Glyvox 还是自己编译？",
      description:
        "Glyvox 免费开源。比较已签名、会自动更新的下载版，以及用 Xcode 自己编译、可以修改代码或参与贡献的版本。",
      summary: "两种都免费。比较安装、第一次打开、更新和能修改的范围。",
    },
    "private-meeting-transcription": {
      title: "在自己的 Mac 上把会议转成转录稿",
      description:
        "在「转录」页面录下会议的 App 音频和麦克风，或导入文件，在 Mac 上转录，可选择标出发言人。另附所需权限、限制和导出格式。",
      summary: "录下通话或导入文件，标出发言人，再导出字幕。",
    },
    "compare-mac-dictation-apps": {
      title: "Glyvox 与另外九款听写工具对比",
      metaTitle: "Glyvox 与 Wispr Flow、Superwhisper、VoiceInk 等对比",
      description:
        "比较 Glyvox、Wispr Flow、Superwhisper、MacWhisper、VoiceInk、FluidVoice、OpenWhispr 等工具的费用、本地处理、文件转录和支持设备。",
      summary: "比较十款工具的费用、本地处理、文件转录和支持设备。",
    },
  },
};
