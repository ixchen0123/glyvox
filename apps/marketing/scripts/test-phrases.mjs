import { test } from "node:test";
import assert from "node:assert/strict";
import { phrases, phraseHeadings } from "../src/lib/phrases.ts";

const broken = (text) => phrases(text).join("|");

test("Chinese headings break between words, never before punctuation", () => {
  for (const heading of [
    "在 |Mac 上|中英混著講：|本機|模型|怎麼選",
    "在 |Mac 上|中英混着说：|本机|模型|怎么选",
    "Mac |聽寫|如何|在貼上前|確認 |AI |潤稿？",
    "不用 |agent |也能用",
    "「會議」|改為|「轉錄」",
    "十款 |Mac |語音輸入 |App |比較",
    "Mac |会议|录音|转文字，|在本机|处理",
    "有啟動，但|打不出字",
    "選對|麥克風",
  ])
    assert.equal(broken(heading.replaceAll("|", "")), heading);
});

test("Japanese headings keep particles, endings and compounds", () => {
  for (const heading of [
    "どんな|入手方法が|ありますか？",
    "「会議」が|「文字起こし」に",
    "フィードバック|フォーム",
    "新しい|音声認識の|操作と|一新した|インターフェイス",
    "ペースト前に|内容を|確認",
  ])
    assert.equal(broken(heading.replaceAll("|", "")), heading);
});

test("Other text and marked-up headings stay as they are", () => {
  assert.equal(broken("Ask Claude Code by voice"), "Ask Claude Code by voice");
  assert.equal(
    phraseHeadings("<h3>選擇錄音來源</h3><h3>A &amp; B</h3><p>選擇錄音</p>"),
    "<h3>選擇<wbr>錄音<wbr>來源</h3><h3>A &amp; B</h3><p>選擇錄音</p>",
  );
});

test("A question breaks between words in a box of its own", () => {
  const question = (text) =>
    `<summary>${text}<span class="disclosure-icon"></span></summary>`;
  assert.equal(
    phraseHeadings(question("沒有錄到聲音")),
    question('<span class="phrases">沒有<wbr>錄到<wbr>聲音</span>'),
  );
  assert.equal(phraseHeadings(question("Ask it")), question("Ask it"));
});
