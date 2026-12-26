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
      "アプリ別のモード",
      "音声認識と整形で個別に選べるローカル処理とクラウド処理",
      "音声入力の履歴検索と単語登録",
      "音声や動画の文字起こしと任意の話者ラベル",
      "確認が必要な箇所があるときだけ止まる、任意のペースト前確認",
    ],
    title: "Glyvox｜あなたと AI エージェントの Mac 音声入力",
    description:
      "キーを押して話すと、整った文章がカーソル位置に入ります。Claude Code や Codex からも使えます。Mac 上でも選んだサービスでも動く、無料のオープンソースです。",
    headline: {
      written:
        'あなたと<br class="desk"> AI <br class="phone">エージェントの<br><span class="keep">音声入力。</span>',
      spoken: "あなたと{、えっと、}|AI エージェントの|{あの、}音声入力。",
      phone: "あなたと{、えっと、}|AI エージェントの|{あの、}音声入力。",
    },
    lede: [
      "キーを押しながらどのアプリでも話すだけで、整った文章がカーソル位置に入ります。Mac 上でも、選んだサービスでも動きます。無料のオープンソースです。",
      "キーを押しながら{、えっと、}どのアプリでも話すだけで、{その、}整った文章がカーソル位置に入ります。Mac 上でも、{あの、}選んだサービスでも動きます。{あと、}無料のオープンソースです。",
    ],
    hold: {
      idle: "押している間、話したまま",
      again: "次はあなたの番",
      held: "離す",
      name: "押している間、このページが話したままの言葉になります。変わるのは見た目だけで、読み上げられる文章は変わりません。",
    },
    get: "Mac 版を無料ダウンロード",
    copyLink: "Mac 版のリンクをコピー",
    shareLink: "リンクを Mac に送る",
    linkReason: "Mac に入れて使います",
    copied: "コピーしました。Mac で開いてください",
    source: "GitHub で見る",
    requirements: "macOS 15 以降・Apple シリコン・Apple の公証済み",
    next: "Glyvox.dmg を開き、Glyvox を「アプリケーション」にドラッグ。",
    ways: {
      title: [
        "ひとつの<wbr>話から、<wbr>3\u00a0通りの<wbr>文章に",
        "ひとつの話から{、えっと}、3 通りの{、あの、}文章に",
      ],
      lead: [
        "アプリごとに文章の整え方を選べます。これを「モード」と呼びます。",
        "{えっと、}アプリごとに文章の{、その、}整え方を選べます。これを{、あの、}「モード」と呼びます。",
      ],
      spoken:
        "{えーと、}Maya さん、ドラフトは明日の朝お送りします。{それと、えっと、}打ち合わせを 2 時に変更できますか？",
      once: "話したのは一度だけ：「えーと、Maya さん、ドラフトは明日の朝お送りします。それと、えっと、打ち合わせを 2 時に変更できますか？」",
      apps: [
        [
          "メール",
          "clean",
          "Maya さん、ドラフトは明日の朝お送りします。打ち合わせを 2 時に変更できますか？",
        ],
        [
          "メッセージ",
          "concise",
          "Maya さん、ドラフトは明朝送ります。打ち合わせは 2 時にできますか？",
        ],
        [
          "メモ",
          "summary",
          '<span class="item">• 明日の朝、Maya にドラフトを送る</span><span class="item">• 打ち合わせを 2 時に変更できるか聞く</span>',
        ],
      ],
      note: "例文はあらかじめ用意したものです。「整形」をオンにすると、AI が文章を整え、言いよどみを消します。",
      review: "ペースト前に変更を確認",
    },
    words: {
      title: [
        "英語<wbr>まじりでも、<wbr>名前は正しく",
        "英語{、えっと、}まじりでも、名前は{、その、}正しく",
      ],
      lead: [
        "名前を「語彙」に追加すれば、その書き方を覚えます。",
        "名前を{、あの、}「語彙」に追加すれば、{えっと、}その書き方を覚えます。",
      ],
      lines: [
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
        [
          "es",
          "Antes de la demo, cambia la API key y haz push a main.",
          "{Bueno,} antes de la demo, cambia{, eh,} la API key y haz push a main.",
        ],
      ],
      heard: "聞き取り",
      names: [
        ["クパチーノ", "Cupertino"],
        ["クロード コード", "Claude Code"],
        ["ポストグレス", "Postgres"],
      ],
    },
    where: {
      title: [
        "動かす場所は、<wbr>ステップごとに<wbr>選べます",
        "動かす場所は、{えっと、}ステップごとに{、その、}選べます",
      ],
      speech: "音声認識",
      refinement: "整形",
      mac: "この Mac",
      plan: "サブスクリプション",
      cloud: "クラウド",
      speechMac: "音声は Mac の外に出ません。",
      speechCloud: "音声は、ご自身の API キーでプロバイダに送られます。",
      refinementMac:
        'ローカルモデルが<span class="keep">文字起こしを</span><span class="keep">整えます。</span><span class="keep">テキストはここに残ります。</span>',
      refinementPlan:
        "文字起こしは、ご自身のプランで Claude か ChatGPT に送られます。",
      refinementCloud: "文字起こしは選んだプロバイダに送られます。",
    },
    agent: {
      title: [
        "AI エージェント<wbr>からも使えます",
        "{あの、}AI エージェントからも{、えっと、}使えます",
      ],
      lead: [
        "Claude Code や Codex に、してほしいことを伝えるだけ。許可すれば、代わりに Glyvox を操作します。",
        "Claude Code や{、えっと、} Codex に、してほしいことを伝えるだけ。許可すれば、{その、}代わりに Glyvox を操作します。",
      ],
      ask: [
        'インタビューの<span class="keep">フォルダを、</span><span class="keep">テキストと字幕にして。</span>',
        "{えっと、}インタビューの{、あの、}フォルダを、テキストと{、その、}字幕にして。",
      ],
      files: [
        [
          'いつも最初に<span class="keep">カレンダーを開きます。</span>',
          "{なんか、}いつも最初に{、あの、}カレンダーを開きます。",
        ],
        [
          "公開を木曜日に変えました。",
          "{えーと、}公開を{水曜、いや、}木曜日に変えました。",
        ],
        [
          '2 つ目のほうが<span class="keep">読みやすかったです。</span>',
          "{その、}2 つ目のほうが{、なんか、}読みやすかったです。",
        ],
        [
          'デモのあとに、<span class="keep">もう一度聞いてください。</span>',
          "{あ、}デモのあとに、{あの、}もう一度聞いてください。",
        ],
      ],
      note: "ファイルは架空のサンプルです。エージェントからの操作は、初期状態ではオフです。",
      guides: [
        "AI エージェントに Glyvox を使わせる",
        "Claude\u00a0Code と Codex に音声入力",
      ],
    },
    record: {
      title: [
        "どんな録音も、<wbr>文字起こしに",
        "どんな{、あの、}録音も、{えっと、}文字起こしに",
      ],
      lead: [
        "Glyvox で録音するか、音声や動画を読み込みます。",
        "Glyvox で録音するか、{えっと、}音声や{、あの、}動画を読み込みます。",
      ],
      name: "ポッドキャストのインタビュー",
      meta: "10月21日 · 42:18",
      speakers: ["聞き手", "ゲスト"],
      turns: [
        'どうして会話を<span class="keep">全部録音するんですか？</span>',
        '人に言われたことを、<span class="keep">すぐ忘れて</span>しまうんです。',
        "今は？",
        'メールみたいに<span class="keep">検索しています。</span>',
      ],
    },
    download: {
      title: ["Glyvox を入手", "{えっと、}Glyvox を入手"],
      app: "アプリをダウンロード",
      note: "Glyvox は、macOS 15 以降の Apple シリコン搭載 Mac で使える、無料でオープンソースの音声入力アプリです。DMG を開き、Glyvox を「アプリケーション」にドラッグして起動すると、音声入力の練習ができます。",
      notarized:
        "Apple の公証済み。悪意のあるソフトウェアの検査を受け、Developer ID で署名されています。",
      help: "インストールの方法",
      action: "Mac 版をダウンロード",
      setup: "初回設定で必要なもの",
      facts: {
        model: [
          "音声モデル 1 つ",
          "設定中にダウンロードします。約 528 MB で、言語によって変わることがあります。その後はオフラインでも音声入力できます。",
        ],
        permissions: [
          "2 つの権限",
          "「マイク」は声を聞くため、「アクセシビリティ」はショートカットを検知し、カーソル位置にペーストするためです。後者は macOS 27.3 から「システムとアプリの保護の上書き」という名前になり、強い警告が表示され、Mac のログインパスワードの入力を求められます。",
        ],
        refinement: [
          "テキストの整形（任意）",
          "「整形」は言いよどみを取り除きます。初期状態ではオフで、最後のステップか、あとからオンにできます。macOS 26 以降で Apple Intelligence に対応した Mac なら無料で使えます。それ以外では、インストール済みの Claude Code か Codex、ご自身の AI サービス、またはローカルモデルを使います。",
        ],
      },
      permissionsHelp: "権限をオンにする方法",
      window:
        "Glyvox の「設定」ウインドウ。サイドバーの横に、マイクと外観のカードが並んでいます。",
      build: "自分でビルド",
      buildNote:
        "同じアプリを GPL-3.0 のソースからビルドできます。読む、変更する、貢献するのも自由です。Xcode が必要で、自分でビルドしたものは自動ではアップデートされません。",
      buildAction: "ビルド手順",
    },
    faqTitle: "よくある質問",
    faq: {
      agents: [
        "Claude Code や Codex から Glyvox を使えますか？",
        [
          "はい。0.33.0 以降が必要です。「設定」▸「コマンドラインと AI エージェント」でコマンドラインからの操作を許可し、コマンドとスキルをインストールします。エージェントがモードを作成し、フォルダ全体を文字起こしして、テキストや字幕を書き出せます。初期状態ではオフです。エージェントが読んだテキストは、その AI サービスに送られることがあります。詳しくは",
          { link: "aiAgentsGuide", text: "AI エージェントから使う方法" },
          "をご覧ください。",
        ],
      ],
      review: [
        "ペースト前に文章全体を確認できますか？",
        [
          "はい。「モード」で、使いたいモードの「ペースト前に確認」をオンにします。そのモードでカーソル位置にペーストする前に確認したほうがよい箇所が見つかると、Glyvox は止まって文中にマークします。対象は、整形で変わった数字、単位、否定表現、名前、コードのような語と、音声モデルが自信を持てなかった語（確信度を返すモデルの場合）です。日本語と中国語も確認します。各マークには整形後と元の語の 2 つの選択肢があり、クリックで選んで Return キーでペーストします。確認する箇所がなければ、そのままペーストされます。確認した文章が自動で送信されることはありません。音声モデルが自信を持って聞き間違え、整形でも変わらなかった語はマークされません。",
        ],
      ],
      offline: [
        "オフラインで使えますか？",
        [
          "はい。まずローカルの音声モデルをダウンロードしてください。整形をオフにするか、整形にもローカルモデルを使うと、オフラインで音声入力できます。整形にオンラインサービス、Claude Code、Codex を使っている場合、オフラインのときは整形していないテキストをそのままペーストします。",
          { link: "offlineGuide", text: "言語に合うモデル" },
          "もご覧ください。",
        ],
      ],
      data: [
        "Mac の外に送られるものは？",
        [
          "ローカルモデルの処理は Mac 内で完結します。クラウドで音声認識を行うと音声が、クラウドで整形するとテキスト、語彙、モードの指示、有効にしたコンテキストがプロバイダに送信されます。ペースト先のアプリがテキストを同期する場合もあります。",
          { link: "localGuide", text: "ローカルとクラウドの違い" },
          "もご覧ください。",
        ],
      ],
      apple: [
        "Apple の音声入力との違いは？",
        [
          "音声モデルを選べて、話した内容を編集できるモードで整え、名前や用語を覚え、検索できる履歴を残します。ほかのアプリのほうが優れている点も、確認日を示した",
          { link: "comparison", text: "比較" },
          "で紹介しています。",
        ],
      ],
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
      "mac-dictation-not-working": "Mac の音声入力ができない",
      "compare-mac-dictation-apps": "Glyvox を比較",
    },
  },
};
