import type { PageCopy } from "../types";

export const ja: PageCopy = {
  chrome: {
    breadcrumb: "パンくずリスト",
    home: "ホーム",
    guides: "ガイド",
    related: "関連するガイド",
    onThisPage: "このページの内容",
  },
  notFound: {
    title: "ページが見つかりません | Glyvox",
    heading: "このページは存在しません",
    action: "トップページへ",
  },
  hub: {
    title: "Mac の音声入力の設定とモデルのガイド | Glyvox",
    description:
      "Glyvox のガイド。オフライン音声入力、中国語と英語の混在、コーディングエージェント、ローカルとクラウド、文字起こし、アプリの比較を解説します。",
    heading: "音声入力ガイド",
    help: [
      "設定は済んだのに、うまく動きませんか？",
      "権限、ショートカット、よくある問題を確認しましょう。",
    ],
    get: "Glyvox を入手",
    changes: "変更点を見る",
  },
  support: {
    title: "Glyvox サポート：権限、ショートカット、モデル",
    description:
      "インストール、権限、音声入力、モデル、アップデートなど、Glyvox のよくある問題の解決方法と、不具合の報告先をまとめています。",
    heading: "サポート",
  },
  privacy: {
    title: "Glyvox のプライバシー：Mac に残るもの",
    description:
      "Glyvox の音声入力やフィードバックの扱い、Mac に残るデータ、サイトの匿名集計と Cloudflare による計測について説明します。",
    heading: "プライバシー",
  },
  feedback: {
    title: "Glyvox へのフィードバック：問題の報告とアイデア",
    description:
      "アカウントなしで、Glyvox の開発者に問題やアイデアを伝えられます。読むのは開発者だけです。GitHub で公開して話し合うこともできます。",
    heading: "フィードバック",
    send: "開発者に伝える",
    public: "公開で話し合う",
    intro:
      "問題の報告やアイデアの提案ができます。アカウントは不要で、送った内容は Glyvox の開発者だけが読みます。",
    kind: "どんな内容ですか？",
    problem: "問題",
    idea: "アイデア",
    problemLabel: "何が起きましたか？",
    problemHint: "行った操作、期待した結果、実際に起きたこと。",
    ideaLabel: "Glyvox に何をしてほしいですか？",
    ideaHint: "やりたいことと、今それを妨げていること。",
    optional: "（任意）",
    version: "Glyvox のバージョン",
    versionHint: "「設定」▸「アップデート」に表示されます。",
    mac: "macOS のバージョンと Mac",
    macPlaceholder: "macOS 26.1、MacBook Air M3",
    email: "メールアドレス",
    emailHint: "返信が必要な場合のみ。",
    images: "スクリーンショット",
    imagesHint:
      "画像は 3 枚まで（PNG、JPEG、WebP、GIF）。ここにペーストやドロップもできます。",
    addImages: "画像を追加",
    removeImage: (name) => `${name} を削除`,
    imageCount: (count) => `画像 ${count} 枚を添付済み（最大 3 枚）`,
    imagesFull: "添付できる画像は 3 枚までです。",
    imageUnreadable:
      "このファイルはフォームで読み込めません。PNG、JPEG、WebP、GIF の画像を使ってください。",
    imageTooLarge:
      "この画像は縮小しても大きすぎます。小さい画像を選んでください。",
    imagesInvalid:
      "使えない画像がありました。PNG、JPEG、WebP、GIF の画像を 3 枚まで添付してください。",
    note: [
      "API キーや共有したくない音声入力の内容は、テキストにもスクリーンショットにも含めないでください。",
      "フィードバックの保存について",
      "。",
    ],
    submit: "フィードバックを送信",
    sending: "送信中…",
    sentTitle: "送信しました。ありがとうございます",
    sentBody: "メールアドレスを入力した場合、返信はそちらに届きます。",
    another: "もう一件送る",
    failed:
      "送信できませんでした。1 分ほど待ってからもう一度試すか、GitHub で Issue を作成してください。",
    busy: "このネットワークからの送信が多すぎます。1 分後にもう一度お試しください。",
    invalid: "下のマークされた項目を確認してください。",
    publicBody:
      "問題とアイデアは GitHub でも管理していて、誰でもフォローやコメントができます。まず検索してください。すでに報告されているかもしれません。Issue は公開されます。",
    searchIssues: "Issue を検索",
    newIssue: "Issue を作成",
  },
  changelog: {
    title: "Glyvox の更新履歴：すべてのリリース",
    description:
      "Glyvox のリリース履歴。最初のソースビルドから、モードごとの音声モデル、ローカルのインテリジェンス、新しいネイティブのインターフェイスまで。",
    heading: "更新履歴",
    nav: "リリースのバージョン",
    versions: "バージョン",
    latest: "最新のリリース",
    source: "ソース",
    releaseNotes: "リリースノート",
    sourceCode: "ソースコード",
    initialSource: "最初のソース",
    sourceFor: (label, version) =>
      /^\d/.test(version) ? `${version} の${label}` : `${label}（${version}）`,
    firstBuild: "最初のソースビルド",
    thanks: "謝辞",
    profile: (name) => `GitHub の ${name}`,
    thanked: (words) => words,
    availability: [
      "0.29.0 以降のインストーラは Developer ID で署名され、Apple の公証を受けています。詳しくは",
      "インストールの案内",
      "をご覧ください。",
    ],
  },
  guides: {
    "review-dictation-before-pasting": {
      title: "Mac の音声入力をペースト前に確認する方法",
      description:
        "Glyvox でモードごとにペースト前の確認をオンにすると、数字や名前が変わったなど、確認したい箇所があるときだけ止まり、正しい語を選んでからペーストできます。",
      summary:
        "確認したい箇所があるときだけ止まり、正しい語を選んでペーストします。",
    },
    "offline-dictation-on-mac": {
      title: "Mac でオフライン音声入力を設定する",
      description:
        "インターネットなしで、Mac のローカルで音声を文字にします。Glyvox のモデルの選び方、Mac の要件、権限、整形もローカルに残す設定を説明します。",
      summary:
        "お使いの言語に合う音声モデルを選び、整形もローカルにして、音声入力を始めます。",
    },
    "mixed-chinese-english-dictation": {
      title: "Mac で中国語と英語を混ぜて音声入力する",
      description:
        "標準中国語に英語の用語が混ざる文に向いたローカル音声モデルを選びます。Glyvox 独自の計測で、誤り率、残った英語の用語、サイズ、メモリ、速度を比べています。",
      summary:
        "標準中国語と英語の混在に向いたローカルモデルを、Glyvox 独自の計測から選びます。",
    },
    "dictate-to-claude-code-and-terminals": {
      title: "Claude Code と Codex に日本語で音声入力する",
      metaTitle: "Claude Code と Codex に Mac から日本語で音声入力 | Glyvox",
      description:
        "Mac のターミナルで Claude Code や Codex に日本語で音声入力する方法。標準の /voice と Glyvox の違い、アプリ別の設定、ペースト前の確認を紹介します。",
      summary:
        "標準の /voice との比較、アプリ別の設定、ペースト前の確認方法を紹介します。",
    },
    "let-ai-agents-use-glyvox": {
      title: "Claude Code や Codex で音声ファイルを文字起こしする",
      metaTitle: "Claude Code や Codex で音声ファイルを文字起こし | Glyvox",
      description:
        "Claude Code や Codex に頼み、フォルダの音声ファイルを Glyvox で文字起こしして字幕を書き出す方法。オンにする手順、エージェントに見える内容、制限も説明します。",
      summary: "ひとつの依頼で、モード作成からフォルダの字幕化まで。",
    },
    "local-vs-cloud-dictation": {
      title: "音声入力のセキュリティ：ローカルとクラウドの違い",
      description:
        "音声入力の音声とテキストはどこへ送られる？Glyvox のローカルとクラウドの組み合わせごとに、送る内容と送信先、どちらも Mac に残す方法を説明します。",
      summary: "モデルの組み合わせごとに、音声とテキストの行き先を確認します。",
    },
    "free-source-or-official-app": {
      title: "ダウンロードか、ソースからビルドするか",
      metaTitle: "オープンソースの Mac 音声入力 Glyvox：入手方法の違い",
      description:
        "Glyvox は無料のオープンソースです。アップデートを確認する署名済みのダウンロード版と、コードの変更や貢献ができる Xcode でのビルドを比べます。",
      summary:
        "どちらも無料です。インストール、初回の起動、アップデート、変更できる範囲を比べます。",
    },
    "private-meeting-transcription": {
      title: "Mac の会議録音をローカルで文字起こしする",
      description:
        "会議のアプリ音声とマイクを録音、または音声・動画ファイルを読み込み、Mac のローカルで文字起こし。話者ラベルや書き出しも説明します。",
      summary:
        "会議を録音するかファイルを読み込み、話者を分けて、字幕を書き出します。",
    },
    "mac-dictation-not-working": {
      title: "Mac の音声入力ができないときの対処法",
      description:
        "Mac 標準の音声入力が反応しない、文字が出ないときの確認手順。設定、ショートカット、マイクのほか、ターミナル、Google ドキュメント、Chrome での対処も説明します。",
      summary:
        "Mac の設定を順に確認し、ターミナル、Google ドキュメント、Chrome の場合も説明します。",
    },
    "compare-mac-dictation-apps": {
      title: "Mac の音声入力アプリ 10 種を比較",
      metaTitle: "Mac の音声入力アプリ比較：Wispr Flow、Glyvox など 10 種",
      description:
        "Mac 標準の音声入力、Wispr Flow、Superwhisper、Typeless、VoiceInk、Glyvox など 10 種を、料金、ローカル処理、ファイル、対応デバイスで比較。",
      summary:
        "10 種のアプリの料金、ローカル処理、ファイル、対応デバイスを比較します。",
    },
  },
};
