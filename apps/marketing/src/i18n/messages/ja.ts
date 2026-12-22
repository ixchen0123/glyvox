import type { Messages } from "./types";

// Japanese. App labels follow the app's ja catalog (src/data/app.ts):
// 音声入力 (dictation), 整形 (refinement), モード, 語彙, 履歴.
export const ja: Messages = {
  gap: "",
  layout: { skip: "本文へ移動", rss: "Glyvox のリリース" },
  header: {
    guides: "ガイド",
    support: "サポート",
    changelog: "更新履歴",
    home: "Glyvox ホーム",
    nav: "メインナビゲーション",
    github: "GitHub の Glyvox",
    source: "GitHub のソースコード",
    get: "Glyvox を入手",
    menu: "メニュー",
    language: "言語",
    appearance: "ライトとダークを切り替える",
  },
  footer: {
    nav: "フッター",
    build: "ビルド手順",
    guides: "ガイド",
    support: "サポート",
    feedback: "フィードバック",
    changelog: "更新履歴",
    rss: "RSS",
    privacy: "プライバシー",
    license: "ライセンス",
  },
  home: {
    featureList: [
      "カーソル位置への音声入力",
      "スクリプトや AI エージェントからのコマンドライン操作",
      "アプリ別のプロファイル",
      "音声認識と整形で個別に選べるローカル処理とクラウド処理",
      "音声入力の履歴検索と単語登録",
      "音声や動画の文字起こしと任意の話者ラベル",
      "確認が必要な箇所があるときだけ止まる、任意のペースト前確認",
    ],
    title: "Glyvox｜あなたと AI エージェントの Mac 音声入力",
    description:
      "キーを押して話すと、整った文章がカーソル位置に入ります。Claude Code や Codex からも使えます。Mac 上でも選んだサービスでも動く、無料のオープンソースです。",
    headline: ["あなたと AI\u00a0エージェントの", "音声入力。"],
    headlineGap: "",
    lede: "キーを押しながらどのアプリでも話すだけで、整った文章がカーソル位置に入ります。Mac 上でも、選んだサービスでも動きます。無料のオープンソースです。",
    get: "Mac 版を無料ダウンロード",
    copyLink: "Mac 版のリンクをコピー",
    copied: "コピーしました。Mac で開いてください",
    moreFeatures: "ほかの音声入力機能を見る",
    fewerFeatures: "ほかの機能を閉じる",
    source: "GitHub で見る",
    freeLabel: "無料",
    requirements: "macOS 15 以降・Apple シリコン・Apple の公証済み",
    guidesTitle: "設定ガイド",
    featuresTitle: "Glyvox がしてくれること",
    faqTitle: "よくある質問",
    faq: {
      agents: [
        "Claude Code や Codex から Glyvox を使えますか？",
        [
          "はい。0.33.0 以降が必要です。「設定 → コマンドラインと AI エージェント」でコマンドラインからの操作を許可し、コマンドとスキルをインストールします。エージェントがモードを作成し、フォルダ全体を文字起こしして、テキストや字幕を書き出せます。初期状態ではオフです。エージェントが読んだテキストは、その AI サービスに送られることがあります。詳しくは",
          { link: "aiAgentsGuide", text: "AI エージェントから使う方法" },
          "をご覧ください。",
        ],
      ],
      profiles: [
        "アプリごとに文章の整え方を変えられますか？",
        [
          "はい。「プロファイル」でアプリ別の切り替えを有効にすると、メールでは文章を整え、ターミナルでは話したまま入力できます。詳しくは",
          { link: "agentGuide", text: "コーディング支援ツールへの音声入力" },
          "をご覧ください。",
        ],
      ],
      review: [
        "ペースト前に文章全体を確認できますか？",
        [
          "はい。「モード」で、使いたいモードの「ペースト前に確認」をオンにします。そのモードでカーソル位置にペーストする前に確認したほうがよい箇所が見つかると、Glyvox は止まって文中にマークします。対象は、整形で変わった数字、否定表現、名前、コードの語と、音声モデルが自信を持てなかった語（確信度を返すモデルの場合）です。中国語も確認します。各マークには整形後と元の語の 2 つの選択肢があり、クリックで選んで Return キーでペーストします。確認する箇所がなければ、そのままペーストされます。確認した文章が自動で送信されることはありません。音声モデルが自信を持って聞き間違え、整形でも変わらなかった語はマークされません。",
        ],
      ],
      free: [
        "Glyvox は無料ですか？",
        [
          "はい。Glyvox は無料のオープンソースソフトウェア（GPL-3.0-only）です。有料版はなく、Glyvox のアカウントも不要です。ローカルでの音声入力は無料です。クラウドサービスを選ぶと、提供元から別途料金を請求される場合があります。詳しくは",
          {
            link: "downloadGuide",
            text: "ダウンロード版とソースからのビルドの違い",
          },
          "をご覧ください。",
        ],
      ],
      macs: [
        "どの Mac で使えますか？",
        [
          "macOS 15 以降の Apple シリコン搭載 Mac です。ローカルの音声モデルは一度ダウンロードすれば Mac 上で動き、ダウンロード前にそれぞれのサイズが表示されます。",
        ],
      ],
      offline: [
        "オフラインで使えますか？",
        [
          "はい。まずローカルの音声モデルをダウンロードしてください。整形をオフにするか、整形にもローカルモデルを使うと、オフラインで音声入力できます。",
          { link: "offlineGuide", text: "言語に合うモデル" },
          "もご覧ください。",
        ],
      ],
      data: [
        "Mac の外に送られるものは？",
        [
          "ローカルモデルの処理は Mac 内で完結します。クラウドで音声認識を行うと音声が、クラウドで整形するとテキストと有効にしたコンテキストが提供元に送信されます。貼り付け先のアプリがテキストを同期する場合もあります。",
          { link: "localGuide", text: "ローカルとクラウドの違い" },
          "もご覧ください。",
        ],
      ],
      apple: [
        "Apple の音声入力との違いは？",
        [
          "音声モデルを選べて、話した内容を編集できるモードで整え、名前や用語を覚え、検索できる履歴を残します。ほかのアプリのほうが優れている点も含めた、日付つきの",
          { link: "comparison", text: "比較" },
          "をご覧ください。",
        ],
      ],
    },
    spoken: "えーと、Maya に、あの、draft は明日できるって伝えて。",
    outputs: [
      "Maya に draft は明日できると伝えて。",
      "Maya：draft は明日。",
      "Maya は明日 draft を受け取る。",
    ],
    typed: "Maya さん、明日の朝 draft をお送りします。",
    mixed: {
      kind: "languages",
      samples: [
        {
          lang: "ja",
          sentence:
            "demo の前に API key を差し替えて、main に push してください。",
        },
        {
          lang: "es",
          sentence: "Antes de la demo, cambia la API key y haz push a main.",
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
      cursor: ["カーソル位置に入力", "いま入力しているアプリにそのまま。"],
      shortcut: [
        "ショートカットはひとつ",
        "⌃⌥ を長押し、または好きな組み合わせを登録。",
      ],
      profiles: ["モード", "4 つを内蔵、どれも編集できます。"],
      vocabulary: ["語彙", "名前や専門用語は一度教えるだけ。"],
      history: ["履歴", "検索、元の内容への切り替え、コピー。"],
      fallback: [
        "何も失われない",
        "整形に失敗しても、元のテキストが入ります。",
      ],
      privacy: [
        "Mac の中にとどまる",
        "ローカルモデルは何も送信せず、キーはキーチェーンに保存されます。",
      ],
      mixed: [
        "あなたの言葉に、英語をまじえて",
        "英語や専門用語をまじえて話せます。中国語は 繁體 か 简体 で出力。",
      ],
      plan: [
        "Claude や ChatGPT のプランで",
        "Claude Code か Codex。API キーは不要。",
      ],
      agent: [
        "AI エージェントからも使えます",
        "Claude Code や Codex に話してプロンプトを入力。許可すると、モード作成、フォルダの文字起こし、字幕の書き出しも任せられます。",
      ],
      review: [
        "ペースト前に確認",
        "任意、モードごとに設定。数字・否定・名前が変わったときだけ止まり、正しい語を選んでからペーストできます。",
      ],
    },
    agentMore: "使い方を見る",
    reviewArt: {
      spoken: "staging を更新して、公開はしないで。",
      refined: ["staging を更新して、", "公開して。", ""],
      original: "公開はしないで。",
      flag: "確認箇所 1 件",
    },
    privacyArt: {
      mac: "この Mac",
      speech: "音声認識",
      refinement: "整形",
      cloud: "必要ならクラウド",
    },
  },
  preview: {
    title: "ひとつの話から、3 通りの文章に",
    steps: [
      ["", "を押しながら話す"],
      "離すと Glyvox が整える",
      "カーソル位置に入力される",
    ],
    name: "音声入力のサンプル",
    said: "話した内容",
    inserts: "推敲後に入力される文章",
    note: "用意した例文を使うため、マイクは起動しません。初回の練習では文字起こしの結果が表示され、その後で推敲を有効にできます。",
    picker: "整形モード",
    run: "サンプルを再生",
    noscript:
      "クリーンのモードを表示しています。サンプルを再生するには JavaScript をオンにしてください。",
    spoken: [
      "「",
      { filler: "えーと、" },
      "Maya に draft は明日の朝送るって伝えて。",
      { filler: "それと、えっと、" },
      "打ち合わせを 2 時にずらせるか聞いて。」",
    ],
    examples: {
      clean:
        "Maya さん、draft は明日の朝お送りします。打ち合わせを 2 時に変更できますか？",
      concise:
        "Maya さん、draft は明日の朝送ります。打ち合わせは 2 時でいいですか？",
      summary:
        "明日の朝 Maya に draft を送る。打ち合わせを 2 時に変更できるか確認する。",
    },
    stop: "停止",
    again: "もう一度",
    placeholder: "キーを離すと、ここにテキストが表示されます。",
  },
  meetings: {
    title: "どんな録音も、文字起こしに",
    steps: [
      "録音するか、ファイルを読み込みます",
      "話者ごとにレーンに分かれます",
      "発言ごとに書き起こします",
      "テキストや字幕に書き出せます",
    ],
    sample: "文字起こしのサンプル",
    meeting: "ポッドキャストのインタビュー",
    meta: "10月21日 · 42:18 · Qwen3-ASR 1.7B",
    turns: [
      [1, "0:02", "どうして会話を全部録音するんですか？"],
      [2, "0:06", "人に言われたことを、すぐ忘れてしまうんです。"],
      [1, "0:13", "今は？"],
      [2, "0:15", "メールみたいに検索しています。"],
    ],
    play: "サンプルを再生",
    export: "書き出す",
    guide: "文字起こしガイド",
  },
  interface: {
    appearanceTitle: "録音ウインドウを自分好みに",
    tryStyles:
      "5 種類のアニメーションを試して、ボタンの立体感やタイマーの表示を選べます。",
    seeWindow: "ライトとダークを見比べる",
    title: "Glyvox の細部を見てみよう",
    options:
      "ライトとダークで別々のアイコンを選んだり、文字の大きさを変えたり、Disco で録音アニメーションに色を付けたりできます。",
    recording: "録音ウインドウ",
    styles: ["クラシック", "キューブ", "ソニック", "オービット", "シルク"],
    material: "インターフェイススタイル",
    surfaces: ["ニューモーフィズム", "フラット"],
    timer: "タイマーを表示",
    alt: "ライトモードの Glyvox の設定ページ。サイドバーの横に、マイクと外観の浮き出たカードがあり、録音ウインドウの 6 つのスタイルも並んでいます。",
    compare: "ライトとダークの外観を比べる",
    half: "半分ライト、半分ダーク",
    allLight: "すべてライト",
    allDark: "すべてダーク",
    mixed: "ライト {light}%、ダーク {dark}%",
    materials: "ウインドウの素材",
    caption:
      "アプリの日本語インターフェイスの実際の画面です（グラファイトのアクセント）。",
    drag: "ドラッグしてライトとダークを比べられます。",
    press: ["押し込めるキー", "キーボードで ⌃⌥ を押すと一緒に沈みます。"],
    select: ["すべる選択", "まず溝が動き、アイコンの台座があとに続きます。"],
    travel: [
      "ストロークのあるコントロール",
      "ノブやつまみがトラックの中をすべります。",
    ],
    callouts: {
      "Carved mark": ["刻まれたマーク", "波形が彫り込まれています。"],
      "Pressed well": ["くぼんだ溝", "いまのページが沈みます。"],
      "Raised button": ["浮き出たボタン", "押せるものは浮き上がっています。"],
      "Raised card": ["浮き出たカード", "各セクションがページから浮きます。"],
      "Engraved divider": ["刻まれた区切り線", "行は溝で区切られます。"],
      "Reactive capsules": [
        "反応するカプセル",
        "5 つのスタイルが声に合わせて動きます。",
      ],
    },
  },
  pipeline: {
    title: "各ステップをどこで動かすか、あなたが選ぶ",
    speech: "音声認識",
    refinement: "整形",
    insertion: "入力",
    where: (stage) => `${stage}を実行する場所`,
    mac: "この Mac",
    cloud: "クラウド",
    plan: "サブスクリプション",
    speechMac: "音声は Mac の外に出ません。",
    speechCloud: "音声はプロバイダに送られます。API キーはあなたのものです。",
    refinementMac:
      "ローカルモデルが文字起こしを整えます。テキストはここに残ります。",
    refinementCloud: "文字起こしは選んだプロバイダに送られます。",
    refinementPlan: "すでに支払っている Claude や ChatGPT のプランを使います。",
    atCursor: "カーソル位置に",
    insertionLine:
      "最後に語彙が名前を直し、入力中のアプリにテキストが入ります。",
    heard: "えーと 9 時に cooper tino で会いましょう",
    refined: "9 時に cooper tino で会いましょう。",
    fix: ["9 時に", "で会いましょう。"],
  },
  get: {
    title: "Glyvox を入手",
    download: {
      title: "アプリをダウンロード",
      note: "macOS 15 以降の Apple シリコン搭載 Mac で無料で使えます。DMG を開き、Glyvox を「アプリケーション」にドラッグして起動すると、音声入力の練習ができます。",
      first:
        "Apple の公証済み。悪意のあるソフトウェアの検査を受け、Developer ID で署名されています。",
      help: "インストールの方法",
      action: "Mac 版をダウンロード",
    },
    source: {
      title: "自分でビルド",
      note: "同じアプリを GPL-3.0 のソースからビルドできます。読む、変更する、貢献するのも自由です。Xcode が必要で、自分でビルドしたものは自動ではアップデートされません。",
      action: "ビルド手順",
    },
  },
  guideLinks: {
    labels: {
      "review-dictation-before-pasting": "ペースト前の確認",
      "offline-dictation-on-mac": "オフライン音声入力",
      "mixed-chinese-english-dictation": "中国語と英語の混在",
      "dictate-to-claude-code-and-terminals": "Claude\u00a0Code、Codex",
      "let-ai-agents-use-glyvox": "AI から操作",
      "local-vs-cloud-dictation": "ローカルかクラウドか",
      "free-source-or-official-app": "ダウンロードかビルドか",
      "private-meeting-transcription": "会議を Mac で文字起こし",
      "compare-mac-dictation-apps": "Glyvox を比較",
    },
  },
};
